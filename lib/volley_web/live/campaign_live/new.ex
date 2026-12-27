defmodule VolleyWeb.CampaignLive.New do
  use VolleyWeb, :live_view
  alias Volley.{Campaigns, Audience, Settings, Segments, Template, QuietHours}

  @stop_line " Reply STOP to opt out."

  def mount(params, _session, socket) do
    lists = Audience.lists()
    settings = Settings.all()
    list_id = with id when is_binary(id) <- params["list"], true <- Enum.any?(lists, &(to_string(&1.id) == id)), do: id, else: (_ -> "")

    f = %{"name" => "", "list_id" => list_id, "body" => "", "when" => "now", "at" => default_at(settings["default_timezone"]), "rate_per_second" => "10", "quiet_hours" => "true"}

    {:ok,
     socket
     |> assign(page_title: "New campaign", lists: lists, settings: settings, f: f, errors: %{}, confirm: false, tried: false)
     |> estimate()}
  end

  defp default_at(zone) do
    DateTime.utc_now() |> VolleyWeb.Format.local(zone) |> DateTime.add(1, :day) |> Map.merge(%{hour: 10, minute: 0, second: 0}) |> Calendar.strftime("%Y-%m-%dT%H:%M")
  end

  def handle_event("change", %{"c" => params}, socket) do
    f = Map.merge(socket.assigns.f, params) |> Map.put("quiet_hours", Map.get(params, "quiet_hours", "false"))
    socket = socket |> assign(f: f) |> estimate()
    {:noreply, if(socket.assigns.tried, do: assign(socket, errors: errors(f, socket)), else: socket)}
  end

  def handle_event("simplify", _, socket), do: {:noreply, put_body(socket, Segments.simplify(socket.assigns.f["body"]))}

  def handle_event("add-stop", _, socket), do: {:noreply, put_body(socket, String.trim_trailing(socket.assigns.f["body"]) <> @stop_line)}

  def handle_event("save", %{"go" => go}, socket) do
    errs = errors(socket.assigns.f, socket)

    cond do
      errs != %{} -> {:noreply, assign(socket, errors: errs, tried: true)}
      go == "draft" -> create(socket, :draft)
      true -> {:noreply, assign(socket, confirm: true, errors: %{})}
    end
  end

  def handle_event("cancel-confirm", _, socket), do: {:noreply, assign(socket, confirm: false)}
  def handle_event("confirm", _, socket), do: create(socket, if(socket.assigns.f["when"] == "later", do: :schedule, else: :launch))

  defp put_body(socket, body), do: socket |> assign(f: Map.put(socket.assigns.f, "body", body)) |> estimate() |> push_event("set-body", %{body: body})

  defp attrs(f, socket, mode) do
    base = %{name: f["name"], body: f["body"], list_id: f["list_id"], rate_per_second: f["rate_per_second"], quiet_hours: f["quiet_hours"] == "true"}
    if mode == :schedule, do: Map.put(base, :scheduled_at, parse_at(f["at"], socket.assigns.settings["default_timezone"])), else: base
  end

  defp parse_at(text, zone) do
    with {:ok, naive} <- NaiveDateTime.from_iso8601(text <> ":00"),
         {:ok, local} <- first_instant(naive, zone),
         {:ok, utc} <- DateTime.shift_zone(local, "Etc/UTC", Tz.TimeZoneDatabase) do
      DateTime.truncate(utc, :second)
    else
      _ -> nil
    end
  end

  defp first_instant(naive, zone) do
    case DateTime.from_naive(naive, zone, Tz.TimeZoneDatabase) do
      {:ok, dt} -> {:ok, dt}
      {:ambiguous, dt, _} -> {:ok, dt}
      {:gap, _, dt} -> {:ok, dt}
      other -> other
    end
  end

  defp errors(f, socket) do
    mode = if f["when"] == "later", do: :schedule, else: :launch
    cs = Campaigns.change(%Volley.Campaign{}, attrs(f, socket, mode))
    errs = Ecto.Changeset.traverse_errors(cs, fn {msg, _} -> msg end) |> Map.new(fn {k, [m | _]} -> {to_string(k), m} end)

    errs =
      if mode == :schedule do
        case parse_at(f["at"], socket.assigns.settings["default_timezone"]) do
          nil -> Map.put(errs, "at", "Choose a date and time.")
          at -> if DateTime.compare(at, DateTime.utc_now()) == :gt, do: errs, else: Map.put(errs, "at", "That time has already passed.")
        end
      else
        errs
      end

    if not Map.has_key?(errs, "list_id") and socket.assigns.est.counts.subscribed == 0, do: Map.put(errs, "list_id", "Nobody on this list can be texted."), else: errs
  end

  defp create(socket, mode) do
    f = socket.assigns.f

    case Campaigns.create(attrs(f, socket, mode)) do
      {:ok, campaign} when mode == :launch ->
        case Campaigns.launch(campaign) do
          {:ok, c} -> {:noreply, socket |> put_flash(:info, "Sending has started.") |> push_navigate(to: ~p"/campaigns/#{c.id}")}
          {:error, why} -> {:noreply, socket |> assign(confirm: false) |> put_flash(:error, why)}
        end

      {:ok, campaign} ->
        note = if mode == :schedule, do: "Scheduled. It will start on its own.", else: "Saved as a draft."
        {:noreply, socket |> put_flash(:info, note) |> push_navigate(to: ~p"/campaigns/#{campaign.id}")}

      {:error, cs} ->
        errs = Ecto.Changeset.traverse_errors(cs, fn {msg, _} -> msg end) |> Map.new(fn {k, [m | _]} -> {to_string(k), m} end)
        {:noreply, assign(socket, errors: errs, confirm: false, tried: true)}
    end
  end

  defp estimate(socket) do
    f = socket.assigns.f
    list_id = case Integer.parse(f["list_id"] || "") do {id, ""} -> id; _ -> nil end
    est = Campaigns.estimate(f["body"], list_id, socket.assigns.settings)
    raw = Segments.count(f["body"])
    rate = case Integer.parse(f["rate_per_second"] || "") do {r, ""} when r in 1..100 -> r; _ -> 10 end

    notes =
      [
        raw.encoding == :ucs2 && {:warn, "encoding", "#{Enum.map_join(Enum.take(raw.offenders, 4), " ", &"“#{&1}”")} #{if length(raw.offenders) == 1, do: "is", else: "are"} outside the standard text alphabet, so each part holds 70 characters instead of 160.", if(Segments.simplify(f["body"]) != f["body"], do: {"simplify", "Use plain characters"})},
        String.trim(f["body"]) != "" and not (f["body"] =~ ~r/\bstop\b/i) && {:info, "stop", "Marketing texts should tell people how to opt out.", {"add-stop", "Add “Reply STOP to opt out.”"}},
        (bare = Template.fields_without_fallback(f["body"])) != [] && {:info, "fallback", "#{Enum.map_join(bare, ", ", &"{{#{&1}}}")} #{if length(bare) == 1, do: "has", else: "have"} no fallback. For a contact missing it, write {{first_name|there}} to say “there” instead of leaving a gap.", nil},
        (unknown = Template.fields(f["body"]) -- Template.known_fields()) != [] && {:warn, "unknown", "#{Enum.map_join(unknown, ", ", &"{{#{&1}}}")} #{if length(unknown) == 1, do: "is not a field your contacts have, so it", else: "are not fields your contacts have, so they"} will be blank.", nil}
      ]
      |> Enum.filter(& &1)

    assign(socket, est: est, notes: notes, rate: rate, duration: if(est.counts.subscribed > 0, do: ceil(est.counts.subscribed / rate), else: 0))
  end

  defp took(s) when s < 60, do: "about #{counted(max(s, 1), "second", "seconds")}"
  defp took(s) when s < 3600, do: "about #{counted(ceil(s / 60), "minute", "minutes")}"
  defp took(s), do: "about #{Float.round(s / 3600, 1)} hours"

  def render(assigns) do
    {qs, qe} = Settings.quiet_window(assigns.settings)
    assigns = assign(assigns, qs: QuietHours.format_minutes(qs), qe: QuietHours.format_minutes(qe), fields: Template.known_fields() -- ["phone", "email"])

    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace}>
      <header class="page-head">
        <div>
          <.link navigate={~p"/campaigns"} class="crumb"><.icon name="back" />Campaigns</.link>
          <h1>New campaign</h1>
        </div>
      </header>

      <form id="composer" phx-change="change" phx-submit="save" class="composer" autocomplete="off">
        <div class="composer-main">
          <section class="card pad">
            <h2 class="step"><b>1</b>Who is it for?</h2>
            <div class="field-row">
              <label class="field">
                <span>Campaign name</span>
                <input type="text" name="c[name]" value={@f["name"]} placeholder="Spring sale announcement" maxlength="120" phx-debounce="300" class={@errors["name"] && "bad"} />
                <em :if={@errors["name"]}>A name {@errors["name"]}.</em>
              </label>
              <label class="field">
                <span>Send to</span>
                <select name="c[list_id]" class={@errors["list_id"] && "bad"}>
                  <option value="">Choose a list…</option>
                  <option :for={l <- @lists} value={l.id} selected={to_string(l.id) == @f["list_id"]}>{l.name} ({num(l.subscribed)})</option>
                </select>
                <em :if={@errors["list_id"]}>{if @errors["list_id"] =~ "Nobody", do: @errors["list_id"], else: "Choose a list to send to."}</em>
              </label>
            </div>
            <p :if={@lists == []} class="hint">You have no lists yet. <.link navigate={~p"/contacts"} class="link">Import contacts</.link> first.</p>
            <p :if={@est.counts.total > 0} class="audience">
              <strong>{num(@est.counts.subscribed)}</strong> {if @est.counts.subscribed == 1, do: "person", else: "people"} will get this.
              <span :if={@est.counts.opted_out > 0}>{num(@est.counts.opted_out)} on the list opted out and will be skipped.</span>
            </p>
          </section>

          <section class="card pad">
            <h2 class="step"><b>2</b>What does it say?</h2>
            <label class="field">
              <span>Message</span>
              <textarea id="body" name="c[body]" rows="5" placeholder="Hi {{first_name|there}}, …" phx-debounce="150" phx-hook="Body" class={@errors["body"] && "bad"}>{@f["body"]}</textarea>
              <em :if={@errors["body"]}>The message {@errors["body"]}.</em>
            </label>
            <div class="chips">
              <span>Insert</span>
              <button :for={f <- @fields} type="button" class="chip" data-insert={"{{#{f}#{if f == "first_name", do: "|there"}}}"}>{String.replace(f, "_", " ")}</button>
            </div>
            <div class="meter">
              <div><strong>{@est.count.units}</strong><span>characters</span></div>
              <div><strong>{@est.count.segments}</strong><span>{if @est.count.segments == 1, do: "part", else: "parts"} per person</span></div>
              <div><strong>{if @est.count.encoding == :gsm7, do: "Standard", else: "Unicode"}</strong><span>{@est.count.per_segment} characters a part</span></div>
              <div><strong>{@est.count.remaining}</strong><span>left in this part</span></div>
            </div>
            <ul class="notes" :if={@notes != []}>
              <li :for={{kind, key, text, action} <- @notes} class={kind} id={"note-#{key}"}>
                <.icon name={if kind == :warn, do: "alert", else: "shield"} />
                <span>{text}</span>
                <button :if={action} type="button" class="btn small" phx-click={elem(action, 0)}>{elem(action, 1)}</button>
              </li>
            </ul>
          </section>

          <section class="card pad">
            <h2 class="step"><b>3</b>When and how fast?</h2>
            <div class="seg" role="radiogroup" aria-label="When to send">
              <label class={@f["when"] == "now" && "on"}><input type="radio" name="c[when]" value="now" checked={@f["when"] == "now"} />Send now</label>
              <label class={@f["when"] == "later" && "on"}><input type="radio" name="c[when]" value="later" checked={@f["when"] == "later"} />Schedule</label>
            </div>
            <label :if={@f["when"] == "later"} class="field narrow">
              <span>Start at ({@settings["default_timezone"]})</span>
              <input type="datetime-local" name="c[at]" value={@f["at"]} class={@errors["at"] && "bad"} />
              <em :if={@errors["at"]}>{@errors["at"]}</em>
            </label>
            <div class="field-row">
              <label class="field">
                <span>Pace: {@rate} a second</span>
                <input type="range" name="c[rate_per_second]" min="1" max="100" value={@rate} />
                <small :if={@duration > 0}>Sending to everyone takes {took(@duration)}.</small>
                <small :if={@duration == 0}>Carriers limit how fast a number may send. Stay under your number's limit.</small>
              </label>
              <label class="check">
                <input type="checkbox" name="c[quiet_hours]" value="true" checked={@f["quiet_hours"] == "true"} />
                <span>
                  <strong>Respect sending hours</strong>
                  <small>Only text each person between {@qs} and {@qe} in their own time zone. Others wait until their morning.</small>
                </span>
              </label>
            </div>
          </section>

          <div class="composer-actions">
            <button type="submit" name="go" value="draft" class="btn">Save as draft</button>
            <button type="submit" name="go" value="send" class="btn primary">{if @f["when"] == "later", do: "Review and schedule", else: "Review and send"}<.icon name="arrow" /></button>
          </div>
        </div>

        <aside class="composer-side">
          <div class="phone" aria-label="Preview of the message">
            <div class="phone-top"><span>{if @settings["sender_name"] != "", do: @settings["sender_name"], else: "Your number"}</span><small>Text message</small></div>
            <div class="phone-body">
              <div :if={@est.preview != ""} class="bubble in">{@est.preview}</div>
              <div :if={@est.preview == ""} class="bubble in ghost">Your message appears here as you write it.</div>
            </div>
          </div>
          <p class="preview-as">{if @est.sample, do: "Shown as #{contact_name(@est.sample)} will see it", else: "Shown with sample details"}</p>
          <dl class="cost">
            <div><dt>Recipients</dt><dd>{num(@est.counts.subscribed)}</dd></div>
            <div><dt>Parts each</dt><dd>{@est.count.segments}</dd></div>
            <div><dt>Price a part</dt><dd>{money(@est.price_micros)}</dd></div>
            <div class="total"><dt>Estimated cost</dt><dd>{money(@est.cost_micros)}</dd></div>
          </dl>
        </aside>
      </form>

      <.modal :if={@confirm} id="confirm" title={if @f["when"] == "later", do: "Schedule this campaign?", else: "Send this campaign now?"} on_close={JS.push("cancel-confirm")}>
        <div class="bubble in static">{@est.preview}</div>
        <dl class="cost">
          <div><dt>To</dt><dd>{counted(@est.counts.subscribed, "person", "people")} on {Enum.find_value(@lists, &(to_string(&1.id) == @f["list_id"] && &1.name))}</dd></div>
          <div><dt>Pace</dt><dd>{@rate} a second, {took(@duration)}</dd></div>
          <div><dt>Sending hours</dt><dd>{if @f["quiet_hours"] == "true", do: "#{@qs} to #{@qe}, recipient's time", else: "Off: sends at any hour"}</dd></div>
          <div class="total"><dt>Estimated cost</dt><dd>{money(@est.cost_micros)}</dd></div>
        </dl>
        <p :if={Volley.Carrier.simulated?()} class="hint">No carrier is connected, so this is a simulation: nobody receives a text and nothing is charged.</p>
        <p :if={not Volley.Carrier.simulated?()} class="hint strong">These are real text messages to real people. Once sent they cannot be recalled.</p>
        <:footer>
          <button type="button" class="btn" phx-click="cancel-confirm">Keep editing</button>
          <button type="button" class="btn primary" phx-click="confirm" phx-disable-with="Starting…">{if @f["when"] == "later", do: "Schedule", else: "Send to #{counted(@est.counts.subscribed, "person", "people")}"}</button>
        </:footer>
      </.modal>
    </Layouts.app>
    """
  end
end
