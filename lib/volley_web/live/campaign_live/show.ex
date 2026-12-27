defmodule VolleyWeb.CampaignLive.Show do
  use VolleyWeb, :live_view
  alias Volley.Campaigns

  @filters [{"all", "Everyone"}, {"delivered", "Delivered"}, {"sent", "Awaiting receipt"}, {"queued", "Queued"}, {"replied", "Replied"}, {"failed", "Failed"}, {"skipped", "Skipped"}]

  def mount(%{"id" => id}, _session, socket) do
    case Integer.parse(id) do
      {id, ""} ->
        case Campaigns.get(id) do
          nil -> {:ok, socket |> put_flash(:error, "That campaign no longer exists.") |> push_navigate(to: ~p"/campaigns")}
          campaign ->
            if connected?(socket) do
              Phoenix.PubSub.subscribe(Volley.PubSub, "campaigns")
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
    {:noreply, if(socket.assigns.c && socket.assigns.c.status == "running", do: assign(socket, pace: Campaigns.throughput(socket.assigns.id), waiting: Campaigns.waiting(socket.assigns.id)), else: socket)}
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

  def handle_event(action, _, socket) when action in ~w(pause resume cancel launch delete) do
    c = Campaigns.get(socket.assigns.id)

    result =
      case action do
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
    id = socket.assigns.id

    case Campaigns.get(id) do
      nil ->
        assign(socket, c: nil)

      c ->
        assign(socket,
          c: c,
          s: Campaigns.stats(id),
          reasons: Campaigns.failure_reasons(id),
          waiting: Campaigns.waiting(id),
          pace: Campaigns.throughput(id),
          people: Campaigns.recipients(id, %{status: socket.assigns.filter, limit: socket.assigns.limit})
        )
    end
  end

  defp spark(values) do
    top = max(Enum.max(values), 1)
    n = length(values)
    values |> Enum.with_index() |> Enum.map_join(" ", fn {v, i} -> "#{Float.round(i * 300 / (n - 1), 1)},#{Float.round(46 - v * 42 / top, 1)}" end)
  end

  defp filter_count(s, "all"), do: s.total
  defp filter_count(s, "queued"), do: s.queued + s.sending
  defp filter_count(s, "skipped"), do: s.skipped
  defp filter_count(s, key), do: Map.get(s, String.to_existing_atom(key), 0)

  def render(%{c: nil} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace}>
      <.empty icon="campaigns" title="This campaign was deleted" body="It no longer exists."><.link navigate={~p"/campaigns"} class="btn">Back to campaigns</.link></.empty>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace}>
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
          <button :if={@c.status in ["draft", "scheduled"]} class="btn primary" phx-click="ask" phx-value-what="launch"><.icon name="campaigns" />Send now</button>
          <button :if={@c.status in ["running", "paused", "scheduled"]} class="btn danger" phx-click="ask" phx-value-what="cancel">Cancel campaign</button>
          <button :if={@c.status in ["draft", "completed", "cancelled"]} class="btn" phx-click="ask" phx-value-what="delete"><.icon name="trash" />Delete</button>
        </div>
      </header>

      <div :if={@c.status == "running" and elem(@waiting, 0) > 0} class="banner wait">
        <.icon name="clock" />
        <span><strong>{num(elem(@waiting, 0))} {if elem(@waiting, 0) == 1, do: "person is", else: "people are"} outside their sending hours.</strong> Their messages wait until morning where they are; the first window opens {at(elem(@waiting, 1), @zone)}.</span>
      </div>
      <div :if={@c.status == "paused"} class="banner wait"><.icon name="pause" /><span><strong>Paused.</strong> {counted(@s.queued, "message is", "messages are")} waiting. Nothing more is sent until you resume.</span></div>

      <section class="funnel">
        <div class="stage">
          <span>Audience</span><strong>{num(@s.total)}</strong>
          <small>{if @s.skipped > 0, do: "#{num(@s.skipped)} skipped", else: "everyone on the list"}</small>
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

      <div class="grid-2 even">
        <section class="card pad">
          <header class="card-head flat"><div><h2>Message</h2><p>{@s.segments |> num()} parts sent · {money(@s.cost_micros)}</p></div></header>
          <div class="bubble in static">{@c.body}</div>
          <dl class="facts">
            <div><dt>Pace</dt><dd>{@c.rate_per_second} a second</dd></div>
            <div><dt>Sending hours</dt><dd>{if @c.quiet_hours, do: "Respected", else: "Off"}</dd></div>
            <div><dt>Carrier</dt><dd>{Volley.Carrier.label()}</dd></div>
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
            <form id="rate" phx-change="rate" class="rate">
              <label for="rate">Limit <strong>{@c.rate_per_second} a second</strong></label>
              <input id="rate" type="range" name="rate" min="1" max="100" value={@c.rate_per_second} phx-debounce="250" />
            </form>
          </div>
          <div :if={@c.status not in ["running", "paused"]}>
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
        </header>
        <nav class="tabs inset" aria-label="Filter recipients">
          <button :for={{key, label} <- @filters} type="button" phx-click="filter" phx-value-f={key} class={@filter == key && "on"} aria-pressed={to_string(@filter == key)}>{label}<b>{num(filter_count(@s, key))}</b></button>
        </nav>
        <table class="table" :if={@people != []}>
          <thead><tr><th>Contact</th><th>Status</th><th class="wide-col">Message</th><th>Updated</th></tr></thead>
          <tbody>
            <tr :for={m <- @people} id={"m-#{m.id}"}>
              <td><span class="strong">{contact_name(m.contact)}</span><small>{Volley.Phone.pretty(m.contact.phone)}</small></td>
              <td>
                <.pill status={m.status} />
                <.pill :if={m.replied_at} status="replied" label="Replied" />
              </td>
              <td class="wide-col">
                <span :if={m.error && m.status in ["failed", "skipped", "queued"]} class={["reason", m.status]}>{m.error}{if m.status == "queued", do: " · trying again"}</span>
                <span :if={!(m.error && m.status in ["failed", "skipped", "queued"])} class="clip muted">{m.body}</span>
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
        <p>{counted(@s.queued, "queued message", "queued messages")} will never be sent. The {num(@s.handed)} already sent cannot be recalled. This cannot be undone.</p>
        <:footer><button class="btn" phx-click="dismiss">Keep it</button><button class="btn danger solid" phx-click="cancel">Cancel campaign</button></:footer>
      </.modal>
      <.modal :if={@ask == "delete"} id="ask" title="Delete this campaign?" on_close={JS.push("dismiss")}>
        <p>The campaign and its delivery report are removed for good. Contacts, replies in the inbox and opt-outs are kept.</p>
        <:footer><button class="btn" phx-click="dismiss">Keep it</button><button class="btn danger solid" phx-click="delete">Delete</button></:footer>
      </.modal>
      <.modal :if={@ask == "launch"} id="ask" title="Send this campaign now?" on_close={JS.push("dismiss")}>
        <div class="bubble in static">{@c.body}</div>
        <p class="hint">{if Volley.Carrier.simulated?(), do: "No carrier is connected, so this is a simulation: nobody receives a text.", else: "These are real text messages to real people. Once sent they cannot be recalled."}</p>
        <:footer><button class="btn" phx-click="dismiss">Not yet</button><button class="btn primary" phx-click="launch" phx-disable-with="Starting…">Send now</button></:footer>
      </.modal>
    </Layouts.app>
    """
  end
end
