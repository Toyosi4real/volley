defmodule VolleyWeb.CoreComponents do
  @moduledoc "Small pieces shared by every page."
  use Phoenix.Component
  alias Phoenix.LiveView.JS

  attr :flash, :map, required: true

  def flash_group(assigns) do
    ~H"""
    <div class="toasts" aria-live="polite">
      <div :for={{kind, msg} <- [info: Phoenix.Flash.get(@flash, :info), error: Phoenix.Flash.get(@flash, :error)]} :if={msg} id={"flash-#{kind}"} class={"toast #{kind}"} role="status" phx-hook="Toast" phx-click={JS.push("lv:clear-flash", value: %{key: kind}) |> JS.hide(to: "#flash-#{kind}")}>
        <.icon name={if kind == :info, do: "check", else: "alert"} />
        <span>{msg}</span>
      </div>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :class, :string, default: nil

  def icon(assigns) do
    ~H"""
    <svg class={["icon", @class]} viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{Phoenix.HTML.raw(paths(@name))}</svg>
    """
  end

  defp paths("overview"), do: ~s(<rect x="3.5" y="3.5" width="7" height="8" rx="1.5"/><rect x="13.5" y="3.5" width="7" height="5" rx="1.5"/><rect x="13.5" y="12.5" width="7" height="8" rx="1.5"/><rect x="3.5" y="15.5" width="7" height="5" rx="1.5"/>)
  defp paths("campaigns"), do: ~s(<path d="M21 3 10.5 13.5"/><path d="M21 3l-6.5 18-4-7.5L3 9.5 21 3z"/>)
  defp paths("contacts"), do: ~s(<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c.6-3.6 3.2-5.5 6.5-5.5s5.9 1.9 6.5 5.5"/><path d="M16 4.8a3.5 3.5 0 0 1 0 6.4"/><path d="M18.5 14.9c1.7.8 2.7 2.4 3 5.1"/>)
  defp paths("inbox"), do: ~s(<path d="M4 5.5h16a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1h-8l-4.5 3.5v-3.5H4a1 1 0 0 1-1-1v-9a1 1 0 0 1 1-1z"/>)
  defp paths("settings"), do: ~s(<path d="M4 7h9"/><path d="M17 7h3"/><circle cx="15" cy="7" r="2"/><path d="M4 17h3"/><path d="M11 17h9"/><circle cx="9" cy="17" r="2"/>)
  defp paths("account"), do: ~s(<circle cx="12" cy="8.500" r="4"/><path d="M4.500 20.500c.8-4 3.700-6 7.500-6s6.700 2 7.500 6"/>)
  defp paths("eye"), do: ~s(<path d="M2.500 12S6 5.500 12 5.500 21.500 12 21.500 12 18 18.500 12 18.500 2.500 12 2.500 12z"/><circle cx="12" cy="12" r="3"/>)
  defp paths("exit"), do: ~s(<path d="M10 4H6a1.500 1.500 0 0 0-1.500 1.500v13A1.500 1.500 0 0 0 6 20h4"/><path d="M10 12h10"/><path d="m16 8 4 4-4 4"/>)
  defp paths("plus"), do: ~s(<path d="M12 5v14M5 12h14"/>)
  defp paths("search"), do: ~s(<circle cx="11" cy="11" r="6.5"/><path d="m20 20-4.2-4.2"/>)
  defp paths("upload"), do: ~s(<path d="M12 15V4"/><path d="m7.5 8.5 4.5-4.5 4.5 4.5"/><path d="M4 15v3.5A1.5 1.5 0 0 0 5.5 20h13a1.5 1.5 0 0 0 1.5-1.5V15"/>)
  defp paths("download"), do: ~s(<path d="M12 4v11"/><path d="m7.500 10.500 4.500 4.500 4.500-4.500"/><path d="M4 15v3.500A1.500 1.500 0 0 0 5.500 20h13a1.500 1.500 0 0 0 1.500-1.500V15"/>)
  defp paths("pause"), do: ~s(<rect x="6.5" y="5" width="3.5" height="14" rx="1"/><rect x="14" y="5" width="3.5" height="14" rx="1"/>)
  defp paths("play"), do: ~s(<path d="M7 4.8v14.4a.8.8 0 0 0 1.2.7l12-7.2a.8.8 0 0 0 0-1.4l-12-7.2a.8.8 0 0 0-1.2.7z"/>)
  defp paths("x"), do: ~s(<path d="M6 6l12 12M18 6 6 18"/>)
  defp paths("check"), do: ~s(<path d="m5 12.5 4.5 4.5L19 7.5"/>)
  defp paths("clock"), do: ~s(<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>)
  defp paths("alert"), do: ~s(<path d="M12 4 2.8 19.5h18.4L12 4z"/><path d="M12 10v4.5"/><path d="M12 17.2v.1"/>)
  defp paths("arrow"), do: ~s(<path d="M5 12h14"/><path d="m13 6 6 6-6 6"/>)
  defp paths("back"), do: ~s(<path d="M19 12H5"/><path d="m11 6-6 6 6 6"/>)
  defp paths("moon"), do: ~s(<path d="M20 14.5A8.5 8.5 0 0 1 9.5 4a8.5 8.5 0 1 0 10.5 10.5z"/>)
  defp paths("shield"), do: ~s(<path d="M12 3.5 4.5 6.5v5.2c0 4.4 3 7.6 7.5 8.8 4.5-1.200 7.5-4.4 7.5-8.8V6.500L12 3.500z"/><path d="m9 12 2.2 2.200L15 10.200"/>)
  defp paths("file"), do: ~s(<path d="M13.5 3.5H7A1.500 1.500 0 0 0 5.500 5v14A1.500 1.500 0 0 0 7 20.500h10a1.500 1.500 0 0 0 1.500-1.500V8.500l-5-5z"/><path d="M13.500 3.500v5h5"/>)
  defp paths("trash"), do: ~s(<path d="M4.500 7h15"/><path d="M9.500 7V4.500h5V7"/><path d="M6.500 7l.8 12a1.500 1.500 0 0 0 1.500 1.400h6.400a1.500 1.500 0 0 0 1.500-1.400l.8-12"/>)
  defp paths("bolt"), do: ~s(<path d="M13 3 5 13.500h6l-1 7.500 8-10.500h-6l1-7.500z"/>)
  defp paths("reply"), do: ~s(<path d="M10 8 5 12.500l5 4.500"/><path d="M5 12.500h8.500a5.500 5.500 0 0 1 5.500 5.500v.5"/>)
  defp paths("ban"), do: ~s(<circle cx="12" cy="12" r="8.500"/><path d="m6 6 12 12"/>)
  defp paths("edit"), do: ~s(<path d="M4 20h4L19 9a2 2 0 0 0 0-2.800l-1.200-1.200a2 2 0 0 0-2.800 0L4 16v4z"/><path d="m13.500 6.500 4 4"/>)
  defp paths("copy"), do: ~s(<rect x="8.500" y="8.500" width="12" height="12" rx="2"/><path d="M15.500 8.500V5.500a2 2 0 0 0-2-2h-8a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h3"/>)
  defp paths(_), do: ""

  attr :status, :string, required: true
  attr :label, :string, default: nil

  def pill(assigns) do
    ~H"""
    <span class={"pill s-#{@status}"}><i></i>{@label || VolleyWeb.Format.status_label(@status)}</span>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :sub, :string, default: nil
  attr :on_close, :any, required: true
  attr :wide, :boolean, default: false
  slot :inner_block, required: true
  slot :footer

  def modal(assigns) do
    ~H"""
    <div id={@id} class="modal-wrap" phx-hook="ReturnFocus" phx-window-keydown={@on_close} phx-key="escape">
      <div class="modal-shade" phx-click={@on_close}></div>
      <.focus_wrap id={"#{@id}-dialog"} class={["modal", @wide && "wide"]} role="dialog" aria-modal="true" aria-labelledby={"#{@id}-title"}>
        <header>
          <div>
            <h2 id={"#{@id}-title"}>{@title}</h2>
            <p :if={@sub}>{@sub}</p>
          </div>
          <button type="button" class="icon-btn" phx-click={@on_close} aria-label="Close"><.icon name="x" /></button>
        </header>
        <div class="modal-body">{render_slot(@inner_block)}</div>
        <footer :if={@footer != []}>{render_slot(@footer)}</footer>
      </.focus_wrap>
    </div>
    """
  end

  attr :f, :map, required: true

  @doc "What a forecast has to say beyond its numbers: who costs more than the rest, and who gets nothing."
  def forecast_notes(assigns) do
    ~H"""
    <p :if={@f.unicode > 0} class="hint" id="forecast-unicode">{VolleyWeb.Format.counted(@f.unicode, "person has a letter", "people have letters")} outside the standard text alphabet in their details, such as Ł or 李, so their message takes more parts.</p>
    <p :if={@f.empty > 0} class="hint strong" id="forecast-empty">{VolleyWeb.Format.counted(@f.empty, "person", "people")} would get an empty message, and will be skipped.</p>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :type, :string, default: "text"
  attr :value, :string, default: nil
  attr :error, :string, default: nil
  attr :hint, :string, default: nil
  attr :describedby, :string, default: nil, doc: "the id of a message about the whole form that this field should be read with"
  attr :rest, :global, include: ~w(autocomplete autofocus required maxlength minlength placeholder inputmode spellcheck autocapitalize)

  @doc """
  A field of the account forms. Its error and hint are tied to it for screen
  readers, and a password can be shown while it is typed.
  """
  def account_field(assigns) do
    ids = [assigns.describedby, assigns.error && "#{assigns.id}-error", assigns.hint && "#{assigns.id}-hint"] |> Enum.filter(& &1) |> Enum.join(" ")
    assigns = assign(assigns, ids: if(ids != "", do: ids), bad: assigns.error != nil or assigns.describedby != nil)

    ~H"""
    <div class="field">
      <label for={@id}>{@label}</label>
      <div class={@type == "password" && "secret"}>
        <input type={@type} id={@id} name={@name} value={@value} class={@bad && "bad"} aria-invalid={@bad && "true"} aria-describedby={@ids} {@rest} />
        <button :if={@type == "password"} type="button" class="reveal" aria-pressed="false" aria-controls={@id} aria-label={"Show #{String.downcase(@label)}"} phx-click={JS.toggle_attribute({"type", "text", "password"}, to: "##{@id}") |> JS.toggle_attribute({"aria-pressed", "true", "false"})}><.icon name="eye" /></button>
      </div>
      <em :if={@error} id={"#{@id}-error"}>{@error}</em>
      <small :if={@hint} id={"#{@id}-hint"}>{@hint}</small>
    </div>
    """
  end

  attr :id, :string, default: "zones"

  @doc "Suggestions for a time zone field, which takes `list={id}`."
  def zone_list(assigns) do
    ~H"""
    <datalist id={@id}><option :for={z <- Volley.QuietHours.common_zones()} value={z} /></datalist>
    """
  end

  attr :title, :string, required: true
  attr :body, :string, required: true
  attr :icon, :string, default: "inbox"
  slot :inner_block

  def empty(assigns) do
    ~H"""
    <div class="empty">
      <div class="empty-icon"><.icon name={@icon} /></div>
      <h3>{@title}</h3>
      <p>{@body}</p>
      {render_slot(@inner_block)}
    </div>
    """
  end
end
