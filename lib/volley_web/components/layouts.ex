defmodule VolleyWeb.Layouts do
  @moduledoc "The frames around the pages: the console's, with navigation on the left, and the plain one for signing in."
  use VolleyWeb, :html

  embed_templates "layouts/*"

  attr :flash, :map, required: true
  attr :active, :atom, required: true
  attr :unread, :integer, default: 0
  attr :workspace, :string, default: "Volley"
  attr :scope, Volley.Accounts.Scope, required: true
  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, simulated: Volley.Carrier.simulated?(assigns.scope), carrier: Volley.Carrier.label(assigns.scope), demo: assigns.scope.account.kind == "demo")

    ~H"""
    <a class="skip" href="#main">Skip to content</a>
    <div class="shell">
      <aside class="side">
        <a href={~p"/"} class="brand" aria-label="Volley, overview">
          <.mark />
          <span>Volley</span>
        </a>
        <.link navigate={~p"/account"} class={["workspace", @active == :account && "on"]} aria-current={@active == :account && "page"} title="Your account">
          <span class="sr">Account: </span><strong>{@workspace}</strong><small>{if @demo, do: "Demo account", else: @scope.account.email}</small>
        </.link>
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
          <.link navigate={~p"/account"} class={["theme", "me", @active == :account && "on"]} aria-current={@active == :account && "page"} aria-label="Your account"><.icon name="account" /></.link>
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

  attr :flash, :map, required: true
  attr :title, :string, required: true
  attr :lede, :string, required: true
  slot :inner_block, required: true
  slot :under, doc: "what goes under the card"

  @doc "The page somebody without an account sees: one card in the middle."
  def entry(assigns) do
    ~H"""
    <div class="entry">
      <button type="button" class="icon-btn entry-theme" id="theme-toggle" phx-hook="Theme" aria-label="Switch between light and dark"><.icon name="moon" /></button>
      <main class="entry-main" id="main" tabindex="-1">
        <div class="entry-brand"><.mark /><span>Volley</span></div>
        <section class="card entry-card">
          <header>
            <h1>{@title}</h1>
            <p>{@lede}</p>
          </header>
          {render_slot(@inner_block)}
        </section>
        {render_slot(@under)}
      </main>
    </div>
    <.flash_group flash={@flash} />
    """
  end

  defp mark(assigns) do
    ~H"""
    <svg viewBox="0 0 32 32" width="28" height="28" aria-hidden="true"><rect width="32" height="32" rx="8" fill="#C6F432" /><path d="M8 10.5 14.5 22 24 9" fill="none" stroke="#0B0F14" stroke-width="3.2" stroke-linecap="round" stroke-linejoin="round" /></svg>
    """
  end
end
