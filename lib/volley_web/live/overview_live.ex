defmodule VolleyWeb.OverviewLive do
  use VolleyWeb, :live_view
  alias Volley.{Stats, Campaigns, Messaging}

  def mount(_params, _session, socket) do
    if connected?(socket), do: Volley.Events.subscribe(socket.assigns.current_scope, ~w(campaigns inbox audience))
    {:ok, socket |> assign(page_title: "Overview", reload_pending: false) |> load()}
  end

  def handle_info(:reload, socket), do: {:noreply, socket |> assign(reload_pending: false) |> load()}
  def handle_info(_, socket), do: {:noreply, VolleyWeb.Nav.soon(socket, 600)}

  defp load(socket) do
    scope = socket.assigns.current_scope
    campaigns = Campaigns.list(scope)
    daily = Stats.daily(scope, 14, socket.assigns.zone)

    assign(socket,
      o: Stats.overview(scope, 30),
      daily: daily,
      peak: daily |> Enum.map(&(&1.delivered + &1.waiting + &1.failed)) |> Enum.max() |> max(1),
      active: Enum.filter(campaigns, &(&1.campaign.status in ["running", "paused", "scheduled"])),
      recent: campaigns |> Enum.filter(&(&1.campaign.status in ["completed", "cancelled"])) |> Enum.sort_by(& &1.campaign.finished_at, {:desc, DateTime}) |> Enum.take(5),
      any_campaigns: campaigns != [],
      conversations: Messaging.conversations(scope, %{limit: 5})
    )
  end

  defp scale(peak) do
    step = Enum.find([5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10_000, 25_000, 50_000, 100_000, 500_000], &(&1 * 4 >= peak)) || 1_000_000
    {step * 4, [step * 4, step * 3, step * 2, step]}
  end

  def render(assigns) do
    {top, ticks} = scale(assigns.peak)
    assigns = assign(assigns, top: top, ticks: ticks)

    ~H"""
    <Layouts.app flash={@flash} active={:overview} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head">
        <div>
          <h1>Overview</h1>
          <p>The last 30 days across every campaign.</p>
        </div>
        <.link navigate={~p"/campaigns/new"} class="btn primary"><.icon name="plus" />New campaign</.link>
      </header>

      <section class="tiles">
        <div class="tile">
          <span class="tile-label">Messages sent</span>
          <strong>{num(@o.sent)}</strong>
          <span class="tile-sub">{num(@o.segments)} parts · {money(@o.cost_micros)}</span>
        </div>
        <div class="tile">
          <span class="tile-label"><i class="dot d-delivered"></i>Delivered</span>
          <strong>{pct(@o.delivered, @o.delivered + @o.failed)}</strong>
          <span class="tile-sub">{num(@o.delivered)} confirmed · {num(@o.failed)} failed</span>
        </div>
        <div class="tile">
          <span class="tile-label"><i class="dot d-replied"></i>Replied</span>
          <strong>{pct(@o.replied, @o.delivered)}</strong>
          <span class="tile-sub">{counted(@o.replied, "person", "people")} wrote back</span>
        </div>
        <div class="tile">
          <span class="tile-label"><i class="dot d-opted"></i>Opted out</span>
          <strong>{pct(@o.opted_out, @o.delivered)}</strong>
          <span class="tile-sub">{counted(@o.opted_out, "person", "people")} replied STOP</span>
        </div>
      </section>

      <div class="grid-2">
        <section class="card">
          <header class="card-head">
            <div>
              <h2>Messages by day</h2>
              <p>Last 14 days · sent, by outcome</p>
            </div>
            <div class="legend"><span><i class="sw d-delivered"></i>Delivered</span><span :if={Enum.any?(@daily, &(&1.waiting > 0))}><i class="sw d-sent"></i>Awaiting receipt</span><span><i class="sw d-failed"></i>Failed</span></div>
          </header>
          <div class="chart" :if={@o.sent > 0 or @peak > 1}>
            <svg viewBox="0 0 720 262" aria-hidden="true">
              <g :for={{t, i} <- Enum.with_index(@ticks)}>
                <line x1="44" x2="712" y1={20 + i * 50} y2={20 + i * 50} class="grid" />
                <text x="36" y={24 + i * 50} class="axis" text-anchor="end">{short(t)}</text>
              </g>
              <line x1="44" x2="712" y1="220" y2="220" class="base" />
              <g :for={{d, i} <- Enum.with_index(@daily)} class="bar" data-tip={"#{Calendar.strftime(d.date, "%a %b")} #{d.date.day}: #{num(d.delivered)} delivered, #{if d.waiting > 0, do: "#{num(d.waiting)} awaiting a receipt, "}#{num(d.failed)} failed"}>
                <rect x={48 + i * 47.4} y="14" width="44" height="210" class="hit" />
                <rect :if={d.delivered > 0} x={56 + i * 47.4} y={220 - d.delivered * 200 / @top} width="28" height={max(d.delivered * 200 / @top, 1.5)} rx="3" class="b-delivered" />
                <rect :if={d.waiting > 0} x={56 + i * 47.4} y={220 - (d.delivered + d.waiting) * 200 / @top - if(d.delivered > 0, do: 2, else: 0)} width="28" height={max(d.waiting * 200 / @top, 1.5)} rx="2" class="b-sent" />
                <rect :if={d.failed > 0} x={56 + i * 47.4} y={220 - (d.delivered + d.waiting + d.failed) * 200 / @top - if(d.waiting > 0 and d.delivered > 0, do: 4, else: 2)} width="28" height={max(d.failed * 200 / @top, 1.5)} rx="2" class="b-failed" />
                <text x={70 + i * 47.4} y="243" class="axis" text-anchor="middle">{if rem(i, 2) == 1 or i == 13, do: "#{Calendar.strftime(d.date, "%b")} #{d.date.day}", else: ""}</text>
              </g>
            </svg>
            <%!-- The same figures for anyone who cannot see the bars or point at them. --%>
            <table class="sr" id="daily-figures">
              <caption>Messages on each of the last 14 days</caption>
              <thead><tr><th scope="col">Day</th><th scope="col">Delivered</th><th scope="col">Awaiting receipt</th><th scope="col">Failed</th></tr></thead>
              <tbody><tr :for={d <- @daily}><th scope="row">{Calendar.strftime(d.date, "%A, %B")} {d.date.day}</th><td>{num(d.delivered)}</td><td>{num(d.waiting)}</td><td>{num(d.failed)}</td></tr></tbody>
            </table>
          </div>
          <.empty :if={@o.sent == 0 and @peak <= 1} icon="campaigns" title="Nothing sent yet" body="Once a campaign goes out, each day's deliveries and failures appear here." />
        </section>

        <section class="card">
          <header class="card-head">
            <div>
              <h2>Latest replies</h2>
              <p>{if @unread > 0, do: "#{@unread} unread", else: "All caught up"}</p>
            </div>
            <.link navigate={~p"/inbox"} class="link">Open inbox<.icon name="arrow" /></.link>
          </header>
          <ul class="convo-list compact" :if={@conversations != []}>
            <li :for={c <- @conversations}>
              <.link navigate={~p"/inbox/#{c.contact.id}"}>
                <span class="avatar">{initials(c.contact)}</span>
                <span class="convo-text">
                  <strong>{contact_name(c.contact)}<i :if={c.contact.unread > 0} class="unread-dot"><span class="sr">unread</span></i></strong>
                  <small>{if c.last_direction == "outbound", do: "You: "}{c.last}</small>
                </span>
                <time>{ago(c.contact.last_inbound_at)}</time>
              </.link>
            </li>
          </ul>
          <.empty :if={@conversations == []} icon="inbox" title="No replies yet" body="When someone answers a campaign, the conversation shows up here." />
        </section>
      </div>

      <section class="card" :if={@active != []}>
        <header class="card-head"><div><h2>In progress</h2><p>Sending now, paused or scheduled</p></div></header>
        <table class="table">
          <thead><tr><th>Campaign</th><th>Status</th><th class="wide-col">Progress</th><th class="num">Delivered</th><th class="num">Replied</th></tr></thead>
          <tbody>
            <tr :for={%{campaign: c, stats: s} <- @active} phx-click={JS.navigate(~p"/campaigns/#{c.id}")} class="clickable">
              <td><.link navigate={~p"/campaigns/#{c.id}"} class="strong">{c.name}</.link><small>{c.list && c.list.name}</small></td>
              <td><.pill status={c.status} /></td>
              <td class="wide-col">
                <span :if={c.status == "scheduled"} class="muted">Starts {at(c.scheduled_at, @zone)}</span>
                <div :if={c.status != "scheduled"} class="progress">
                  <div class="progress-bar"><i style={"width:#{ratio(s.done, s.total)}%"}></i></div>
                  <span>{num(s.done)} of {num(s.total)}</span>
                </div>
              </td>
              <td class="num">{num(s.delivered)}</td>
              <td class="num">{num(s.replied)}</td>
            </tr>
          </tbody>
        </table>
      </section>

      <section class="card">
        <header class="card-head">
          <div><h2>Recently finished</h2><p>How the last campaigns did</p></div>
          <.link navigate={~p"/campaigns"} class="link">All campaigns<.icon name="arrow" /></.link>
        </header>
        <table class="table" :if={@recent != []}>
          <thead><tr><th>Campaign</th><th>Finished</th><th class="num">Sent</th><th class="num">Delivered</th><th class="num">Replied</th><th class="num">Opted out</th><th class="num">Cost</th></tr></thead>
          <tbody>
            <tr :for={%{campaign: c, stats: s} <- @recent} phx-click={JS.navigate(~p"/campaigns/#{c.id}")} class="clickable">
              <td><.link navigate={~p"/campaigns/#{c.id}"} class="strong">{c.name}</.link><small>{c.list && c.list.name}</small></td>
              <td class="muted">{ago(c.finished_at)}</td>
              <td class="num">{num(s.handed)}</td>
              <td class="num">{pct(s.delivered, s.delivered + s.failed)}</td>
              <td class="num">{pct(s.replied, s.delivered)}</td>
              <td class="num">{pct(s.opted_out, s.delivered)}</td>
              <td class="num">{money(s.cost_micros)}</td>
            </tr>
          </tbody>
        </table>
        <.empty :if={@recent == [] and not @any_campaigns} icon="campaigns" title="No campaigns yet" body="Import your contacts, write a message, and send your first campaign.">
          <.link navigate={~p"/contacts"} class="btn">Import contacts</.link>
        </.empty>
        <.empty :if={@recent == [] and @any_campaigns} icon="clock" title="Nothing has finished yet" body="Finished campaigns are listed here with their results." />
      </section>
    </Layouts.app>
    """
  end

  defp short(n) when n >= 1000, do: "#{:erlang.float_to_binary(n / 1000, decimals: if(rem(n, 1000) == 0, do: 0, else: 1))}k"
  defp short(n), do: to_string(n)
end
