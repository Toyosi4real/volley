defmodule Volley.Campaigns.Runner do
  @moduledoc """
  One process per running campaign.

  Every tick it asks its token bucket how many messages it may send, takes
  that many from the queue, and for each one: drops it if the person has
  opted out since launch, holds it if it is outside their sending hours, and
  otherwise marks it `sending` and hands it to a task that calls the carrier.
  Everything it reads, sends and announces is within the campaign's own
  account. The process holds no state worth saving: the queue is the database, so
  pausing is stopping the process and resuming is starting another.

  One that crashes is started again by the scheduler, which looks every
  second, and not by its supervisor: a campaign that crashed on every start
  would use up the supervisor's patience and take all the others with it.
  """
  use GenServer, restart: :temporary
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.Accounts.Scope
  alias Volley.{Repo, Campaign, Contact, Message, Messaging, Settings, QuietHours, TokenBucket, Campaigns, Events}
  alias Volley.Campaigns.AB

  @tick 100
  # With nothing due, how long until the queue is looked at again. The tests shorten it.
  @idle_tick Application.compile_env(:volley, :idle_tick_ms, 1000)

  def start(%Campaign{} = c), do: DynamicSupervisor.start_child(Volley.Campaigns.Supervisor, {__MODULE__, {c.id, c.account_id}})

  def stop(id) do
    case Registry.lookup(Volley.Campaigns.Registry, id) do
      [{pid, _}] ->
        # A normal stop waits for the batch in hand, so no message is left half-claimed.
        try do
          GenServer.stop(pid, :normal, 15_000)
        catch
          :exit, _ -> :ok
        end

        await_unregistered(id, 100)

      [] ->
        :ok
    end
  end

  defp await_unregistered(_id, 0), do: :ok

  defp await_unregistered(id, tries) do
    if running?(id) do
      Process.sleep(5)
      await_unregistered(id, tries - 1)
    else
      :ok
    end
  end

  def running?(id), do: Registry.lookup(Volley.Campaigns.Registry, id) != []

  def start_link({id, _} = arg), do: GenServer.start_link(__MODULE__, arg, name: {:via, Registry, {Volley.Campaigns.Registry, id}})

  @impl true
  def init({id, account_id}) do
    send(self(), :tick)
    {:ok, %{id: id, scope: Scope.for_id(account_id), bucket: nil, rate: nil}}
  end

  @impl true
  def handle_info(:tick, state) do
    case Repo.get(Campaign, state.id, mine(state.scope)) do
      %Campaign{status: "running"} = campaign ->
        # An A/B test moves on here: test groups sent, wait over, winner chosen.
        campaign = AB.advance(campaign)
        state = with_bucket(state, campaign.rate_per_second)
        {allowed, bucket} = TokenBucket.take(state.bucket, max(campaign.rate_per_second, 1), mono())
        {used, due_left?} = if allowed > 0, do: send_batch(campaign, allowed), else: {0, true}
        # give back what was not needed, so a held message does not cost a send
        bucket = TokenBucket.give_back(bucket, allowed - used)

        if not AB.open?(campaign) and finished?(campaign) do
          Campaigns.complete(campaign)
          {:stop, :normal, state}
        else
          Process.send_after(self(), :tick, if(due_left?, do: @tick, else: @idle_tick))
          {:noreply, %{state | bucket: bucket}}
        end

      _ ->
        {:stop, :normal, state}
    end
  end

  defp with_bucket(%{rate: rate} = state, rate), do: state
  defp with_bucket(state, rate), do: %{state | rate: rate, bucket: TokenBucket.new(rate, mono())}

  defp mono, do: System.monotonic_time(:millisecond)

  # When people at the head of the queue turn out to be asleep or opted out,
  # this many more are looked at in the same tick, up to @rounds times.
  # Otherwise a slow campaign passes them at its sending pace, and everyone
  # who could be texted now waits behind them.
  @look_ahead 200
  @rounds 10

  # Returns {messages handed to the carrier, whether more may be due right away}.
  defp send_batch(campaign, allowed), do: send_batch(campaign, allowed, allowed, 0, @rounds)

  defp send_batch(campaign, allowed, limit, used, rounds) do
    {sent, more?} = send_some(campaign, allowed - used, limit)
    used = used + sent
    if more? and used < allowed and rounds > 1, do: send_batch(campaign, allowed, @look_ahead, used, rounds - 1), else: {used, more?}
  end

  # Goes through the next `limit` due messages until `allowed` of them have been handed over.
  defp send_some(campaign, allowed, limit) do
    now = DateTime.utc_now(:second)
    settings = Settings.all(Scope.of(campaign))
    window = Settings.quiet_window(settings)
    price = Settings.price_micros(settings)

    due = from m in Message, where: m.campaign_id == ^campaign.id and m.status == "queued" and (is_nil(m.not_before) or m.not_before <= ^now), order_by: m.id, limit: ^limit, preload: [:contact]
    # While an A/B test is undecided only the two test groups may be sent; everyone else is held.
    due = if AB.open?(campaign), do: from(m in due, where: m.ab_sample), else: due
    batch = Repo.all(due, mine(campaign))

    used =
      Enum.reduce_while(batch, 0, fn m, used ->
        used = if handle(m, campaign, settings, window, price, now), do: used + 1, else: used
        {if(used < allowed, do: :cont, else: :halt), used}
      end)

    if batch != [], do: Events.broadcast(campaign, "campaigns", {:progress, campaign.id})
    {used, length(batch) == limit}
  end

  # Sends, holds or skips one message. True when it was handed to the carrier.
  defp handle(m, campaign, settings, window, price, now) do
    zone = m.contact.timezone || settings["default_timezone"]

    cond do
      m.contact.status == "opted_out" ->
        set(m, status: "skipped", error: "Opted out before this message was sent")
        false

      campaign.quiet_hours and match?({:wait, _}, QuietHours.check(DateTime.utc_now(), zone, window)) ->
        {:wait, at} = QuietHours.check(DateTime.utc_now(), zone, window)
        set(m, not_before: at, error: nil)
        false

      true ->
        # Claim it before calling the carrier, so no other process can send it too. The contact was read
        # at the start of the batch, so whether they still want texts is asked again here, in the same
        # statement. If not, the message stays queued and the next tick skips it.
        willing = from c in Contact, where: c.id == ^m.contact_id and c.status == "subscribed", select: c.id

        case Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "queued" and x.contact_id in subquery(willing)), [set: [status: "sending", updated_at: now], inc: [attempts: 1]], mine(m)) do
          {1, _} ->
            m = %{m | attempts: m.attempts + 1, status: "sending"}
            Task.Supervisor.start_child(Volley.TaskSupervisor, fn -> Messaging.dispatch(m, m.contact.phone, price) end)
            true

          _ ->
            false
        end
    end
  end

  defp set(m, fields), do: Repo.update_all(from(x in Message, where: x.id == ^m.id), [set: Keyword.put(fields, :updated_at, DateTime.utc_now(:second))], mine(m))

  defp finished?(campaign), do: not Repo.exists?(from(m in Message, where: m.campaign_id == ^campaign.id and m.status in ["queued", "sending"]), mine(campaign))
end
