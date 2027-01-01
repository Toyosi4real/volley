defmodule Volley.Campaigns do
  @moduledoc """
  Creating, launching and following campaigns. What is found by an id takes a
  scope; what is given a campaign works within that campaign's account.
  """
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.{Repo, Campaign, Message, Contact, Settings, Template, Segments, Events}
  alias Volley.Accounts.Scope
  alias Volley.Campaigns.{Runner, AB}

  def get(scope, id), do: Campaign |> Repo.get(id, mine(scope)) |> Repo.preload(:list, mine(scope))

  def list(scope) do
    campaigns = Repo.all(from(c in Campaign, order_by: [desc: c.id], preload: [:list]), mine(scope))
    stats = all_stats(scope)
    Enum.map(campaigns, &%{campaign: &1, stats: Map.get(stats, &1.id, empty_stats())})
  end

  @doc "Names of the campaigns scheduled to go to a list, soonest first."
  def scheduled_for(scope, list_id), do: Repo.all(from(c in Campaign, where: c.list_id == ^list_id and c.status == "scheduled", order_by: c.scheduled_at, select: c.name), mine(scope))

  def change(campaign \\ %Campaign{}, attrs \\ %{}), do: Campaign.changeset(campaign, attrs)

  @doc "Saves a campaign as a draft, or as scheduled when `scheduled_at` is in the future."
  def create(scope, attrs) do
    with {:ok, c} <- %Campaign{account_id: scope.account_id} |> Campaign.changeset(attrs) |> check_list() |> plan_start() |> Repo.insert() do
      announce(c)
      {:ok, c}
    end
  end

  @doc """
  Rewrites a campaign that has not started. Without `scheduled_at` it becomes
  a draft again. One that has started in the meantime is left alone.
  """
  def update(%Campaign{} = campaign, attrs) do
    attrs = Map.merge(%{scheduled_at: nil, ab_test: false}, attrs)

    result =
      Repo.transaction(fn ->
        # Held as a draft while it is rewritten, so the schedule cannot start a half-changed one.
        with {:ok, held} <- move(campaign, ["draft", "scheduled"], status: "draft"),
             {:ok, c} <- held |> Campaign.changeset(attrs) |> check_list() |> plan_start() |> Repo.update() do
          c
        else
          :stale -> Repo.rollback("This campaign has already started, so it cannot be changed.")
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, c} <- result do
      announce(c)
      {:ok, c}
    end
  end

  # A list may be deleted in another window while the campaign for it is being written,
  # and the id comes from a form: one that is another account's does not exist either.
  defp check_list(changeset) do
    id = Ecto.Changeset.get_field(changeset, :list_id)
    if id == nil or Volley.Audience.get_list(Scope.of(changeset.data), id), do: changeset, else: Ecto.Changeset.add_error(changeset, :list_id, "has been deleted")
  end

  # Draft or scheduled, by whether it has a start time ahead of it.
  defp plan_start(changeset) do
    case Ecto.Changeset.get_field(changeset, :scheduled_at) do
      nil -> Ecto.Changeset.put_change(changeset, :status, "draft")
      at -> if DateTime.compare(at, DateTime.utc_now()) == :gt, do: Ecto.Changeset.put_change(changeset, :status, "scheduled"), else: Ecto.Changeset.add_error(changeset, :scheduled_at, "is in the past")
    end
  end

  @doc """
  Removes a campaign and its delivery report. Replies it drew stay in the
  inbox: they are detached first, because deleting a campaign takes every
  message still tied to it.
  """
  def delete(%Campaign{} = c) do
    result =
      Repo.transaction(fn ->
        Repo.update_all(from(m in Message, where: m.campaign_id == ^c.id and m.kind != "campaign"), [set: [campaign_id: nil]], mine(c))
        Repo.delete_all(from(x in Campaign, where: x.id == ^c.id and x.status not in ["running", "paused"]), mine(c))
        if Repo.exists?(from(x in Campaign, where: x.id == ^c.id), mine(c)), do: Repo.rollback(:busy)
      end)

    case result do
      {:ok, _} ->
        announce(c)
        :ok

      # Pausing is not enough: a paused campaign still has people queued.
      {:error, :busy} ->
        {:error, "Cancel the campaign before deleting it."}
    end
  end

  @doc """
  Starts sending. Writes one queued message per person on the list (people
  who have opted out get a skipped row instead, so the report accounts for
  everyone), then starts the campaign's process.
  """
  def launch(%Campaign{status: s} = campaign) when s in ["draft", "scheduled"] do
    scope = Scope.of(campaign)

    cond do
      campaign.list_id == nil ->
        {:error, "The list this campaign was for has been deleted."}

      Volley.Audience.list_counts(scope, campaign.list_id).subscribed == 0 ->
        {:error, "Nobody on this list can be texted: it is empty, or everyone has opted out."}

      campaign.ab_test and Volley.Audience.list_counts(scope, campaign.list_id).subscribed < 4 ->
        {:error, "An A/B test needs at least 4 people who can be texted. Send one message to this list instead."}

      true ->
        # The messages are written out first, because nothing else can write to the
        # database during the transaction, and a long list takes a while.
        fresh = get(scope, campaign.id)
        rows = fresh && queue_rows(fresh)

        # Claiming the campaign and writing its queue is one transaction: of
        # two launches at the same moment (a click and the schedule, say) only
        # one goes ahead, and a crash half way leaves a draft, not a part of the list.
        launched =
          Repo.transaction(fn ->
            case move(campaign, ["draft", "scheduled"], status: "running", started_at: now(), scheduled_at: nil) do
              {:ok, claimed} ->
                # Edited in that moment: what was written out is not what it says now.
                rows = if same_plan?(fresh, claimed), do: rows, else: queue_rows(claimed)
                rows |> Enum.chunk_every(300) |> Enum.each(&Repo.insert_all(Message, &1, on_conflict: :nothing))
                AB.begin(claimed)
                Repo.get!(Campaign, claimed.id, mine(scope))

              :stale ->
                Repo.rollback(:stale)
            end
          end)

        with {:ok, campaign} <- launched do
          Runner.start(campaign)
          announce(campaign)
          {:ok, campaign}
        else
          {:error, :stale} -> launch(nil)
        end
    end
  end

  def launch(_), do: {:error, "This campaign has already been started."}

  # Changes a campaign only if it is still in one of the given states, whatever
  # the copy in hand says: it may have finished, or been stopped from another
  # window, since that copy was read.
  defp move(%Campaign{id: id} = campaign, from, set) do
    case Repo.update_all(from(c in Campaign, where: c.id == ^id and c.status in ^from), [set: Keyword.put(set, :updated_at, now())], mine(campaign)) do
      {1, _} -> {:ok, get(Scope.of(campaign), id)}
      _ -> :stale
    end
  end

  defp same_plan?(a, b), do: Map.take(a, [:body, :body_b, :list_id, :ab_test, :ab_sample_percent]) == Map.take(b, [:body, :body_b, :list_id, :ab_test, :ab_sample_percent])

  # One message for each person on the list, ready to be stored.
  defp queue_rows(campaign) do
    now = now()
    render = Map.new([nil, "a", "b"], &{&1, Template.renderer(Campaign.variant_body(campaign, &1) || "")})

    contacts = Repo.all(from(c in Contact, join: m in "list_members", on: m.contact_id == c.id, where: m.list_id == ^campaign.list_id, order_by: c.id), mine(campaign))

    # In an A/B test a random part of the list is given a variant now. Everyone
    # else is queued without one and held until the test is decided, when
    # their message is rewritten with the variant that was chosen.
    variants = if campaign.ab_test, do: AB.assign(for(c <- contacts, c.status != "opted_out", do: c.id), campaign.ab_sample_percent), else: %{}

    contacts
    |> Enum.map(fn contact ->
      variant = Map.get(variants, contact.id)
      body = render[variant].(Template.values(contact))
      held? = campaign.ab_test and variant == nil

      {status, error} =
        cond do
          contact.status == "opted_out" -> {"skipped", "Opted out before the campaign started"}
          body == "" and not held? -> {"skipped", "The message was empty for this contact"}
          true -> {"queued", nil}
        end

      %{account_id: campaign.account_id, campaign_id: campaign.id, contact_id: contact.id, direction: "outbound", kind: "campaign", body: body, segments: Segments.count(body).segments, status: status, error: error, attempts: 0, cost_micros: 0, variant: variant, ab_sample: variant != nil, inserted_at: now, updated_at: now}
    end)
  end

  def pause(%Campaign{} = c) do
    with {:ok, c} <- move(c, ["running"], status: "paused") do
      Runner.stop(c.id)
      announce(c)
      {:ok, c}
    else
      :stale -> {:error, "Only a running campaign can be paused."}
    end
  end

  @doc "Pauses a running campaign because something is wrong that only a person can put right. Its page says what."
  def halt(scope, id, reason) do
    with {:ok, c} <- move(%Campaign{id: id, account_id: scope.account_id}, ["running"], status: "paused", stop_reason: String.slice(reason, 0, 250)) do
      Runner.stop(c.id)
      announce(c)
    end

    :ok
  end

  def resume(%Campaign{} = c) do
    with {:ok, c} <- move(c, ["paused"], status: "running", stop_reason: nil) do
      Runner.start(c)
      announce(c)
      {:ok, c}
    else
      :stale -> {:error, "Only a paused campaign can be resumed."}
    end
  end

  @doc """
  Stops for good. Messages not yet handed to the carrier are never sent; ones
  already sent cannot be recalled. `reason` is given when Volley itself gives
  up on a scheduled campaign that could not start, so its page can say why;
  one that a person has started or unscheduled in the meantime is left alone.
  """
  def cancel(%Campaign{} = c, reason \\ nil) do
    from = if reason, do: ["scheduled"], else: ["running", "paused", "scheduled", "draft"]

    with {:ok, c} <- move(c, from, status: "cancelled", finished_at: now(), scheduled_at: nil, stop_reason: reason) do
      Runner.stop(c.id)
      Repo.update_all(from(m in Message, where: m.campaign_id == ^c.id and m.status == "queued"), [set: [status: "cancelled", updated_at: now()]], mine(c))
      announce(c)
      {:ok, c}
    else
      :stale -> {:error, "This campaign has already finished."}
    end
  end

  def complete(%Campaign{id: id} = campaign) do
    {n, _} = Repo.update_all(from(c in Campaign, where: c.id == ^id and c.status == "running"), [set: [status: "completed", finished_at: now()]], mine(campaign))
    if n > 0, do: announce(campaign)
    :ok
  end

  def set_rate(%Campaign{} = c, rate) when is_integer(rate) and rate in 1..100 do
    c = c |> Ecto.Changeset.change(rate_per_second: rate) |> Repo.update!()
    announce(c)
    {:ok, c}
  end

  # ---- reporting ----

  def empty_stats, do: %{total: 0, queued: 0, sending: 0, sent: 0, delivered: 0, failed: 0, skipped: 0, cancelled: 0, replied: 0, opted_out: 0, segments: 0, cost_micros: 0, handed: 0, done: 0}

  def stats(scope, id), do: Map.get(all_stats(scope, id), id, empty_stats())

  defp all_stats(scope, id \\ nil) do
    q =
      from m in Message,
        where: m.kind == "campaign",
        group_by: [m.campaign_id, m.status],
        select: {m.campaign_id, m.status, count(), sum(fragment("CASE WHEN ? IS NOT NULL THEN 1 ELSE 0 END", m.replied_at)), sum(fragment("CASE WHEN ? IS NOT NULL THEN ? ELSE 0 END", m.sent_at, m.segments)), sum(m.cost_micros)}

    q = if id, do: from(m in q, where: m.campaign_id == ^id), else: q

    # `like` cannot use the index, and one campaign needs only its own.
    from_campaigns = if id, do: dynamic([c], c.opt_out_source == ^"campaign:#{id}"), else: dynamic([c], c.opt_out_source >= "campaign:" and c.opt_out_source < "campaign;")

    opted =
      Repo.all(from(c in Contact, where: ^from_campaigns, where: c.status == "opted_out", group_by: c.opt_out_source, select: {c.opt_out_source, count()}), mine(scope))
      |> Map.new(fn {"campaign:" <> cid, n} -> {String.to_integer(cid), n} end)

    q
    |> Repo.all(mine(scope))
    |> Enum.reduce(%{}, fn {cid, status, n, replied, segments, cost}, acc ->
      s = Map.get(acc, cid, empty_stats())
      s = s |> Map.update!(String.to_existing_atom(status), &(&1 + n)) |> Map.update!(:total, &(&1 + n)) |> Map.update!(:replied, &(&1 + (replied || 0))) |> Map.update!(:segments, &(&1 + (segments || 0))) |> Map.update!(:cost_micros, &(&1 + (cost || 0)))
      Map.put(acc, cid, s)
    end)
    |> Map.new(fn {cid, s} ->
      handed = s.sent + s.delivered + s.failed
      {cid, %{s | handed: handed, done: handed + s.skipped + s.cancelled, opted_out: Map.get(opted, cid, 0)}}
    end)
  end

  @doc "Queued messages held back for their recipient's sending hours, and when the first of them opens."
  def waiting(scope, id) do
    now = now()
    Repo.one(from(m in Message, where: m.campaign_id == ^id and m.status == "queued" and m.not_before > ^DateTime.add(now, 90), select: {count(), min(m.not_before)}), mine(scope))
  end

  @doc """
  Lets go of messages held for their recipient's sending hours, so a running
  campaign looks at each of them again. Called when the hours change: people
  held under the old ones may be textable now. A message waiting for a busy
  carrier carries that carrier's answer, and keeps its delay. With a contact
  id, only that person's messages.
  """
  def recheck_hours(scope, contact_id \\ nil) do
    held = from m in Message, where: m.account_id == ^scope.account_id and m.kind == "campaign" and m.status == "queued" and is_nil(m.error) and not is_nil(m.not_before)
    held = if contact_id, do: from(m in held, where: m.contact_id == ^contact_id), else: held
    {n, _} = Repo.update_all(held, [set: [not_before: nil]], mine(scope))
    n
  end

  def failure_reasons(scope, id) do
    Repo.all(from(m in Message, where: m.campaign_id == ^id and m.status == "failed", group_by: m.error, order_by: [desc: count()], select: {m.error, count()}, limit: 8), mine(scope))
  end

  def recipients(scope, id, opts \\ %{}) do
    q = from m in Message, where: m.campaign_id == ^id and m.kind == "campaign", join: c in assoc(m, :contact), preload: [contact: c], order_by: [desc: m.updated_at, desc: m.id], limit: ^Map.get(opts, :limit, 50), offset: ^Map.get(opts, :offset, 0)

    q =
      case Map.get(opts, :status) do
        "replied" -> from m in q, where: not is_nil(m.replied_at)
        "queued" -> from m in q, where: m.status in ["queued", "sending"]
        s when s in ["sent", "delivered", "failed", "skipped", "cancelled"] -> from m in q, where: m.status == ^s
        _ -> q
      end

    Repo.all(q, mine(scope))
  end

  @doc "Messages handed to the carrier in each of the last `seconds` seconds, oldest first."
  def throughput(scope, id, seconds \\ 60) do
    now = now()
    from = DateTime.add(now, -(seconds - 1))
    rows = Repo.all(from(m in Message, where: m.campaign_id == ^id and m.sent_at >= ^from, group_by: m.sent_at, select: {m.sent_at, count()}), mine(scope)) |> Map.new(fn {t, n} -> {DateTime.to_unix(t), n} end)
    start = DateTime.to_unix(from)
    for t <- start..(start + seconds - 1), do: Map.get(rows, t, 0)
  end

  @doc "What a campaign would cost and how it would be sent, before it exists."
  def estimate(scope, body, list_id, settings \\ nil) do
    settings = settings || Settings.all(scope)
    counts = Volley.Audience.list_counts(scope, list_id)
    sample = list_id && Volley.Audience.sample_contact(scope, list_id)
    values = if sample, do: Template.values(sample), else: %{"first_name" => "Alex", "last_name" => "Morgan", "full_name" => "Alex Morgan", "company" => "Acme Co"}
    preview = Template.render(body || "", values)
    count = Segments.count(preview)
    price = Settings.price_micros(settings)
    %{counts: counts, preview: preview, count: count, sample: sample, cost_micros: count.segments * counts.subscribed * price, price_micros: price}
  end

  @doc """
  What sending would really come to, worked out person by person: a long name,
  or one with a letter outside the standard alphabet, can push a message into
  another part for some people and not others. With two bodies (an A/B test)
  each person is counted at the dearer, since either may win.

  `parts` says how many people get a message of how many parts, `unicode` how
  many get one part more than others only because of a letter in their details.
  """
  def forecast(scope, bodies, list_id, settings \\ nil) do
    settings = settings || Settings.all(scope)
    contacts = Repo.all(from(c in Contact, join: m in "list_members", on: m.contact_id == c.id, where: m.list_id == ^list_id and c.status == "subscribed"), mine(scope))
    # A message without merge fields is the same for everyone, and is counted once.
    plain? = Enum.all?(bodies, &(Template.fields(&1) == []))
    renderers = Enum.map(bodies, &Template.renderer/1)
    whole = if plain?, do: dearest(renderers, %{})

    counts = Enum.map(contacts, fn c -> whole || dearest(renderers, Template.values(c)) end)
    parts = counts |> Enum.map(& &1.segments) |> Enum.frequencies()
    usual = parts |> Enum.max_by(fn {segments, n} -> {n, -segments} end, fn -> {0, 0} end) |> elem(0)
    standard? = Enum.all?(bodies, &(Segments.count(&1).encoding == :gsm7))
    segments = Enum.sum(for {s, n} <- parts, do: s * n)

    %{
      people: length(contacts),
      parts: parts |> Map.delete(0) |> Enum.sort(),
      empty: Map.get(parts, 0, 0),
      usual: usual,
      unicode: if(standard?, do: Enum.count(counts, &(&1.encoding == :ucs2 and &1.segments > usual)), else: 0),
      cost_micros: segments * Settings.price_micros(settings)
    }
  end

  defp dearest(renderers, values), do: renderers |> Enum.map(&Segments.count(&1.(values))) |> Enum.max_by(& &1.segments)

  def announce(%Campaign{} = c), do: Events.broadcast(c, "campaigns", {:campaign, c.id})

  defp now, do: DateTime.utc_now(:second)
end
