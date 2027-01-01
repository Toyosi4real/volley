defmodule VolleyWeb.AccountLive do
  @moduledoc "The account's own page: its name, its password, its sessions, and deleting it."
  use VolleyWeb, :live_view
  alias Volley.Accounts
  alias VolleyWeb.AccountAuth

  def mount(_params, _session, socket) do
    account = socket.assigns.current_scope.account
    {:ok, assign(socket, page_title: "Account", account: account, name: socket.assigns.workspace, name_error: nil, errors: %{}, password_form: 0, ask: false, delete_error: nil)}
  end

  def handle_event("name", %{"name" => name}, socket) when is_binary(name) do
    if socket.assigns.account.kind == "demo" do
      {:noreply, socket}
    else
      case Accounts.rename(socket.assigns.current_scope, name) do
        {:ok, account} -> {:noreply, socket |> assign(name: account.name, workspace: account.name, name_error: nil) |> put_flash(:info, "Name saved.")}
        {:error, changeset} -> {:noreply, socket |> assign(name: name, name_error: first_error(changeset, :name)) |> focus("account-name")}
      end
    end
  end

  def handle_event("password", %{"current_password" => current, "new_password" => new}, socket) when is_binary(current) and is_binary(new) do
    case Accounts.change_password(socket.assigns.current_scope, current, new, socket.assigns.session_hash) do
      {:ok, ended} ->
        AccountAuth.disconnect(ended)
        # A new id draws the form again, empty.
        {:noreply, socket |> assign(errors: %{}, password_form: socket.assigns.password_form + 1) |> put_flash(:info, "Password changed. Every other browser was signed out.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, socket |> assign(errors: %{new: first_error(changeset, :password)}) |> focus("new-password")}

      refused ->
        {:noreply, socket |> assign(errors: %{current: refusal(refused)}) |> focus("current-password")}
    end
  end

  def handle_event("ask-delete", _, socket), do: {:noreply, assign(socket, ask: true, delete_error: nil)}
  def handle_event("dismiss", _, socket), do: {:noreply, assign(socket, ask: false, delete_error: nil)}

  def handle_event("delete", %{"password" => password}, socket) when is_binary(password) do
    case Accounts.delete(socket.assigns.current_scope, password) do
      {:ok, ended} ->
        # This page's own session is among them, and is left to the redirect.
        AccountAuth.disconnect(ended -- [socket.assigns.session_hash])
        {:noreply, socket |> put_flash(:info, "Your account and everything in it has been deleted.") |> redirect(to: ~p"/sign-in")}

      refused ->
        {:noreply, socket |> assign(delete_error: refusal(refused)) |> focus("delete-password")}
    end
  end

  defp focus(socket, id), do: push_event(socket, "focus", %{id: id})

  defp refusal({:wait, seconds}), do: "Too many tries. Try again in #{counted(seconds, "second", "seconds")}."
  defp refusal({:error, :no_match}), do: "That is not your current password."
  defp refusal({:error, :no_password}), do: "This account has no password."

  defp first_error(changeset, field), do: changeset.errors |> Keyword.get(field, {"That could not be saved.", []}) |> elem(0)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} active={:account} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head">
        <div>
          <h1>Account</h1>
          <p>{if @account.kind == "demo", do: "You are looking around the demo.", else: "Signed in as #{@account.email}"}</p>
        </div>
      </header>

      <div :if={@account.kind == "demo"} class="account">
        <section class="card pad" id="demo-note">
          <h2>This is the demo account</h2>
          <p class="lede">Everyone who opens the demo on this server shares it and sees what the others change, so keep real contacts out of it. Nothing it sends leaves the server.</p>
          <div class="actions">
            <.link href={~p"/sign-up"} class="btn primary">Create your own account</.link>
            <.sign_out />
          </div>
        </section>
      </div>

      <div :if={@account.kind != "demo"} class="account">
        <section class="card pad">
          <h2>Name</h2>
          <form id="name-form" phx-submit="name" class="form" novalidate>
            <.account_field id="account-name" name="name" label="Business name" value={@name} error={@name_error} autocomplete="organization" maxlength="60" required />
            <button type="submit" class="btn">Save name</button>
          </form>
        </section>

        <section class="card pad">
          <h2>Password</h2>
          <p class="lede">Changing it signs out every other browser.</p>
          <form id={"password-form-#{@password_form}"} phx-submit="password" class="form" novalidate>
            <input type="text" name="username" value={@account.email} autocomplete="username" readonly hidden />
            <.account_field id="current-password" name="current_password" type="password" label="Current password" error={@errors[:current]} autocomplete="current-password" required />
            <.account_field id="new-password" name="new_password" type="password" label="New password" error={@errors[:new]} hint="At least 10 characters." autocomplete="new-password" required />
            <button type="submit" class="btn" phx-disable-with="Changing…">Change password</button>
          </form>
        </section>

        <section class="card pad">
          <h2>Sign out</h2>
          <p class="lede">A browser stays signed in for {Accounts.session_days()} days after it was last used.</p>
          <div class="actions">
            <.sign_out />
            <.form for={%{}} action={~p"/sign-out/everywhere"} method="delete" id="sign-out-everywhere"><button type="submit" class="btn">Sign out everywhere</button></.form>
          </div>
        </section>

        <section class="card pad">
          <h2>Delete account</h2>
          <p class="lede">Removes the account and everything in it: contacts, lists, campaigns, conversations, settings and the record of who opted out. A campaign that is sending stops.</p>
          <div class="actions"><button type="button" class="btn danger" phx-click="ask-delete"><.icon name="trash" />Delete account</button></div>
        </section>
      </div>

      <.modal :if={@ask} id="ask" title={"Delete #{@workspace}?"} on_close={JS.push("dismiss")}>
        <p>Everything in this account is deleted for good, for everyone who uses it. Download your contacts first if you need them: the list of people who opted out goes too, and you still may not text them.</p>
        <form id="delete-form" phx-submit="delete" class="form" novalidate>
          <input type="text" name="username" value={@account.email} autocomplete="username" readonly hidden />
          <.account_field id="delete-password" name="password" type="password" label="Your password" error={@delete_error} autocomplete="current-password" required />
        </form>
        <:footer><button type="button" class="btn" phx-click="dismiss">Keep it</button><button type="submit" form="delete-form" class="btn danger solid" phx-disable-with="Deleting…">Delete everything</button></:footer>
      </.modal>
    </Layouts.app>
    """
  end

  defp sign_out(assigns) do
    ~H"""
    <.form for={%{}} action={~p"/sign-out"} method="delete" id="sign-out"><button type="submit" class="btn"><.icon name="exit" />Sign out</button></.form>
    """
  end
end
