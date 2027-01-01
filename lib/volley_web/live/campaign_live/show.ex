defmodule VolleyWeb.CampaignLive.Show do
  use VolleyWeb, :live_view
  alias Volley.{Campaigns, ABTest}
  alias Volley.Campaigns.AB

  @filters [{"all", "Everyone"}, {"delivered", "Delivered"}, {"sent", "Awaiting receipt"}, {"queued", "Queued"}, {"replied", "Replied"}, {"failed", "Failed"}, {"skipped", "Skipped"}]

  def mount(%{"id" => id}, _session, socket) do
    scope = socket.assigns.current_scope

    case Integer.parse(id) do
      {id, ""} ->
        case Campaigns.get(scope, id) do
          nil -> {:ok, socket |> put_flash(:error, "That campaign no longer exists.") |> push_navigate(to: ~p"/campaigns")}
          campaign ->
            if connected?(socket) do
              Volley.Events.subscribe(scope, "campaigns")
              Process.send_after(self(), :second, 1000)
            end

            {:ok, socket |> assign(page_title: campaign.name, id: id, filter: "all", filters: @filters, ask: nil, limit: 25, reload_pending: false) |> load()}
        end

      _ ->
        {:ok, push_navigate(socket, to: ~p"/campaigns")}
    end
  end

  def handle_info({_, id}, %{assigns: %{id: id}} = socket), do: {:noreply, VolleyWeb.Nav.soon(socket, 300)}
  def handle_info(:reload, socket), do: {:noreply, socket |> assign(reload_pending: false) |> load()}

  def handle_info(:second, socket) do
    Process.send_after(self(), :second, 1000)
    {:noreply, if(socket.assigns.c && socket.assigns.c.status == "running", do: assign(socket, now: DateTime.utc_now(), pace: Campaigns.throughput(socket.assigns.current_scope, socket.assigns.id), waiting: Campaigns.waiting(socket.assigns.current_scope, socket.assigns.id)), else: socket)}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  def handle_event("filter", %{"f" => f}, socket), do: {:noreply, socket |> assign(filter: f, limit: 25) |> load()}
  def handle_event("more", _, socket), do: {:noreply, socket |> assign(limit: socket.assigns.limit + 50) |> load()}
  def handle_event("ask", %{"what" => what}, socket), do: {:noreply, assign(socket, ask: what)}
  def handle_event("dismiss", _, socket), do: {:noreply, assign(socket, ask: nil)}

  def handle_event("rate", %{"rate" => rate}, socket) do
    with {r, ""} when r in 1..100 <- Integer.parse(rate), do: Campaigns.set_rate(socket.assigns.c, r)
    {:noreply, load(socket)}
  end

  def handle_event("choose", %{"v" => variant}, socket) do
    socket = assign(socket, ask: nil)

    case AB.choose(Campaigns.get(socket.assigns.current_scope, socket.assigns.id), variant) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, "Variant #{String.upcase(variant)} goes to everyone else.") |> load()}
      {:error, why} -> {:noreply, socket |> put_flash(:error, why) |> load()}
    end
  end

  def handle_event(action, _, socket) when action in ~w(pause resume cancel launch delete) do
    c = Campaigns.get(socket.assigns.current_scope, socket.assigns.id)

    result =
      case action do
        _ when c == nil -> {:error, "That campaign no longer exists."}
        "pause" -> Campaigns.pause(c)
        "resume" -> Campaigns.resume(c)
        "cancel" -> Campaigns.cancel(c)
        "launch" -> Campaigns.launch(c)
        "delete" -> Campaigns.delete(c)
      end

    socket = assign(socket, ask: nil)

    case {action, result} do
      {"delete", :ok} -> {:noreply, socket |> put_flash(:info, "Campaign deleted.") |> push_navigate(to: ~p"/campaigns")}
      {_, {:error, why}} -> {:noreply, socket |> put_flash(:error, why) |> load()}
      _ -> {:noreply, load(socket)}
    end
  end

  defp load(socket) do
    %{id: id, current_scope: scope} = socket.assigns

    case Campaigns.get(scope, id) do
      nil ->
        assign(socket, c: nil)

      c ->
        assign(socket,
          c: c,
          s: Campaigns.stats(scope, id),
          reasons: Campaigns.failure_reasons(scope, id),
          waiting: Campaigns.waiting(scope, id),
          pace: Campaigns.throughput(scope, id),
          people: Campaigns.recipients(scope, id, %{status: socket.assigns.filter, limit: socket.assigns.limit}),
          now: DateTime.utc_now(),
          ahead: c.status in ["draft", "scheduled"] && c.list_id && ahead(scope, c),
          ab: c.ab_test && ab_view(scope, c)
        )
    end
  end

  # What a campaign that has not started is going to do.
  defp ahead(scope, c) do
    settings = Volley.Settings.all(scope)
    {from, to} = Volley.Settings.quiet_window(settings)

    %{
      forecast: Campaigns.forecast(scope, if(c.ab_test, do: [c.body, c.body_b], else: [c.body]), c.list_id, settings),
      opted_out: Volley.Audience.list_counts(scope, c.list_id).opted_out,
      hours: "#{Volley.QuietHours.format_minutes(from)} to #{Volley.QuietHours.format_minutes(to)}"
    }
  end

  # Everything the A/B card shows, worked out from the campaign and its live figures.
  defp ab_view(scope, c) do
    figures = AB.figures(scope, c.id)
    top = Enum.max([ABTest.rate(figures["a"]), ABTest.rate(figures["b"]), 0.0001])
    open = AB.open?(c)
    stopped = c.status == "cancelled" and open

    variants =
      for v <- ["a", "b"] do
        f = figures[v]
        %{key: v, name: String.upcase(v), body: Volley.Campaign.variant_body(c, v), f: f, rate: ABTest.rate(f), width: ABTest.rate(f) / top * 100, chosen: c.ab_winner == v, won: c.ab_winner == v and c.ab_result["outcome"] == "winner"}
      end

    %{
      variants: variants,
      phase: c.ab_phase,
      open: open,
      stopped: stopped,
      held: AB.held(scope, c.id),
      others: AB.others(scope, c.id),
      group: figures["a"]["group"] + figures["b"]["group"],
      sent: figures["a"]["sent"] + figures["b"]["sent"],
      can_choose: c.ab_phase in ["waiting", "undecided"] and c.status in ["running", "paused"],
      verdict: if(c.ab_result && not stopped, do: ABTest.explain(c.ab_result, c.ab_winner)),
      tone: cond do
        c.ab_result == nil -> nil
        c.ab_result["outcome"] == "winner" -> "win"
        c.ab_phase == "undecided" -> "ask"
        true -> "unsure"
      end
    }
  end

  defp ab_state(_c, %{stopped: true}), do: {"cancelled", "Cancelled before a winner"}
  defp ab_state(%{ab_phase: "testing"}, _), do: {"running", "Sending the test"}
  defp ab_state(%{ab_phase: "waiting", status: "paused"}, _), do: {"paused", "Paused while waiting"}
  defp ab_state(%{ab_phase: "waiting"}, _), do: {"running", "Waiting for replies"}
  defp ab_state(%{ab_phase: "undecided"}, _), do: {"paused", "Needs your choice"}
  defp ab_state(%{ab_phase: "decided", ab_winner: w}, %{tone: "win"}), do: {"completed", "Variant #{String.upcase(w)} won"}
  defp ab_state(%{ab_phase: "decided", ab_winner: w}, _), do: {"completed", "Variant #{String.upcase(w)} sent"}
  defp ab_state(_, _), do: {"draft", "Not started"}

  # Where each of the three steps stands: done, now or todo.
  defp ab_steps(c, ab, zone, now) do
    {one, two, three} =
      case c.ab_phase do
        "testing" -> {"now", "todo", "todo"}
        p when p in ["waiting", "undecided"] -> {"done", "now", "todo"}
        "decided" -> {"done", "done", if(c.status == "completed", do: "done", else: "now")}
        _ -> {"todo", "todo", "todo"}
      end

    [
      {one, "Test groups sent",
       cond do
         c.ab_phase == nil -> "#{c.ab_sample_percent}% of the list, half to each variant"
         c.ab_phase == "testing" -> "#{num(ab.sent)} of #{num(ab.group)} sent"
         true -> "#{num(ab.sent)} sent, to two random groups"
       end},
      {two, "Wait for replies",
       cond do
         c.ab_phase == "waiting" and c.status == "running" -> "Decides #{until(c.ab_decide_at, now)}, at #{clock(c.ab_decide_at, zone)}"
         c.ab_phase == "waiting" -> "Paused. Due to decide at #{clock(c.ab_decide_at, zone)}"
         c.ab_phase == "undecided" -> "The wait is over, with no clear winner"
         c.ab_phase == "decided" -> "Decided #{at(c.ab_decided_at, zone)}"
         true -> "#{wait(c.ab_wait_minutes)} after the last test message"
       end},
      {three, "Winner to everyone else",
       cond do
         c.ab_phase == "decided" -> "Variant #{String.upcase(c.ab_winner)} to #{counted(ab.others, "person", "people")}"
         ab.held > 0 -> "#{counted(ab.held, "person is", "people are")} held back until then"
         true -> "Everyone outside the test groups"
       end}
    ]
  end

  defp spark(values) do
    top = max(Enum.max(values), 1)
    n = length(values)
    values |> Enum.with_index() |> Enum.map_join(" ", fn {v, i} -> "#{Float.round(i * 300 / (n - 1), 1)},#{Float.round(46 - v * 42 / top, 1)}" end)
  end

  defp held?(c, m), do: c.ab_test and m.variant == nil and m.status == "queued"

  defp filter_count(s, "all"), do: s.total
  defp filter_count(s, "queued"), do: s.queued + s.sending
  defp filter_count(s, "skipped"), do: s.skipped
  defp filter_count(s, key), do: Map.get(s, String.to_existing_atom(key), 0)

  def render(%{c: nil} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <.empty icon="campaigns" title="This campaign was deleted" body="It no longer exists."><.link navigate={~p"/campaigns"} class="btn">Back to campaigns</.link></.empty>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head">
        <div>
          <.link navigate={~p"/campaigns"} class="crumb"><.icon name="back" />Campaigns</.link>
          <h1>{@c.name} <.pill status={@c.status} /></h1>
          <p>
            {(@c.list && @c.list.name) || "List deleted"}
            <span :if={@c.status == "scheduled"}> · starts {at(@c.scheduled_at, @zone)}</span>
            <span :if={@c.started_at}> · started {at(@c.started_at, @zone)}</span>
            <span :if={@c.finished_at && @c.started_at}> · took {duration(@c.started_at, @c.finished_at)}</span>
          </p>
        </div>
        <div class="actions">
          <button :if={@c.status == "running"} class="btn" phx-click="pause"><.icon name="pause" />Pause</button>
          <button :if={@c.status == "paused"} class="btn primary" phx-click="resume"><.icon name="play" />Resume</button>
          <.link :if={@c.status in ["draft", "scheduled"]} navigate={~p"/campaigns/#{@c.id}/edit"} class="btn"><.icon name="edit" />Edit</.link>
          <.link navigate={~p"/campaigns/new?from=#{@c.id}"} class="btn"><.icon name="copy" />Duplicate</.link>
          <button :if={@c.status in ["draft", "scheduled"]} class="btn primary" phx-click="ask" phx-value-what="launch"><.icon name="campaigns" />Send now</button>
          <button :if={@c.status in ["running", "paused", "scheduled"]} class="btn danger" phx-click="ask" phx-value-what="cancel">Cancel campaign</button>
          <button :if={@c.status in ["draft", "completed", "cancelled"]} class="btn" phx-click="ask" phx-value-what="delete"><.icon name="trash" />Delete</button>
        </div>
      </header>

      <div :if={@c.status == "running" and elem(@waiting, 0) > 0} class="banner wait">
        <.icon name="clock" />
        <span><strong>{num(elem(@waiting, 0))} {if elem(@waiting, 0) == 1, do: "person is", else: "people are"} outside their sending hours.</strong> Their messages wait until morning where they are; the first window opens {at(elem(@waiting, 1), @zone)}.</span>
      </div>
      <div :if={@c.stop_reason && @c.status == "paused"} class="banner wait" id="stop-reason"><.icon name="alert" /><span><strong>Volley paused this campaign.</strong> {@c.stop_reason} {counted(@s.queued, "message is", "messages are")} waiting. Put it right, then resume: nobody is missed or texted twice.</span></div>
      <div :if={@c.stop_reason && @c.status == "cancelled" && !@c.started_at} class="banner wait" id="stop-reason"><.icon name="alert" /><span><strong>Volley cancelled this campaign.</strong> {@c.stop_reason} Nobody was texted. Duplicate it to try again.</span></div>
      <div :if={@c.status == "paused" && !@c.stop_reason} class="banner wait"><.icon name="pause" /><span><strong>Paused.</strong> {counted(@s.queued, "message is", "messages are")} waiting. Nothing more is sent until you resume.</span></div>

      <section :if={@ahead} class="funnel ahead" id="ahead" aria-label="What will be sent">
        <div class="stage">
          <span>Will be texted</span><strong>{num(@ahead.forecast.people - @ahead.forecast.empty)}</strong>
          <small>{if @ahead.forecast.people == 0, do: "nobody on this list can be", else: "as the list is now"}</small>
        </div>
        <div class="stage">
          <span><i class="dot d-opted"></i>Skipped</span><strong>{num(@ahead.opted_out)}</strong>
          <small>opted out</small>
        </div>
        <div class="stage">
          <span>Parts each</span><strong>{@ahead.forecast.parts |> Enum.map(&elem(&1, 0)) |> Enum.min_max(fn -> {0, 0} end) |> then(fn {a, a} -> a; {a, b} -> "#{a}–#{b}" end)}</strong>
          <small>{if length(@ahead.forecast.parts) > 1, do: parts_each(@ahead.forecast), else: "the same for everyone"}</small>
        </div>
        <div class="stage">
          <span>{if @c.ab_test, do: "Cost, at most", else: "Cost"}</span><strong>{money(@ahead.forecast.cost_micros)}</strong>
          <small>{num(Enum.sum_by(@ahead.forecast.parts, fn {p, n} -> p * n end))} parts</small>
        </div>
      </section>
      <.forecast_notes :if={@ahead} f={@ahead.forecast} />

      <section :if={!@ahead} class="funnel">
        <div class="stage">
          <span>Audience</span><strong>{num(@s.total)}</strong>
          <small>{case Enum.reject([@s.skipped > 0 && "#{num(@s.skipped)} skipped", @s.cancelled > 0 && "#{num(@s.cancelled)} cancelled"], &(!&1)) do [] -> "everyone on the list"; parts -> Enum.join(parts, ", ") end}</small>
        </div>
        <div class="stage">
          <span><i class="dot d-sent"></i>Sent</span><strong>{num(@s.handed)}</strong>
          <small>{if @s.queued + @s.sending > 0, do: "#{num(@s.queued + @s.sending)} still queued", else: pct(@s.handed, @s.total) <> " of audience"}</small>
          <div class="stage-bar"><i class="d-sent" style={"width:#{ratio(@s.handed, @s.total)}%"}></i></div>
        </div>
        <div class="stage">
          <span><i class="dot d-delivered"></i>Delivered</span><strong>{num(@s.delivered)}</strong>
          <small>{pct(@s.delivered, @s.delivered + @s.failed)} of those with a receipt</small>
          <div class="stage-bar"><i class="d-delivered" style={"width:#{ratio(@s.delivered, @s.total)}%"}></i></div>
        </div>
        <div class="stage">
          <span><i class="dot d-replied"></i>Replied</span><strong>{num(@s.replied)}</strong>
          <small>{pct(@s.replied, @s.delivered)} of delivered</small>
          <div class="stage-bar"><i class="d-replied" style={"width:#{ratio(@s.replied, @s.total)}%"}></i></div>
        </div>
        <div class="stage">
          <span><i class="dot d-failed"></i>Failed</span><strong>{num(@s.failed)}</strong>
          <small>{pct(@s.failed, @s.delivered + @s.failed)} of those with a receipt</small>
          <div class="stage-bar"><i class="d-failed" style={"width:#{ratio(@s.failed, @s.total)}%"}></i></div>
        </div>
        <div class="stage">
          <span><i class="dot d-opted"></i>Opted out</span><strong>{num(@s.opted_out)}</strong>
          <small>{pct(@s.opted_out, @s.delivered)} of delivered</small>
          <div class="stage-bar"><i class="d-opted" style={"width:#{ratio(@s.opted_out, @s.total)}%"}></i></div>
        </div>
      </section>

      <section :if={@ab} class="card ab" id="ab-test">
        <header class="card-head">
          <div>
            <h2>A/B test</h2>
            <p>Two variants, each sent to a random {div(@c.ab_sample_percent, 2)}{if rem(@c.ab_sample_percent, 2) == 1, do: ".5"}% of the list. The one more people reply to goes to everyone else.</p>
          </div>
          <.pill status={elem(ab_state(@c, @ab), 0)} label={elem(ab_state(@c, @ab), 1)} />
        </header>
        <ol class="ab-steps">
          <li :for={{{state, title, detail}, i} <- Enum.with_index(ab_steps(@c, @ab, @zone, @now), 1)} class={"is-#{state}"} aria-current={state == "now" && "step"}>
            <b><.icon :if={state == "done"} name="check" /><span :if={state != "done"}>{i}</span></b>
            <div><strong>{title}</strong><small>{detail}</small></div>
          </li>
        </ol>

        <div :if={@ab.verdict} class={"ab-verdict #{@ab.tone}"} id="ab-verdict" role="status">
          <.icon name={if @ab.tone == "win", do: "check", else: "alert"} />
          <div>
            <strong>{elem(@ab.verdict, 0)}</strong>
            <p>{elem(@ab.verdict, 1)}</p>
          </div>
        </div>
        <div :if={@ab.stopped} class="ab-verdict unsure" id="ab-verdict" role="status">
          <.icon name="ban" />
          <div>
            <strong>Cancelled before a winner was chosen.</strong>
            <p>Only the test groups were texted. Everyone else was held back and got nothing.</p>
          </div>
        </div>

        <div class="ab-grid">
          <article :for={v <- @ab.variants} class={["variant", v.chosen && "chosen"]} id={"variant-#{v.key}"}>
            <header>
              <b class={"vtag #{v.key}"}>{v.name}</b>
              <strong>Variant {v.name}</strong>
              <span :if={v.chosen} class="won-tag"><.icon name="check" />{if v.won, do: "Winner", else: "Sent to everyone else"}</span>
            </header>
            <div class="bubble in static">{v.body}</div>
            <div class="ab-rate">
              <strong>{if v.f["base"] > 0, do: ABTest.percent(v.rate), else: "–"}</strong>
              <span>Reply rate<small>{counted(v.f["replies"], "reply", "replies")} from {counted(v.f["base"], "message", "messages")} that got out</small></span>
            </div>
            <div class="ab-bar" role="img" aria-label={"Reply rate of variant #{v.name}: #{ABTest.percent(v.rate)}"}><i class={v.key} style={"width:#{Float.round(v.width, 1)}%"}></i></div>
            <dl class="ab-nums">
              <div><dt><i class="dot d-sent"></i>Sent</dt><dd>{num(v.f["sent"])}</dd><small>of {num(v.f["group"])}</small></div>
              <div><dt><i class="dot d-delivered"></i>Delivered</dt><dd>{num(v.f["delivered"])}</dd><small>{if v.f["failed"] > 0, do: "#{num(v.f["failed"])} failed", else: "none failed"}</small></div>
              <div><dt><i class="dot d-replied"></i>Replied</dt><dd>{num(v.f["replies"])}</dd><small>not opt-outs</small></div>
              <div><dt><i class="dot d-opted"></i>Opted out</dt><dd>{num(v.f["opted_out"])}</dd><small>{pct(v.f["opted_out"], v.f["base"])}</small></div>
            </dl>
            <button :if={@ab.can_choose} type="button" class={["btn", @ab.phase == "undecided" && "primary"]} phx-click="ask" phx-value-what={"choose-#{v.key}"}>Send {v.name} to everyone else</button>
          </article>
        </div>
        <p class="ab-foot">
          Reply rate counts each person who wrote back with anything other than an opt-out, out of the messages that went out and did not fail.
          A winner is named only when a gap that wide would turn up by chance less than 1 time in 20; otherwise Volley says there is no clear winner.
          <span :if={@c.ab_phase == "decided"}>These figures are live and keep counting late replies; the decision used the ones quoted above.</span>
          <span :if={@ab.can_choose and @ab.phase == "waiting"}>You can end the wait and choose now.</span>
        </p>
      </section>

      <div class="grid-2 even">
        <section class="card pad">
          <header class="card-head flat"><div><h2>Message</h2><p>{if @ahead, do: "Not sent yet", else: "#{num(@s.segments)} parts sent · #{money(@s.cost_micros)}"}</p></div></header>
          <div :if={!@ab} class="bubble in static">{@c.body}</div>
          <div :if={@ab && @c.ab_winner}>
            <small class="bubble-cap"><b class={"vtag sm #{@c.ab_winner}"}>{String.upcase(@c.ab_winner)}</b>Sent to everyone outside the test groups</small>
            <div class="bubble in static">{Volley.Campaign.variant_body(@c, @c.ab_winner)}</div>
          </div>
          <p :if={@ab && !@c.ab_winner} class="muted">Two variants are being tested. Everyone outside the test groups gets the one that is chosen.</p>
          <dl class="facts">
            <div><dt>Pace</dt><dd>{@c.rate_per_second} a second</dd></div>
            <div><dt>Sending hours</dt><dd>{if @c.quiet_hours, do: "Respected", else: "Off"}</dd></div>
            <div><dt>Carrier</dt><dd>{Volley.Carrier.label(@current_scope)}</dd></div>
            <div :if={@ab}><dt>Test group</dt><dd>{@c.ab_sample_percent}% of the list</dd></div>
            <div :if={@ab}><dt>Wait for replies</dt><dd>{wait(@c.ab_wait_minutes)}</dd></div>
            <div :if={@ab}><dt>No clear winner</dt><dd>{if @c.ab_fallback == "ask", do: "Ask me", else: "Send variant A"}</dd></div>
          </dl>
        </section>

        <section class="card pad">
          <div :if={@c.status in ["running", "paused"]}>
            <header class="card-head flat">
              <div><h2>Pace</h2><p>Messages handed to the carrier each second, last minute</p></div>
              <strong class="big">{Enum.at(@pace, -2)}<small>/s</small></strong>
            </header>
            <svg class="spark" viewBox="0 0 300 48" preserveAspectRatio="none" role="img" aria-label="Messages sent each second over the last minute">
              <polyline points={"0,48 " <> spark(@pace) <> " 300,48"} class="spark-fill" />
              <polyline points={spark(@pace)} class="spark-line" />
            </svg>
            <form id="pace" phx-change="rate" class="rate">
              <label for="rate">Limit <strong>{@c.rate_per_second} a second</strong></label>
              <input id="rate" type="range" name="rate" min="1" max="100" value={@c.rate_per_second} phx-debounce="250" />
            </form>
          </div>
          <div :if={@ahead}>
            <header class="card-head flat"><div><h2>When it goes out</h2><p>{if @c.status == "scheduled", do: "It starts on its own", else: "Nothing is sent until you say so"}</p></div></header>
            <dl class="facts tall">
              <div><dt>Starts</dt><dd>{if @c.scheduled_at, do: at(@c.scheduled_at, @zone), else: "When you choose Send now"}</dd></div>
              <div><dt>Takes</dt><dd>{about(ceil(@ahead.forecast.people / @c.rate_per_second))} at {@c.rate_per_second} a second{if @c.ab_test, do: ", and #{wait(@c.ab_wait_minutes)} waiting for replies"}</dd></div>
              <div><dt>Sending hours</dt><dd>{if @c.quiet_hours, do: "#{@ahead.hours}, each person's own time. Others wait until their morning.", else: "Off: sends at any hour"}</dd></div>
            </dl>
          </div>
          <div :if={!@ahead and @c.status not in ["running", "paused"]}>
            <header class="card-head flat"><div><h2>Why messages failed</h2><p>As reported by the carrier</p></div></header>
            <ul class="reasons" :if={@reasons != []}>
              <li :for={{reason, n} <- @reasons}>
                <span>{reason}</span>
                <b>{num(n)}</b>
                <div class="reason-bar"><i style={"width:#{ratio(n, @s.failed)}%"}></i></div>
              </li>
            </ul>
            <p :if={@reasons == []} class="muted pad-top">{if @s.handed > 0, do: "No failures reported.", else: "Nothing has been sent yet."}</p>
          </div>
        </section>
      </div>

      <section class="card">
        <header class="card-head">
          <div><h2>Recipients</h2><p>Most recently updated first</p></div>
          <a :if={@s.total > 0} href={~p"/export/campaigns/#{@c.id}"} class="link" download><.icon name="download" />Download report</a>
        </header>
        <nav class="tabs inset" aria-label="Filter recipients">
          <button :for={{key, label} <- @filters ++ if(@s.cancelled > 0, do: [{"cancelled", "Cancelled"}], else: [])} type="button" phx-click="filter" phx-value-f={key} class={@filter == key && "on"} aria-pressed={to_string(@filter == key)}>{label}<b>{num(filter_count(@s, key))}</b></button>
        </nav>
        <table class="table" :if={@people != []}>
          <thead><tr><th>Contact</th><th>Status</th><th class="wide-col">Message</th><th>Updated</th></tr></thead>
          <tbody>
            <tr :for={m <- @people} id={"m-#{m.id}"}>
              <td><span class="strong">{contact_name(m.contact)}</span><small>{Volley.Phone.pretty(m.contact.phone)}</small></td>
              <td>
                <.pill status={m.status} />
                <.pill :if={m.replied_at} status="replied" label="Replied" />
                <b :if={m.variant} class={"vtag sm #{m.variant}"} title={"Variant #{String.upcase(m.variant)}#{if m.ab_sample, do: ", test group"}"}>{String.upcase(m.variant)}</b>
              </td>
              <td class="wide-col">
                <span :if={m.error && m.status in ["failed", "skipped", "queued"]} class={["reason", m.status]}>{m.error}{if m.status == "queued", do: " · trying again"}</span>
                <span :if={!(m.error && m.status in ["failed", "skipped", "queued"]) and held?(@c, m)} class="reason queued">Held until the test is decided</span>
                <span :if={!(m.error && m.status in ["failed", "skipped", "queued"]) and not held?(@c, m)} class="clip muted">{m.body}</span>
              </td>
              <td class="muted nowrap">{ago(m.updated_at)}</td>
            </tr>
          </tbody>
        </table>
        <div class="more" :if={length(@people) >= @limit}><button class="btn" phx-click="more">Show more</button></div>
        <.empty :if={@people == [] and @s.total == 0} icon="contacts" title="Not started" body="Recipients are listed here once the campaign starts sending." />
        <.empty :if={@people == [] and @s.total > 0} icon="search" title="Nobody here" body="No recipients are in this state." />
      </section>

      <.modal :if={@ask == "cancel"} id="ask" title="Cancel this campaign?" on_close={JS.push("dismiss")}>
        <p :if={@c.status == "scheduled"}>It will not start, and nobody on the list is texted. This cannot be undone, but a cancelled campaign can be duplicated.</p>
        <p :if={@c.status != "scheduled"}>{counted(@s.queued, "queued message", "queued messages")} will never be sent. The {num(@s.handed)} already sent cannot be recalled. This cannot be undone.</p>
        <:footer><button class="btn" phx-click="dismiss">Keep it</button><button class="btn danger solid" phx-click="cancel">Cancel campaign</button></:footer>
      </.modal>
      <.modal :if={@ask == "delete"} id="ask" title="Delete this campaign?" on_close={JS.push("dismiss")}>
        <p>The campaign and its delivery report are removed for good. Contacts, replies in the inbox and opt-outs are kept.</p>
        <:footer><button class="btn" phx-click="dismiss">Keep it</button><button class="btn danger solid" phx-click="delete">Delete</button></:footer>
      </.modal>
      <.modal :if={@ab && @ask in ["choose-a", "choose-b"]} id="ask" title={"Send variant #{String.upcase(String.last(@ask))} to everyone else?"} on_close={JS.push("dismiss")}>
        <div class="bubble in static">{Volley.Campaign.variant_body(@c, String.last(@ask))}</div>
        <p>{counted(@ab.held, "person is", "people are")} waiting for the result of the test. They will all get this variant, at the campaign's pace and inside their sending hours. This ends the test and cannot be undone.</p>
        <:footer><button class="btn" phx-click="dismiss">Not yet</button><button class="btn primary" phx-click="choose" phx-value-v={String.last(@ask)} phx-disable-with="Sending…">Send variant {String.upcase(String.last(@ask))}</button></:footer>
      </.modal>
      <.modal :if={@ask == "launch"} id="ask" title={if @c.ab_test, do: "Start this test now?", else: "Send this campaign now?"} on_close={JS.push("dismiss")}>
        <div :if={!@c.ab_test} class="bubble in static">{@c.body}</div>
        <div :if={@c.ab_test} class="ab-pair">
          <small class="bubble-cap"><b class="vtag sm">A</b>Variant A</small>
          <div class="bubble in static">{@c.body}</div>
          <small class="bubble-cap"><b class="vtag sm b">B</b>Variant B</small>
          <div class="bubble in static">{@c.body_b}</div>
          <p class="hint">Each goes to a random {div(@c.ab_sample_percent, 2)}{if rem(@c.ab_sample_percent, 2) == 1, do: ".5"}% of the list. After {wait(@c.ab_wait_minutes)} the one with more replies goes to everyone else.</p>
        </div>
        <p class="hint">{if Volley.Carrier.simulated?(@current_scope), do: "No carrier is connected, so this is a simulation: nobody receives a text.", else: "These are real text messages to real people. Once sent they cannot be recalled."}</p>
        <:footer><button class="btn" phx-click="dismiss">Not yet</button><button class="btn primary" phx-click="launch" phx-disable-with="Starting…">Send now</button></:footer>
      </.modal>
    </Layouts.app>
    """
  end
end
