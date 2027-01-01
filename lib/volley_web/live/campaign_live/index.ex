defmodule VolleyWeb.CampaignLive.Index do
  use VolleyWeb, :live_view
  alias Volley.Campaigns

  @tabs [{"all", "All"}, {"running", "Sending"}, {"scheduled", "Scheduled"}, {"draft", "Drafts"}, {"completed", "Completed"}, {"cancelled", "Cancelled"}]

  def mount(_params, _session, socket) do
    if connected?(socket), do: Volley.Events.subscribe(socket.assigns.current_scope, "campaigns")
    {:ok, socket |> assign(page_title: "Campaigns", reload_pending: false, tab: "all", tabs: @tabs) |> load()}
  end

  def handle_params(params, _uri, socket) do
    tab = if params["status"] in Enum.map(@tabs, &elem(&1, 0)), do: params["status"], else: "all"
    {:noreply, assign(socket, tab: tab)}
  end

  def handle_info(:reload, socket), do: {:noreply, socket |> assign(reload_pending: false) |> load()}
  def handle_info(_, socket), do: {:noreply, VolleyWeb.Nav.soon(socket, 500)}

  defp load(socket), do: assign(socket, rows: Campaigns.list(socket.assigns.current_scope))

  defp in_tab?(_, "all"), do: true
  defp in_tab?(%{campaign: c}, "running"), do: c.status in ["running", "paused"]
  defp in_tab?(%{campaign: c}, tab), do: c.status == tab

  def render(assigns) do
    assigns = assign(assigns, shown: Enum.filter(assigns.rows, &in_tab?(&1, assigns.tab)), counts: Map.new(assigns.tabs, fn {k, _} -> {k, Enum.count(assigns.rows, &in_tab?(&1, k))} end))

    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head">
        <div>
          <h1>Campaigns</h1>
          <p>One message to one list, sent at a pace you set.</p>
        </div>
        <.link navigate={~p"/campaigns/new"} class="btn primary"><.icon name="plus" />New campaign</.link>
      </header>

      <nav class="tabs" aria-label="Filter campaigns">
        <.link :for={{key, label} <- @tabs} patch={if key == "all", do: ~p"/campaigns", else: ~p"/campaigns?status=#{key}"} class={@tab == key && "on"} aria-current={@tab == key && "true"}>{label}<b>{@counts[key]}</b></.link>
      </nav>

      <section class="card">
        <table class="table" :if={@shown != []}>
          <thead><tr><th>Campaign</th><th>Status</th><th class="wide-col">Progress</th><th class="num">Delivered</th><th class="num">Replied</th><th class="num">Opted out</th><th class="num">Cost</th></tr></thead>
          <tbody>
            <tr :for={%{campaign: c, stats: s} <- @shown} phx-click={JS.navigate(~p"/campaigns/#{c.id}")} class="clickable">
              <td>
                <.link navigate={~p"/campaigns/#{c.id}"} class="strong">{c.name}</.link>
                <span :if={c.ab_test} class="tag ab-tag" title={if c.ab_winner, do: "A/B test: variant #{String.upcase(c.ab_winner)} went to everyone else", else: "A/B test"}>A/B{if c.ab_winner, do: " · #{String.upcase(c.ab_winner)}"}</span>
                <small>{(c.list && c.list.name) || "List deleted"} · {cond do
                  c.status == "scheduled" -> "starts #{at(c.scheduled_at, @zone)}"
                  c.started_at -> "started #{ago(c.started_at)}"
                  true -> "created #{ago(c.inserted_at)}"
                end}</small>
              </td>
              <td><.pill status={c.status} /></td>
              <td class="wide-col">
                <div :if={s.total > 0} class="progress">
                  <div class="progress-bar split">
                    <i class="d-delivered" style={"width:#{ratio(s.delivered, s.total)}%"}></i>
                    <i class="d-sent" style={"width:#{ratio(s.sent + s.sending, s.total)}%"}></i>
                    <i class="d-failed" style={"width:#{ratio(s.failed, s.total)}%"}></i>
                    <i class="d-skipped" style={"width:#{ratio(s.skipped + s.cancelled, s.total)}%"}></i>
                  </div>
                  <span>{num(s.done)} of {num(s.total)}</span>
                </div>
                <span :if={s.total == 0} class="muted">Not started</span>
              </td>
              <td class="num">{if s.handed > 0, do: pct(s.delivered, s.delivered + s.failed), else: "–"}</td>
              <td class="num">{if s.delivered > 0, do: pct(s.replied, s.delivered), else: "–"}</td>
              <td class="num">{if s.delivered > 0, do: pct(s.opted_out, s.delivered), else: "–"}</td>
              <td class="num">{if s.cost_micros > 0, do: money(s.cost_micros), else: "–"}</td>
            </tr>
          </tbody>
        </table>
        <.empty :if={@shown == [] and @rows == []} icon="campaigns" title="No campaigns yet" body="Write a message, pick a list, and Volley sends it at the pace you choose, inside each person's sending hours.">
          <.link navigate={~p"/campaigns/new"} class="btn primary">New campaign</.link>
        </.empty>
        <.empty :if={@shown == [] and @rows != []} icon="search" title="Nothing here" body="No campaigns have this status right now." />
      </section>
    </Layouts.app>
    """
  end
end
