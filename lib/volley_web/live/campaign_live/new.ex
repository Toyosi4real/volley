defmodule VolleyWeb.CampaignLive.New do
  use VolleyWeb, :live_view
  alias Volley.{Campaigns, Audience, Settings, Segments, Template, QuietHours, ABTest}

  @stop_line " Reply STOP to opt out."
  @waits [{"15", "15 minutes"}, {"30", "30 minutes"}, {"60", "1 hour"}, {"120", "2 hours"}, {"240", "4 hours"}, {"720", "12 hours"}, {"1440", "1 day"}]

  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope
    lists = Audience.lists(scope)
    settings = Settings.all(scope)
    list_id = with id when is_binary(id) <- params["list"], true <- Enum.any?(lists, &(to_string(&1.id) == id)), do: id, else: (_ -> "")

    # `/campaigns/12/edit` changes a campaign; `/campaigns/new?from=12` starts a new one from its words.
    source = with id when is_binary(id) <- params["id"] || params["from"], {n, ""} <- Integer.parse(id), do: Campaigns.get(scope, n), else: (_ -> nil)
    editing = if params["id"], do: source

    f = %{"name" => "", "list_id" => list_id, "body" => "", "when" => "now", "at" => default_at(settings["default_timezone"]), "rate_per_second" => "10", "quiet_hours" => "true", "ab" => "false", "body_b" => "", "ab_sample_percent" => "20", "ab_wait_minutes" => "60", "ab_fallback" => "a"}

    f = if source, do: Map.merge(f, from_campaign(source, editing, lists, settings["default_timezone"])), else: f

    cond do
      params["id"] && source == nil ->
        {:ok, socket |> put_flash(:error, "That campaign no longer exists.") |> push_navigate(to: ~p"/campaigns")}

      editing && editing.status not in ["draft", "scheduled"] ->
        {:ok, socket |> put_flash(:error, "This campaign has already started, so it cannot be changed. You can duplicate it.") |> push_navigate(to: ~p"/campaigns/#{editing.id}")}

      true ->
        {:ok,
         socket
         |> assign(page_title: if(editing, do: "Edit #{editing.name}", else: "New campaign"), editing: editing, lists: lists, settings: settings, f: f, errors: %{}, confirm: false, tried: false, forecast: nil)
         |> estimate()}
    end
  end

  # The composer filled in from a campaign. A copy is named as one, and is never scheduled by itself.
  defp from_campaign(c, editing, lists, zone) do
    f = %{
      "name" => if(editing, do: c.name, else: String.slice(c.name, 0, 113) <> " (copy)"),
      "list_id" => if(Enum.any?(lists, &(&1.id == c.list_id)), do: to_string(c.list_id), else: ""),
      "body" => c.body,
      "rate_per_second" => to_string(c.rate_per_second),
      "quiet_hours" => to_string(c.quiet_hours),
      "ab" => to_string(c.ab_test),
      "body_b" => c.body_b || "",
      "ab_sample_percent" => to_string(c.ab_sample_percent),
      "ab_wait_minutes" => to_string(c.ab_wait_minutes),
      "ab_fallback" => c.ab_fallback
    }

    if editing && c.scheduled_at,
      do: Map.merge(f, %{"when" => "later", "at" => c.scheduled_at |> VolleyWeb.Format.local(zone) |> Calendar.strftime("%Y-%m-%dT%H:%M")}),
      else: f
  end

  defp default_at(zone) do
    DateTime.utc_now() |> VolleyWeb.Format.local(zone) |> DateTime.add(1, :day) |> Map.merge(%{hour: 10, minute: 0, second: 0}) |> Calendar.strftime("%Y-%m-%dT%H:%M")
  end

  def handle_event("change", %{"c" => params}, socket) do
    f = Map.merge(socket.assigns.f, params) |> Map.put("quiet_hours", Map.get(params, "quiet_hours", "false")) |> Map.put("ab", Map.get(params, "ab", "false"))
    socket = socket |> assign(f: f) |> estimate()
    {:noreply, if(socket.assigns.tried, do: assign(socket, errors: errors(f, socket)), else: socket)}
  end

  def handle_event("simplify", params, socket), do: {:noreply, put_body(socket, which(params), Segments.simplify(socket.assigns.f[which(params)]))}

  def handle_event("add-stop", params, socket), do: {:noreply, put_body(socket, which(params), String.trim_trailing(socket.assigns.f[which(params)]) <> @stop_line)}

  def handle_event("save", %{"go" => go}, socket) do
    errs = errors(socket.assigns.f, socket)

    cond do
      errs != %{} -> {:noreply, assign(socket, errors: errs, tried: true)}
      go == "draft" -> create(socket, :draft)
      true -> {:noreply, assign(socket, confirm: true, errors: %{}, forecast: forecast(socket))}
    end
  end

  def handle_event("cancel-confirm", _, socket), do: {:noreply, assign(socket, confirm: false)}
  def handle_event("confirm", _, socket), do: create(socket, if(socket.assigns.f["when"] == "later", do: :schedule, else: :launch))

  defp forecast(%{assigns: %{f: f, settings: settings, current_scope: scope}}) do
    Campaigns.forecast(scope, if(f["ab"] == "true", do: [f["body"], f["body_b"]], else: [f["body"]]), String.to_integer(f["list_id"]), settings)
  end

  # Which of the two message boxes a suggestion is about.
  defp which(%{"v" => "b"}), do: "body_b"
  defp which(_), do: "body"

  defp put_body(socket, key, body), do: socket |> assign(f: Map.put(socket.assigns.f, key, body)) |> estimate() |> push_event("set-body", %{id: if(key == "body_b", do: "body-b", else: "body"), body: body})

  defp attrs(f, socket, mode) do
    base = %{name: f["name"], body: f["body"], list_id: f["list_id"], rate_per_second: f["rate_per_second"], quiet_hours: f["quiet_hours"] == "true"}
    base = if f["ab"] == "true", do: Map.merge(base, %{ab_test: true, body_b: f["body_b"], ab_sample_percent: f["ab_sample_percent"], ab_wait_minutes: f["ab_wait_minutes"], ab_fallback: f["ab_fallback"]}), else: base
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

    subscribed = socket.assigns.est.counts.subscribed

    cond do
      Map.has_key?(errs, "list_id") -> errs
      subscribed == 0 -> Map.put(errs, "list_id", "Nobody on this list can be texted.")
      f["ab"] == "true" and subscribed < 4 -> Map.put(errs, "ab", "An A/B test needs at least 4 people who can be texted. This list has #{subscribed}.")
      true -> errs
    end
  end

  defp create(socket, mode) do
    f = socket.assigns.f

    editing = socket.assigns.editing

    case if(editing, do: Campaigns.update(editing, attrs(f, socket, mode)), else: Campaigns.create(socket.assigns.current_scope, attrs(f, socket, mode))) do
      {:ok, campaign} when mode == :launch ->
        case Campaigns.launch(campaign) do
          {:ok, c} -> {:noreply, socket |> put_flash(:info, if(c.ab_test, do: "The test has started.", else: "Sending has started.")) |> push_navigate(to: ~p"/campaigns/#{c.id}")}
          # It is saved by now: another try must change that one, not add a second.
          {:error, why} -> {:noreply, socket |> assign(confirm: false, editing: campaign) |> put_flash(:error, why)}
        end

      {:ok, campaign} ->
        note = if mode == :schedule, do: "Scheduled. It will start on its own.", else: "Saved as a draft."
        {:noreply, socket |> put_flash(:info, note) |> push_navigate(to: ~p"/campaigns/#{campaign.id}")}

      {:error, why} when is_binary(why) ->
        {:noreply, socket |> put_flash(:error, why) |> push_navigate(to: ~p"/campaigns/#{editing.id}")}

      {:error, cs} ->
        errs = Ecto.Changeset.traverse_errors(cs, fn {msg, _} -> msg end) |> Map.new(fn {k, [m | _]} -> {to_string(k), m} end)
        # The confirmation was left open until the chosen time had gone by.
        errs = if errs["scheduled_at"], do: Map.put(errs, "at", "That time has already passed."), else: errs
        socket = if (errs["list_id"] || "") =~ "deleted", do: assign(socket, lists: Audience.lists(socket.assigns.current_scope), f: %{f | "list_id" => ""}) |> estimate(), else: socket
        {:noreply, assign(socket, errors: errs, confirm: false, tried: true)}
    end
  end

  defp estimate(socket) do
    f = socket.assigns.f
    list_id = case Integer.parse(f["list_id"] || "") do {id, ""} -> id; _ -> nil end
    est = Campaigns.estimate(socket.assigns.current_scope, f["body"], list_id, socket.assigns.settings)
    rate = case Integer.parse(f["rate_per_second"] || "") do {r, ""} when r in 1..100 -> r; _ -> 10 end

    ab = f["ab"] == "true"
    est_b = if ab, do: Campaigns.estimate(socket.assigns.current_scope, f["body_b"], list_id, socket.assigns.settings)
    percent = case Integer.parse(f["ab_sample_percent"] || "") do {n, ""} when n in 5..50 -> n; _ -> 20 end
    {each, others} = ABTest.group_sizes(est.counts.subscribed, percent)

    # The test groups are priced exactly; everyone else at the dearer variant, since either may win.
    cost = if ab, do: est.price_micros * (each * est.count.segments + each * est_b.count.segments + others * max(est.count.segments, est_b.count.segments)), else: est.cost_micros

    assign(socket,
      est: est,
      est_b: est_b,
      ab: ab,
      percent: percent,
      each: each,
      others: others,
      cost: cost,
      notes: notes(f["body"], "a") ++ if(ab, do: notes(f["body_b"], "b"), else: []),
      rate: rate,
      duration: if(est.counts.subscribed > 0, do: ceil(est.counts.subscribed / rate), else: 0)
    )
  end

  # What is worth knowing about a message before it is sent. `v` is the variant it belongs to.
  defp notes(body, v) do
    raw = Segments.count(body)
    key = fn name -> if v == "b", do: "b-" <> name, else: name end

    [
      raw.encoding == :ucs2 && {:warn, key.("encoding"), "#{Enum.join(Enum.take(raw.offenders, 4), "  ")} #{if length(raw.offenders) == 1, do: "is", else: "are"} outside the standard text alphabet, so each part holds 70 characters instead of 160.", if(Segments.simplify(body) != body, do: {"simplify", "Use plain characters"}), v},
      String.trim(body) != "" and not (body =~ ~r/\bstop\b/i) && {:info, key.("stop"), "Marketing texts should tell people how to opt out.", {"add-stop", "Add “Reply STOP to opt out.”"}, v},
      (bare = Template.fields_without_fallback(body)) != [] && {:info, key.("fallback"), "#{Enum.map_join(bare, ", ", &"{{#{&1}}}")} #{if length(bare) == 1, do: "has", else: "have"} no fallback. For a contact missing it, write {{first_name|there}} to say “there” instead of leaving a gap.", nil, v},
      (unknown = Template.fields(body) -- Template.known_fields()) != [] && {:warn, key.("unknown"), "#{Enum.map_join(unknown, ", ", &"{{#{&1}}}")} #{if length(unknown) == 1, do: "is not a field your contacts have, so it", else: "are not fields your contacts have, so they"} will be blank.", nil, v}
    ]
    |> Enum.filter(& &1)
  end

  defp wait_label(minutes), do: minutes |> String.to_integer() |> wait()

  def render(assigns) do
    {qs, qe} = Settings.quiet_window(assigns.settings)
    # With no carrier connected a one-minute wait is offered, so a test can be watched from start to finish.
    waits = if Volley.Carrier.simulated?(assigns.current_scope), do: [{"1", "1 minute, to try it with the simulator"} | @waits], else: @waits
    assigns = assign(assigns, qs: QuietHours.format_minutes(qs), qe: QuietHours.format_minutes(qe), fields: Template.known_fields() -- ["phone", "email"], waits: waits)

    ~H"""
    <Layouts.app flash={@flash} active={:campaigns} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head">
        <div>
          <.link :if={!@editing} navigate={~p"/campaigns"} class="crumb"><.icon name="back" />Campaigns</.link>
          <.link :if={@editing} navigate={~p"/campaigns/#{@editing.id}"} class="crumb"><.icon name="back" />Back without saving</.link>
          <h1>{if @editing, do: "Edit campaign", else: "New campaign"}</h1>
        </div>
      </header>

      <form id="composer" phx-change="change" phx-submit="save" class="composer" autocomplete="off">
        <div class="composer-main">
          <section class="card pad">
            <h2 class="step"><b>1</b>Who is it for?</h2>
            <div class="field-row">
              <label class="field">
                <span>Campaign name</span>
                <input type="text" name="c[name]" value={@f["name"]} placeholder="Spring sale announcement" maxlength="120" phx-debounce="300" class={@errors["name"] && "bad"} aria-invalid={@errors["name"] && "true"} />
                <em :if={@errors["name"]}>A name {@errors["name"]}.</em>
              </label>
              <label class="field">
                <span>Send to</span>
                <select name="c[list_id]" class={@errors["list_id"] && "bad"} aria-invalid={@errors["list_id"] && "true"}>
                  <option value="">Choose a list…</option>
                  <option :for={l <- @lists} value={l.id} selected={to_string(l.id) == @f["list_id"]}>{l.name} ({num(l.subscribed)})</option>
                </select>
                <em :if={@errors["list_id"]}>{cond do
                  @errors["list_id"] =~ "Nobody" -> @errors["list_id"]
                  @errors["list_id"] =~ "deleted" -> "That list has been deleted. Choose another."
                  true -> "Choose a list to send to."
                end}</em>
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
              <span :if={!@ab}>Message</span>
              <span :if={@ab}><b class="vtag">A</b>Variant A</span>
              <textarea id="body" name="c[body]" rows="5" placeholder="Hi {{first_name|there}}, …" phx-debounce="150" phx-hook="Body" class={@errors["body"] && "bad"} aria-invalid={@errors["body"] && "true"}>{@f["body"]}</textarea>
              <em :if={@errors["body"]}>The message {@errors["body"]}.</em>
            </label>
            <.message_tools count={@est.count} fields={@fields} target="body" notes={Enum.filter(@notes, &(elem(&1, 4) == "a"))} />

            <label class={["check", @ab && "on"]}>
              <input type="checkbox" name="c[ab]" value="true" checked={@ab} />
              <span>
                <strong>Test two versions</strong>
                <small>Send each to a small random group first. The one more people reply to goes to everyone else.</small>
              </span>
            </label>
            <p :if={@errors["ab"]} class="form-error">{@errors["ab"]}</p>

            <div :if={@ab} class="ab-setup" id="ab-setup">
              <label class="field">
                <span><b class="vtag b">B</b>Variant B</span>
                <textarea id="body-b" name="c[body_b]" rows="5" placeholder="The same offer, said another way…" phx-debounce="150" phx-hook="Body" class={@errors["body_b"] && "bad"} aria-invalid={@errors["body_b"] && "true"}>{@f["body_b"]}</textarea>
                <em :if={@errors["body_b"]}>Variant B {@errors["body_b"]}.</em>
              </label>
              <.message_tools count={@est_b.count} fields={@fields} target="body-b" notes={Enum.filter(@notes, &(elem(&1, 4) == "b"))} />

              <div class="field-row">
                <label class="field">
                  <span>Test on {@percent}% of the list</span>
                  <input type="range" name="c[ab_sample_percent]" min="10" max="50" step="5" value={@percent} />
                  <small :if={@est.counts.subscribed >= 4}>{counted(@each, "person gets", "people get")} A, {num(@each)} get B, chosen at random. {counted(@others, "person waits", "people wait")} for the winner.</small>
                  <small :if={@est.counts.subscribed < 4}>Half of the test group gets each variant, chosen at random.</small>
                </label>
                <label class="field">
                  <span>Wait for replies</span>
                  <select name="c[ab_wait_minutes]">
                    <option :for={{value, label} <- @waits} value={value} selected={value == @f["ab_wait_minutes"]}>{label}</option>
                  </select>
                  <small>Counted from the moment the last test message is sent.</small>
                </label>
              </div>
              <div class="field">
                <span>If there is no clear winner</span>
                <div class="seg" role="radiogroup" aria-label="If there is no clear winner">
                  <label class={@f["ab_fallback"] == "a" && "on"}><input type="radio" name="c[ab_fallback]" value="a" checked={@f["ab_fallback"] == "a"} />Send variant A</label>
                  <label class={@f["ab_fallback"] == "ask" && "on"}><input type="radio" name="c[ab_fallback]" value="ask" checked={@f["ab_fallback"] == "ask"} />Ask me</label>
                </div>
                <small>
                  The winner is the variant more people reply to, not counting opt-outs. If the gap could be chance, or too few people reply, Volley says so and {if @f["ab_fallback"] == "ask", do: "holds everyone else until you choose", else: "sends variant A"}.
                  <span :if={@est.counts.subscribed >= 4 and @each < 100}>With {counted(@each, "person", "people")} in each group, only a large difference will show.</span>
                </small>
              </div>
            </div>
          </section>

          <section class="card pad">
            <h2 class="step"><b>3</b>When and how fast?</h2>
            <div class="seg" role="radiogroup" aria-label="When to send">
              <label class={@f["when"] == "now" && "on"}><input type="radio" name="c[when]" value="now" checked={@f["when"] == "now"} />Send now</label>
              <label class={@f["when"] == "later" && "on"}><input type="radio" name="c[when]" value="later" checked={@f["when"] == "later"} />Schedule</label>
            </div>
            <label :if={@f["when"] == "later"} class="field narrow">
              <span>Start at ({@settings["default_timezone"]})</span>
              <input type="datetime-local" name="c[at]" value={@f["at"]} class={@errors["at"] && "bad"} aria-invalid={@errors["at"] && "true"} />
              <em :if={@errors["at"]}>{@errors["at"]}</em>
            </label>
            <div class="field-row">
              <label class="field">
                <span>Pace: {@rate} a second</span>
                <input type="range" name="c[rate_per_second]" min="1" max="100" value={@rate} />
                <small :if={@duration > 0}>Sending to everyone takes {about(@duration)}.</small>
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
            <button type="submit" name="go" value="draft" class="btn">{if @editing && @editing.status == "scheduled", do: "Unschedule and save as draft", else: "Save as draft"}</button>
            <button type="submit" name="go" value="send" class="btn primary">{if @f["when"] == "later", do: "Review and schedule", else: "Review and send"}<.icon name="arrow" /></button>
          </div>
        </div>

        <aside class="composer-side">
          <div class="phone" aria-label="Preview of the message">
            <div class="phone-top"><span>{if @settings["sender_name"] != "", do: @settings["sender_name"], else: "Your number"}</span><small>Text message</small></div>
            <div class="phone-body">
              <small :if={@ab} class="bubble-cap"><b class="vtag sm">A</b>Variant A</small>
              <div :if={@est.preview != ""} class="bubble in">{@est.preview}</div>
              <div :if={@est.preview == ""} class="bubble in ghost">Your message appears here as you write it.</div>
              <small :if={@ab} class="bubble-cap"><b class="vtag sm b">B</b>Variant B</small>
              <div :if={@ab and @est_b.preview != ""} class="bubble in">{@est_b.preview}</div>
              <div :if={@ab and @est_b.preview == ""} class="bubble in ghost">Variant B appears here.</div>
            </div>
          </div>
          <p class="preview-as">{if @est.sample, do: "Shown as #{contact_name(@est.sample)} will see it", else: "Shown with sample details"}</p>
          <dl class="cost">
            <div><dt>Recipients</dt><dd>{num(@est.counts.subscribed)}</dd></div>
            <div><dt>Parts each</dt><dd>{if @ab, do: "A: #{@est.count.segments} · B: #{@est_b.count.segments}", else: @est.count.segments}</dd></div>
            <div><dt>Price a part</dt><dd>{money(@est.price_micros)}</dd></div>
            <div class="total"><dt>{if @ab and @est.count.segments != @est_b.count.segments, do: "Cost, at most", else: "Estimated cost"}</dt><dd>{money(@cost)}</dd></div>
          </dl>
        </aside>
      </form>

      <.modal :if={@confirm} id="confirm" title={cond do
        @f["when"] == "later" -> "Schedule this campaign?"
        @ab -> "Start this A/B test now?"
        true -> "Send this campaign now?"
      end} on_close={JS.push("cancel-confirm")}>
        <div :if={!@ab} class="bubble in static">{@est.preview}</div>
        <div :if={@ab} class="ab-pair">
          <small class="bubble-cap"><b class="vtag sm">A</b>Variant A, to {counted(@each, "person", "people")}</small>
          <div class="bubble in static">{@est.preview}</div>
          <small class="bubble-cap"><b class="vtag sm b">B</b>Variant B, to {counted(@each, "person", "people")}</small>
          <div class="bubble in static">{@est_b.preview}</div>
        </div>
        <dl class="cost">
          <div><dt>To</dt><dd>{counted(@est.counts.subscribed, "person", "people")} on {Enum.find_value(@lists, &(to_string(&1.id) == @f["list_id"] && &1.name))}</dd></div>
          <div :if={@ab}><dt>Then</dt><dd>Waits {wait_label(@f["ab_wait_minutes"])}, sends the winner to the other {num(@others)}</dd></div>
          <div :if={@ab}><dt>No clear winner</dt><dd>{if @f["ab_fallback"] == "ask", do: "Asks you which to send", else: "Sends variant A"}</dd></div>
          <div><dt>Pace</dt><dd>{@rate} a second, {about(@duration)}</dd></div>
          <div><dt>Sending hours</dt><dd>{if @f["quiet_hours"] == "true", do: "#{@qs} to #{@qe}, recipient's time", else: "Off: sends at any hour"}</dd></div>
          <div><dt>Parts each</dt><dd>{parts_each(@forecast)}</dd></div>
          <div class="total"><dt>{if @ab, do: "Cost, at most", else: "Cost"}</dt><dd>{money(@forecast.cost_micros)}</dd></div>
        </dl>
        <.forecast_notes f={@forecast} />
        <p :if={Volley.Carrier.simulated?(@current_scope)} class="hint">No carrier is connected, so this is a simulation: nobody receives a text and nothing is charged.</p>
        <p :if={not Volley.Carrier.simulated?(@current_scope)} class="hint strong">These are real text messages to real people. Once sent they cannot be recalled.</p>
        <:footer>
          <button type="button" class="btn" phx-click="cancel-confirm">Keep editing</button>
          <button type="button" class="btn primary" phx-click="confirm" phx-disable-with="Starting…">{cond do
            @f["when"] == "later" -> "Schedule"
            @ab -> "Start the test"
            true -> "Send to #{counted(@est.counts.subscribed, "person", "people")}"
          end}</button>
        </:footer>
      </.modal>
    </Layouts.app>
    """
  end

  attr :count, :map, required: true
  attr :fields, :list, required: true
  attr :target, :string, required: true
  attr :notes, :list, required: true

  # The merge-field buttons, the character meter and the warnings under a message box.
  defp message_tools(assigns) do
    ~H"""
    <div class="chips">
      <span>Insert</span>
      <button :for={f <- @fields} type="button" class="chip" data-insert={"{{#{f}#{if f == "first_name", do: "|there"}}}"} data-target={@target}>{String.replace(f, "_", " ")}</button>
    </div>
    <div class="meter">
      <div><strong>{@count.units}</strong><span>characters</span></div>
      <div><strong>{@count.segments}</strong><span>{if @count.segments == 1, do: "part", else: "parts"} per person</span></div>
      <div><strong>{if @count.encoding == :gsm7, do: "Standard", else: "Unicode"}</strong><span>{@count.per_segment} characters a part</span></div>
      <div><strong>{@count.remaining}</strong><span>left in this part</span></div>
    </div>
    <ul class="notes" :if={@notes != []}>
      <li :for={{kind, key, text, action, v} <- @notes} class={kind} id={"note-#{key}"}>
        <.icon name={if kind == :warn, do: "alert", else: "shield"} />
        <span>{text}</span>
        <button :if={action} type="button" class="btn small" phx-click={elem(action, 0)} phx-value-v={v}>{elem(action, 1)}</button>
      </li>
    </ul>
    """
  end
end
