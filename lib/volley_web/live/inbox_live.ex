defmodule VolleyWeb.InboxLive do
  use VolleyWeb, :live_view
  alias Volley.{Messaging, Audience, Segments}

  @page 40

  def mount(_params, _session, socket) do
    if connected?(socket), do: Volley.Events.subscribe(socket.assigns.current_scope, ~w(inbox audience))
    {:ok, assign(socket, page_title: "Inbox", only_unread: false, q: "", limit: @page, draft: "", drafts: %{}, reload_pending: false, send_error: nil, ask: false)}
  end

  def handle_params(params, _uri, socket) do
    contact = with id when is_binary(id) <- params["id"], {n, ""} <- Integer.parse(id), do: Audience.get_contact(socket.assigns.current_scope, n), else: (_ -> nil)
    if contact, do: Messaging.mark_read(socket.assigns.current_scope, contact.id)
    # What was typed to someone is still there after a look at another conversation.
    {:noreply, socket |> assign(contact: contact, draft: (contact && socket.assigns.drafts[contact.id]) || "", send_error: nil, ask: false) |> load()}
  end

  def handle_info(:reload, socket) do
    if socket.assigns.contact, do: Messaging.mark_read(socket.assigns.current_scope, socket.assigns.contact.id)
    {:noreply, socket |> assign(reload_pending: false) |> load()}
  end

  def handle_info(_, socket), do: {:noreply, VolleyWeb.Nav.soon(socket, 250)}

  def handle_event("toggle-unread", _, socket), do: {:noreply, socket |> assign(only_unread: not socket.assigns.only_unread, limit: @page) |> load()}
  def handle_event("search", %{"q" => q}, socket), do: {:noreply, socket |> assign(q: q, limit: @page) |> load()}
  def handle_event("more", _, socket), do: {:noreply, socket |> assign(limit: socket.assigns.limit + @page) |> load()}
  def handle_event("ask-opt-out", _, socket), do: {:noreply, assign(socket, ask: true)}
  def handle_event("dismiss", _, socket), do: {:noreply, assign(socket, ask: false)}

  # Someone who asks in words no keyword covers ("take my number out of your system").
  def handle_event("opt-out", _, socket) do
    Audience.opt_out(socket.assigns.contact, "manual")
    {:noreply, socket |> keep_draft("") |> assign(ask: false) |> put_flash(:info, "Marked as opted out. They will not be texted again.") |> load()}
  end

  def handle_event("draft", %{"body" => body}, socket), do: {:noreply, socket |> keep_draft(body) |> assign(send_error: nil)}

  def handle_event("send", %{"body" => body}, socket) do
    case Messaging.send_reply(socket.assigns.contact, body) do
      {:ok, _} -> {:noreply, socket |> keep_draft("") |> assign(send_error: nil) |> push_event("clear-reply", %{}) |> load()}
      {:error, why} -> {:noreply, assign(socket, send_error: why)}
    end
  end

  defp keep_draft(%{assigns: %{contact: nil}} = socket, _), do: socket

  defp keep_draft(%{assigns: %{contact: c, drafts: drafts}} = socket, body) do
    assign(socket, draft: body, drafts: if(String.trim(body) == "", do: Map.delete(drafts, c.id), else: Map.put(drafts, c.id, body)))
  end

  defp load(socket) do
    contact = socket.assigns.contact && Audience.get_contact(socket.assigns.current_scope, socket.assigns.contact.id)
    a = socket.assigns
    # One more than is shown, to know whether there are more.
    found = Messaging.conversations(a.current_scope, %{unread: a.only_unread, q: a.q, limit: a.limit + 1})
    assign(socket, contact: contact, conversations: Enum.take(found, a.limit), more?: length(found) > a.limit, thread: if(contact, do: Messaging.thread(a.current_scope, contact.id), else: []))
  end

  defp tick("delivered"), do: "Delivered"
  defp tick("sent"), do: "Sent"
  defp tick("sending"), do: "Sending…"
  defp tick("failed"), do: "Not delivered"
  defp tick("queued"), do: "Carrier busy, trying again"
  defp tick(other), do: VolleyWeb.Format.status_label(other)

  def render(assigns) do
    count = Segments.count(assigns.draft)
    days = Enum.chunk_by(assigns.thread, &(&1.inserted_at |> VolleyWeb.Format.local(assigns.zone) |> DateTime.to_date()))
    assigns = assign(assigns, count: count, days: days)

    ~H"""
    <Layouts.app flash={@flash} active={:inbox} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <div class={["inbox", @contact && "has-thread"]}>
        <aside class="inbox-list">
          <header>
            <h1>Inbox</h1>
            <button type="button" class={["chip", @only_unread && "on"]} phx-click="toggle-unread" aria-pressed={to_string(@only_unread)}>Unread{if @unread > 0, do: " · #{@unread}"}</button>
          </header>
          <form id="inbox-search" phx-change="search" phx-submit="search" class="search">
            <.icon name="search" />
            <input type="search" name="q" value={@q} placeholder="Search people and messages" phx-debounce="200" aria-label="Search conversations" />
          </form>
          <ul class="convo-list" :if={@conversations != []}>
            <li :for={c <- @conversations} class={@contact && @contact.id == c.contact.id && "on"}>
              <.link patch={~p"/inbox/#{c.contact.id}"} aria-current={@contact && @contact.id == c.contact.id && "true"}>
                <span class="avatar">{initials(c.contact)}</span>
                <span class="convo-text">
                  <strong>{contact_name(c.contact)}<i :if={c.contact.unread > 0} class="unread-dot"><span class="sr">unread</span></i></strong>
                  <small :if={@drafts[c.contact.id] && !(@contact && @contact.id == c.contact.id)}><b class="draft-mark">Draft:</b> {@drafts[c.contact.id]}</small>
                  <small :if={!(@drafts[c.contact.id] && !(@contact && @contact.id == c.contact.id))}>{if c.last_direction == "outbound", do: "You: "}{c.last}</small>
                </span>
                <time>{ago(c.contact.last_inbound_at)}</time>
              </.link>
            </li>
            <li :if={@more?} class="convo-more"><button type="button" class="btn" phx-click="more">Show older conversations</button></li>
          </ul>
          <.empty :if={@conversations == [] and @q != ""} icon="search" title="Nothing found" body={"No #{if @only_unread, do: "unread "}conversation mentions “#{@q}”."} />
          <.empty :if={@conversations == [] and @q == ""} icon="inbox" title={if @only_unread, do: "Nothing unread", else: "No conversations yet"} body={if @only_unread, do: "You have read every reply.", else: "Replies to your campaigns arrive here, and you can answer them one to one."} />
        </aside>

        <section class="thread" :if={@contact}>
          <header>
            <.link patch={~p"/inbox"} class="icon-btn back-btn" aria-label="Back to conversations"><.icon name="back" /></.link>
            <span class="avatar lg">{initials(@contact)}</span>
            <div>
              <h2>{contact_name(@contact)}</h2>
              <p>{Volley.Phone.pretty(@contact.phone)}{if @contact.company, do: " · #{@contact.company}"}</p>
            </div>
            <.pill status={@contact.status} />
            <button :if={@contact.status == "subscribed"} type="button" class="btn small" phx-click="ask-opt-out"><.icon name="ban" />Opt out</button>
          </header>
          <div class="thread-body" id="thread-body" phx-hook="Bottom" data-count={length(@thread)} role="log" aria-label={"Messages with #{contact_name(@contact)}"} tabindex="0">
            <div :for={day <- @days}>
              <div class="day"><span>{day(hd(day).inserted_at, @zone)}</span></div>
              <div :for={m <- day} id={"t-#{m.id}"} class={["msg", m.direction]}>
                <div :if={m.kind == "campaign"} class="from-campaign"><.icon name="campaigns" />{(m.campaign && m.campaign.name) || "Campaign"}</div>
                <div :if={m.kind == "auto"} class="from-campaign"><.icon name="bolt" />Automatic reply</div>
                <span class="sr">{if m.direction == "inbound", do: contact_name(@contact), else: "You"}:</span>
                <div class={["bubble", if(m.direction == "inbound", do: "in", else: "out"), m.status == "failed" && "failed"]}>{m.body}</div>
                <small>
                  {clock(m.inserted_at, @zone)}<span :if={m.direction == "outbound"}> · {tick(m.status)}</span>
                  <span :if={m.status == "failed" and m.error} class="err"> · {m.error}</span>
                </small>
              </div>
            </div>
          </div>
          <div :if={@contact.status == "opted_out"} class="thread-blocked">
            <.icon name="ban" />
            <span><strong>{contact_name(@contact)} has opted out.</strong> Nothing can be sent to this number unless they text START.</span>
          </div>
          <form :if={@contact.status != "opted_out"} id="reply" class="reply" phx-change="draft" phx-submit="send">
            <textarea id="reply-box" name="body" rows="2" placeholder={"Reply to #{@contact.first_name || "this person"}…"} phx-hook="Reply" phx-debounce="100" maxlength="1500" aria-label={"Reply to #{contact_name(@contact)}"} aria-describedby="reply-note">{@draft}</textarea>
            <div class="reply-foot">
              <span id="reply-note" class={["muted", @send_error && "err"]} role={@send_error && "alert"}>{@send_error || if(@count.units == 0, do: "Enter to send, Shift+Enter for a new line", else: "#{@count.units} characters · #{@count.segments} #{if @count.segments == 1, do: "part", else: "parts"}#{if @count.encoding == :ucs2, do: " · Unicode"}")}</span>
              <button type="submit" class="btn primary" disabled={String.trim(@draft) == ""}>Send<.icon name="arrow" /></button>
            </div>
          </form>
        </section>

        <section class="thread none" :if={!@contact}>
          <.empty icon="reply" title="Choose a conversation" body="Pick someone on the left to read what they wrote and answer them." />
        </section>
      </div>
      <.modal :if={@ask and @contact} id="ask" title={"Opt out #{contact_name(@contact)}?"} on_close={JS.push("dismiss")}>
        <p>Do this when they ask to be left alone in their own words. No campaign will text them again, and nobody can reply to them from here. Only they can undo it, by texting START.</p>
        <:footer><button class="btn" phx-click="dismiss">Not now</button><button class="btn danger solid" phx-click="opt-out">Opt them out</button></:footer>
      </.modal>
    </Layouts.app>
    """
  end
end
