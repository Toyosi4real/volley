defmodule VolleyWeb.AccountAuth do
  @moduledoc """
  Signing browsers in and out, and keeping everyone else away from pages that
  need an account. Laid out as `mix phx.gen.auth` does it, with one cookie
  instead of two, and only a hash of its token stored.
  """
  use VolleyWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Volley.Accounts
  alias Volley.Accounts.Scope

  # An open page asks this often whether its session still stands. Signing out closes pages at
  # once; this is for a session that runs out, or is ended by `mix volley.account`.
  @recheck_ms 60_000

  @doc "Signs in with a new session in place of any old one, and goes where the person was heading."
  def sign_in(conn, account) do
    return_to = get_session(conn, :return_to)
    conn |> end_current_session() |> put_token(Accounts.create_session(account)) |> redirect(to: return_to || ~p"/")
  end

  def sign_out(conn), do: conn |> end_current_session() |> redirect(to: ~p"/sign-in")

  # The whole session is thrown away, so nothing set before signing in can be carried over it.
  defp end_current_session(conn) do
    if token = get_session(conn, :account_token), do: token |> Accounts.delete_session() |> disconnect()
    delete_csrf_token()
    conn |> configure_session(renew: true) |> clear_session()
  end

  defp put_token(conn, token) do
    conn |> put_session(:account_token, token) |> put_session(:live_socket_id, socket_id(Accounts.token_hash(token)))
  end

  @doc "Closes the open pages of sessions that have ended, by the hashes of their tokens."
  def disconnect(hashes), do: Enum.each(hashes, &VolleyWeb.Endpoint.broadcast(socket_id(&1), "disconnect", %{}))

  defp socket_id(hash), do: "account_session:" <> Base.url_encode64(hash, padding: false)

  # ---- plugs ----

  def fetch_current_scope(conn, _opts) do
    token = get_session(conn, :account_token)
    account = Accounts.account_by_token(token)
    # Writing the session again sends the cookie again, with its full life ahead of it.
    conn = if account && Accounts.renew_session(token), do: put_token(conn, token), else: conn
    assign(conn, :current_scope, Scope.for_account(account))
  end

  def require_account(%{assigns: %{current_scope: %Scope{}}} = conn, _opts), do: conn

  def require_account(conn, _opts) do
    path = current_path(conn)
    conn = if conn.method == "GET" and not String.starts_with?(path, "//"), do: put_session(conn, :return_to, path), else: conn
    conn |> redirect(to: front_door()) |> halt()
  end

  @doc "Someone in the demo may still sign up or sign in; anyone else signed in has no business there."
  def redirect_if_signed_in(%{assigns: %{current_scope: %Scope{account: %{kind: "owner"}}}} = conn, _opts), do: conn |> redirect(to: ~p"/") |> halt()
  def redirect_if_signed_in(conn, _opts), do: conn

  # Where nobody has an account yet, there is nothing to sign in to.
  defp front_door, do: if(Accounts.anyone?() or Volley.Demo.enabled?(), do: ~p"/sign-in", else: ~p"/sign-up")

  # ---- live pages ----

  def on_mount(:require_account, _params, session, socket) do
    hash = session["account_token"] && Accounts.token_hash(session["account_token"])
    socket = Phoenix.Component.assign_new(socket, :current_scope, fn -> Scope.for_account(hash && Accounts.account_by_token_hash(hash)) end)

    if socket.assigns.current_scope do
      if Phoenix.LiveView.connected?(socket), do: Process.send_after(self(), :recheck_session, @recheck_ms)
      # Only the hash is kept, so a crash report of a page cannot sign anyone in.
      {:cont, socket |> Phoenix.Component.assign(:session_hash, hash) |> Phoenix.LiveView.attach_hook(:session, :handle_info, &recheck/2)}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: front_door())}
    end
  end

  defp recheck(:recheck_session, socket) do
    if Accounts.account_by_token_hash(socket.assigns.session_hash) do
      Process.send_after(self(), :recheck_session, @recheck_ms)
      {:halt, socket}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/sign-in")}
    end
  end

  defp recheck(_, socket), do: {:cont, socket}

  # ---- where a request comes from ----

  @doc """
  The address to count tries against. Behind a proxy every request comes from
  the proxy, which adds the real address at the end of `x-forwarded-for`;
  anything before that is whatever the caller claims. The header is believed
  only when the request comes from this machine or a private network, where a
  proxy would be.
  """
  def address(conn) do
    forwarded = conn |> get_req_header("x-forwarded-for") |> Enum.join(",") |> String.split(",") |> List.last() |> String.trim()

    with true <- private?(conn.remote_ip), {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(forwarded)) do
      to_text(ip)
    else
      _ -> to_text(conn.remote_ip)
    end
  end

  # An IPv6 customer is usually given a whole /64, so that is what counts as one address.
  defp to_text({0, 0, 0, 0, 0, 0xFFFF, a, b}), do: to_text({div(a, 256), rem(a, 256), div(b, 256), rem(b, 256)})
  defp to_text({a, b, c, d, _, _, _, _}), do: to_text({a, b, c, d, 0, 0, 0, 0}, :net)
  defp to_text(ip), do: ip |> :inet.ntoa() |> to_string()
  defp to_text(ip, :net), do: "#{ip |> :inet.ntoa() |> to_string()}/64"

  defp private?({127, _, _, _}), do: true
  defp private?({10, _, _, _}), do: true
  defp private?({192, 168, _, _}), do: true
  defp private?({172, b, _, _}) when b in 16..31, do: true
  defp private?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp private?({0, 0, 0, 0, 0, 0xFFFF, a, b}), do: private?({div(a, 256), rem(a, 256), div(b, 256), rem(b, 256)})
  defp private?({a, _, _, _, _, _, _, _}) when a in 0xFC00..0xFDFF, do: true
  defp private?(_), do: false
end
