defmodule VolleyWeb.Layouts do
  @moduledoc "The frame around every page: navigation on the left, the page on the right."
  use VolleyWeb, :html

  embed_templates "layouts/*"

  attr :flash, :map, required: true
  attr :active, :atom, required: true
  attr :unread, :integer, default: 0
  attr :workspace, :string, default: "Volley"
  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, simulated: Volley.Carrier.simulated?(), carrier: Volley.Carrier.label())

    ~H"""
    <a class="skip" href="#main">Skip to content</a>
    <div class="shell">
      <aside class="side">
        <a href={~p"/"} class="brand" aria-label="Volley, overview">
          <svg viewBox="0 0 32 32" width="28" height="28" aria-hidden="true"><rect width="32" height="32" rx="8" fill="#C6F432" /><path d="M8 10.5 14.5 22 24 9" fill="none" stroke="#0B0F14" stroke-width="3.2" stroke-linecap="round" stroke-linejoin="round" /></svg>
          <span>Volley</span>
        </a>
        <div class="workspace" title="Workspace">{@workspace}</div>
        <nav aria-label="Main">
          <.link navigate={~p"/"} class={@active == :overview && "on"} aria-current={@active == :overview && "page"}><.icon name="overview" /><span>Overview</span></.link>
          <.link navigate={~p"/campaigns"} class={@active == :campaigns && "on"} aria-current={@active == :campaigns && "page"}><.icon name="campaigns" /><span>Campaigns</span></.link>
          <.link navigate={~p"/contacts"} class={@active == :contacts && "on"} aria-current={@active == :contacts && "page"}><.icon name="contacts" /><span>Contacts</span></.link>
          <.link navigate={~p"/inbox"} class={@active == :inbox && "on"} aria-current={@active == :inbox && "page"}>
            <.icon name="inbox" /><span>Inbox</span><b :if={@unread > 0} class="badge">{@unread}<span class="sr"> unread</span></b>
          </.link>
          <.link navigate={~p"/settings"} class={@active == :settings && "on"} aria-current={@active == :settings && "page"}><.icon name="settings" /><span>Settings</span></.link>
        </nav>
        <div class="side-foot">
          <.link navigate={~p"/settings"} class={["carrier", @simulated && "sim"]} title={if @simulated, do: "No carrier is connected. Messages are simulated and reach nobody.", else: "Messages are sent through #{@carrier}."}>
            <i></i>
            <span>
              <strong>{@carrier}</strong>
              <small>{if @simulated, do: "Nothing is really sent", else: "Live sending"}</small>
            </span>
          </.link>
          <button type="button" class="theme" id="theme-toggle" phx-hook="Theme" aria-label="Switch between light and dark">
            <.icon name="moon" />
          </button>
        </div>
      </aside>
      <main class="main" id="main" tabindex="-1">{render_slot(@inner_block)}</main>
    </div>
    <.flash_group flash={@flash} />
    """
  end
end
