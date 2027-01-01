defmodule VolleyWeb.SignInController do
  @moduledoc "Signing in and out, and the button that opens the demo."
  use VolleyWeb, :controller
  alias Volley.Accounts
  alias VolleyWeb.AccountAuth

  plug :put_view, html: VolleyWeb.EntryHTML

  def new(conn, _params), do: page(conn, nil, nil)

  def create(conn, %{"email" => email, "password" => password}) when is_binary(email) and is_binary(password) do
    case Accounts.authenticate(email, password, AccountAuth.address(conn)) do
      {:ok, account} ->
        AccountAuth.sign_in(conn, account)

      {:error, :no_match} ->
        conn |> put_status(401) |> page(email, "That email and password do not match an account.")

      {:wait, seconds} ->
        conn |> put_status(429) |> put_resp_header("retry-after", to_string(seconds)) |> page(email, "Too many tries. Try again in #{VolleyWeb.Format.counted(seconds, "second", "seconds")}.")
    end
  end

  def create(conn, _), do: conn |> put_status(401) |> page(nil, "Enter your email and password.")

  def demo(conn, _params) do
    if Volley.Demo.enabled?(), do: AccountAuth.sign_in(conn, Accounts.demo_account()), else: redirect(conn, to: ~p"/sign-in")
  end

  def delete(conn, _params), do: AccountAuth.sign_out(conn)

  def delete_all(conn, _params) do
    # The demo is shared: nobody in it may sign the others out.
    if conn.assigns.current_scope.account.kind == "owner", do: conn.assigns.current_scope |> Accounts.delete_all_sessions() |> AccountAuth.disconnect()
    AccountAuth.sign_out(conn)
  end

  defp page(conn, email, alert) do
    render(conn, :sign_in, page_title: if(alert, do: "Error: sign in", else: "Sign in"), email: email, alert: alert, demo: Volley.Demo.enabled?() and conn.assigns.current_scope == nil)
  end
end
