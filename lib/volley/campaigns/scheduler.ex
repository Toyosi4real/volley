defmodule Volley.Campaigns.Scheduler do
  @moduledoc "Launches scheduled campaigns when their time comes, and picks up after a restart."
  use GenServer
  import Ecto.Query
  require Logger
  alias Volley.{Repo, Campaign, Message, Campaigns}
  alias Volley.Campaigns.Runner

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
    run_due()
    Process.send_after(self(), :tick, 1000)
    {:noreply, state}
  end

  @doc "Launches every scheduled campaign whose time has passed."
  def run_due(now \\ DateTime.utc_now()) do
    for c <- Repo.all(from c in Campaign, where: c.status == "scheduled" and c.scheduled_at <= ^now) do
      case Campaigns.launch(c) do
        {:ok, _} -> :ok
        {:error, why} ->
          Logger.warning("scheduled campaign #{c.id} could not start: #{why}")
          Campaigns.cancel(c)
      end
    end

    :ok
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
    {interrupted, _} = Repo.update_all(from(m in Message, where: m.status == "sending"), set: [status: "failed", error: "Interrupted by a restart: it may or may not have been sent", updated_at: now])
    # A typed reply that was waiting for a busy carrier had its own process, which is gone.
    {waiting, _} = Repo.update_all(from(m in Message, where: m.status == "queued" and m.kind != "campaign"), set: [status: "failed", error: "Not sent: Volley restarted while the carrier was busy", updated_at: now])
    running = Repo.all(from c in Campaign, where: c.status == "running", select: c.id)
    Enum.each(running, &Runner.start/1)
    %{resumed: length(running), interrupted: interrupted, unsent: waiting}
  end
end
