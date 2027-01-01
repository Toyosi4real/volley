defmodule VolleyWeb.SettingsLive do
  use VolleyWeb, :live_view
  alias Volley.{Settings, QuietHours, Keywords, Carrier}

  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Settings", s: form_values(Settings.all(socket.assigns.current_scope)), errors: %{}, saved: false)}
  end

  defp form_values(s) do
    s
    |> Map.put("quiet_start_t", hhmm(s["quiet_start"]))
    |> Map.put("quiet_end_t", hhmm(s["quiet_end"]))
    |> Map.put("price", VolleyWeb.Format.decimal(String.to_integer(s["price_micros"]) / 10_000, 2, 4))
  end

  defp hhmm(min) do
    m = String.to_integer(min)
    # The end of the day has no time of its own in a time field: midnight is written 00:00.
    if m >= 1440, do: "00:00", else: "#{String.pad_leading(to_string(div(m, 60)), 2, "0")}:#{String.pad_leading(to_string(rem(m, 60)), 2, "0")}"
  end

  defp minutes(text) do
    case String.split(text || "", ":") do
      [h, m] -> with {h, ""} <- Integer.parse(h), {m, ""} <- Integer.parse(m), do: to_string(h * 60 + m), else: (_ -> "x")
      _ -> "x"
    end
  end

  # As the end of the window 00:00 is the midnight that closes the day, not the one that opens it.
  defp closing(text) do
    case minutes(text) do
      "0" -> "1440"
      other -> other
    end
  end

  def handle_event("change", %{"s" => params}, socket), do: {:noreply, assign(socket, s: Map.merge(socket.assigns.s, params), saved: false)}

  def handle_event("save", %{"s" => params}, socket) do
    price =
      case Float.parse(String.trim(params["price"] || "")) do
        {cents, ""} when cents >= 0 and cents <= 100 -> to_string(round(cents * 10_000))
        _ -> "x"
      end

    update = params |> Map.drop(["price", "quiet_start_t", "quiet_end_t"]) |> Map.merge(%{"quiet_start" => minutes(params["quiet_start_t"]), "quiet_end" => closing(params["quiet_end_t"]), "price_micros" => price})

    case Settings.update(socket.assigns.current_scope, update) do
      :ok -> {:noreply, socket |> assign(s: form_values(Settings.all(socket.assigns.current_scope)), errors: %{}, saved: true, workspace: Settings.get(socket.assigns.current_scope, "workspace"), zone: Settings.get(socket.assigns.current_scope, "default_timezone")) |> put_flash(:info, "Settings saved.")}
      {:error, errors} -> {:noreply, assign(socket, s: Map.merge(socket.assigns.s, params), errors: errors, saved: false)}
    end
  end

  attr :name, :string, required: true
  attr :words, :list, required: true
  attr :s, :map, required: true
  attr :errors, :map, required: true
  attr :note, :string, default: nil

  defp reply(assigns) do
    assigns = assign(assigns, count: Volley.Segments.count(String.trim(assigns.s[assigns.name] || "")), error: assigns.errors[assigns.name])

    ~H"""
    <label class="field">
      <span>When someone texts <code :for={w <- @words}>{String.upcase(w)}</code></span>
      <textarea name={"s[#{@name}]"} rows="2" class={@error && "bad"} aria-invalid={@error && "true"} phx-debounce="150">{@s[@name]}</textarea>
      <em :if={@error}>{@error}</em>
      <small>{@note} <span :if={@count.segments > 0} id={"#{@name}-parts"}>{counted(@count.segments, "part", "parts")} each time{if @count.encoding == :ucs2, do: ", because it has characters outside the standard text alphabet"}.</span></small>
    </label>
    """
  end

  def render(assigns) do
    tw = Volley.Carrier.Twilio.config()
    assigns = assign(assigns, simulated: Carrier.simulated?(assigns.current_scope), connected: Carrier.impl().live?(), carrier: Carrier.label(assigns.current_scope), public_url: tw[:public_url], from: tw[:from])

    ~H"""
    <Layouts.app flash={@flash} active={:settings} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head"><div><h1>Settings</h1><p>How this workspace sends, and the rules it keeps.</p></div></header>

      <div class="settings">
        <form id="settings" phx-change="change" phx-submit="save" class="settings-main" autocomplete="off">
          <section class="card pad">
            <h2>Workspace</h2>
            <div class="field-row">
              <label class="field"><span>Workspace name</span><input type="text" name="s[workspace]" value={@s["workspace"]} maxlength="60" class={@errors["workspace"] && "bad"} aria-invalid={@errors["workspace"] && "true"} /><em :if={@errors["workspace"]}>A name {@errors["workspace"]}.</em><small>Also the name of your account.</small></label>
              <label class="field"><span>Sender name shown in previews</span><input type="text" name="s[sender_name]" value={@s["sender_name"]} maxlength="30" placeholder="Your brand" /></label>
            </div>
            <div class="field-row">
              <label class="field">
                <span>Default country for numbers</span>
                <select name="s[default_country]"><option :for={{c, name} <- Volley.Phone.country_options()} value={c} selected={@s["default_country"] == c}>{name}</option></select>
                <small>Numbers written without a country code are read as this country's.</small>
              </label>
              <label class="field">
                <span>Price for one message part (US cents)</span>
                <input type="text" inputmode="decimal" name="s[price]" value={@s["price"]} class={@errors["price_micros"] && "bad"} aria-invalid={@errors["price_micros"] && "true"} />
                <em :if={@errors["price_micros"]}>Enter a price in cents, such as 0.83.</em>
                <small>Used for estimates and reports. Your carrier's bill is the real figure.</small>
              </label>
            </div>
          </section>

          <section class="card pad">
            <h2>Sending hours</h2>
            <p class="lede">Campaigns that respect sending hours only text each person inside this window, in that person's own time zone.</p>
            <div class="field-row three">
              <label class="field"><span>From</span><input type="time" name="s[quiet_start_t]" value={@s["quiet_start_t"]} class={@errors["quiet_start"] && "bad"} aria-invalid={@errors["quiet_start"] && "true"} /><em :if={@errors["quiet_start"]}>Choose a start time.</em></label>
              <label class="field"><span>Until</span><input type="time" name="s[quiet_end_t]" value={@s["quiet_end_t"]} class={@errors["quiet_end"] && "bad"} aria-invalid={@errors["quiet_end"] && "true"} /><em :if={@errors["quiet_end"]}>{if @errors["quiet_end"] =~ "later", do: "The end must be later than the start.", else: "Choose an end time."}</em></label>
              <label class="field"><span>Time zone for contacts without one</span><input type="text" name="s[default_timezone]" value={@s["default_timezone"]} list="zones" class={@errors["default_timezone"] && "bad"} aria-invalid={@errors["default_timezone"] && "true"} /><em :if={@errors["default_timezone"]}>That {@errors["default_timezone"]}.</em></label>
            </div>
            <.zone_list />
            <p class="hint">US law (TCPA) forbids marketing texts before 8am or after 9pm in the recipient's time. A narrower window leaves room for a wrong time zone.</p>
          </section>

          <section class="card pad">
            <h2>Automatic replies</h2>
            <p class="lede">Sent at once when someone texts a keyword. These keywords are fixed, because carriers require them.</p>
            <.reply name="stop_reply" words={Enum.take(Keywords.stop_words(), 5)} s={@s} errors={@errors} note="They are opted out immediately and never texted again unless they text START." />
            <.reply name="start_reply" words={Enum.take(Keywords.start_words(), 3)} s={@s} errors={@errors} />
            <.reply name="help_reply" words={Keywords.help_words()} s={@s} errors={@errors} />
          </section>

          <div class="composer-actions"><span :if={@saved} class="saved"><.icon name="check" />Saved</span><button type="submit" class="btn primary">Save settings</button></div>
        </form>

        <aside class="settings-side">
          <section class="card pad">
            <h2>Carrier</h2>
            <div class={["carrier-card", @simulated && "sim"]}>
              <i></i>
              <div><strong>{@carrier}</strong><span>{if @simulated, do: "Messages are simulated. Nobody receives a text and nothing is charged.", else: "Live. Messages are sent from #{@from}."}</span></div>
            </div>
            <div :if={@simulated and @connected}>
              <p class="lede">This server is connected to a carrier, but the connection serves one account, and it is not this one. Whoever runs the server can move it here.</p>
            </div>
            <div :if={@simulated and not @connected}>
              <p class="lede">To send real texts, start Volley with your own Twilio account:</p>
              <pre class="code">TWILIO_ACCOUNT_SID=AC…
    TWILIO_AUTH_TOKEN=…
    TWILIO_FROM=+1…
    PUBLIC_URL=https://your-domain</pre>
              <p class="hint">The simulator delivers about 95% of messages, fails the rest the way real carriers do, and has a few people write back, some to say STOP.</p>
            </div>
            <div :if={not @simulated}>
              <p class="lede">Set these as webhooks on your Twilio number so receipts and replies reach Volley:</p>
              <dl class="facts tall">
                <div><dt>A message comes in</dt><dd class="mono">{@public_url || "PUBLIC_URL is not set"}/webhooks/twilio/inbound</dd></div>
                <div><dt>Status callback</dt><dd>Set by Volley on each message</dd></div>
              </dl>
              <p :if={!@public_url} class="form-error">PUBLIC_URL is not set, so delivery receipts and replies cannot arrive.</p>
            </div>
          </section>
          <section class="card pad">
            <h2>What Volley enforces</h2>
            <ul class="rules">
              <li><.icon name="shield" /><span><strong>Opt-outs are final.</strong> A STOP reply blocks every later message to that number, in campaigns and in the inbox.</span></li>
              <li><.icon name="clock" /><span><strong>Sending hours.</strong> {QuietHours.format_minutes(String.to_integer(Settings.get(@current_scope, "quiet_start")))} to {QuietHours.format_minutes(String.to_integer(Settings.get(@current_scope, "quiet_end")))}, recipient's time.</span></li>
              <li><.icon name="check" /><span><strong>One message each.</strong> A campaign cannot text the same person twice, even after a crash.</span></li>
            </ul>
          </section>
        </aside>
      </div>
    </Layouts.app>
    """
  end
end
