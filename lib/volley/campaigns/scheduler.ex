defmodule Volley.Campaigns.Scheduler do
  @moduledoc """
  Launches scheduled campaigns when their time comes, picks up after a
  restart, and revives a campaign whose process died.

  The one part that looks across accounts (`account_id: :any`), and only to
  find what is due. Each campaign is then launched within its own account.
  """
  use GenServer
  import Ecto.Query
  require Logger
  alias Volley.{Repo, Campaign, Message, Campaigns, Settings}
  alias Volley.Accounts.Scope
  alias Volley.Campaigns.Runner

  @everyone [account_id: :any]

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    report = recover()
    if report.resumed > 0 or report.interrupted > 0, do: Logger.info("resumed #{report.resumed} campaign(s); #{report.interrupted} message(s) were mid-send at the last stop and are marked failed")
    Process.send_after(self(), :tick, 1000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, state) do
    guarded("starting scheduled campaigns", &run_due/0)
    guarded("looking after running campaigns", &watch/0)
    Process.send_after(self(), :tick, 1000)
    {:noreply, state}
  end

  # Trouble with the database, or with one campaign, is logged and tried again
  # on the next tick. Dying of it would mark every message in the carrier's
  # hands as interrupted, and dying of it repeatedly would take Volley down.
  defp guarded(what, fun) do
    fun.()
  rescue
    error -> Logger.error("#{what} failed, and will be tried again: #{Exception.message(error)}")
  end

  @doc "Launches every scheduled campaign whose time has passed."
  def run_due(now \\ DateTime.utc_now()) do
    due = from c in Campaign, where: c.status == "scheduled" and c.scheduled_at <= ^now

    # Each is read again when its turn comes: starting the one before can take a while, and it may have been rescheduled.
    for id <- Repo.all(from(c in due, select: c.id), @everyone), c = Repo.one(from(c in due, where: c.id == ^id), @everyone) do
      guarded("starting campaign #{c.id}", fn ->
        case Campaigns.launch(c) do
          {:ok, _} ->
            :ok

          {:error, why} ->
            Logger.warning("scheduled campaign #{c.id} could not start: #{why}")
            Campaigns.cancel(c, "It was due to start #{VolleyWeb.Format.at(c.scheduled_at, Settings.get(Scope.of(c), "default_timezone"))}, but could not. #{why}")
        end
      end)
    end

    :ok
  end

  @unanswered_after 120

  @doc """
  Keeps running campaigns moving. One whose process died gets a new one, and a message still marked
  `sending` long after any carrier would have answered is marked failed:
  whatever was sending it is gone, and one such message would otherwise keep
  its campaign from ever finishing.
  """
  def watch(now \\ DateTime.utc_now(:second)) do
    running = running()
    ids = Enum.map(running, & &1.id)
    cutoff = DateTime.add(now, -@unanswered_after)

    {lost, _} =
      Repo.update_all(
        from(m in Message, where: m.status == "sending" and m.updated_at < ^cutoff and (m.campaign_id in ^ids or is_nil(m.campaign_id))),
        [set: [status: "failed", error: "The carrier never answered: it may or may not have been sent", updated_at: now]],
        @everyone
      )

    restarted = Enum.reject(running, &Runner.running?(&1.id))
    Enum.each(restarted, &Runner.start/1)
    %{restarted: length(restarted), lost: lost}
  end

  @doc """
  After a restart: a message that was mid-send when the process died may or
  may not have reached the carrier. Sending it again could text someone
  twice, so it is marked failed and left for a person to judge. Campaigns
  that were running carry on with what is still queued. A reply that was
  waiting to be tried again certainly was not sent, and says so.
  """
  def recover do
    now = DateTime.utc_now(:second)
    {interrupted, _} = Repo.update_all(from(m in Message, where: m.status == "sending"), [set: [status: "failed", error: "Interrupted by a restart: it may or may not have been sent", updated_at: now]], @everyone)
    # A typed reply that was waiting for a busy carrier had its own process, which is gone.
    {waiting, _} = Repo.update_all(from(m in Message, where: m.status == "queued" and m.kind != "campaign"), [set: [status: "failed", error: "Not sent: Volley restarted while the carrier was busy", updated_at: now]], @everyone)
    running = running()
    Enum.each(running, &Runner.start/1)
    %{resumed: length(running), interrupted: interrupted, unsent: waiting}
  end

  defp running, do: Repo.all(from(c in Campaign, where: c.status == "running"), @everyone)
end
