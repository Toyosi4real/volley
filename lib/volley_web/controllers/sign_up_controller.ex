defmodule VolleyWeb.SignUpController do
  @moduledoc "Making an account. Whoever does is signed in at once."
  use VolleyWeb, :controller
  alias Volley.Accounts
  alias Volley.Accounts.Limiter
  alias VolleyWeb.AccountAuth

  plug :put_view, html: VolleyWeb.EntryHTML

  def new(conn, _params), do: page(conn, %{}, %{})

  def create(conn, params) do
    attrs = if is_map(params["account"]), do: Map.take(params["account"], ~w(name email password)), else: %{}

    with :ok <- Limiter.take([{:sign_up, AccountAuth.address(conn)}]),
         {:ok, account} <- Accounts.sign_up(attrs) do
      AccountAuth.sign_in(conn, account)
    else
      {:wait, seconds} ->
        conn |> put_status(429) |> put_resp_header("retry-after", to_string(seconds)) |> page(attrs, %{}, "Too many accounts were tried from here. Try again in #{VolleyWeb.Format.counted(seconds, "second", "seconds")}.")

      {:error, changeset} ->
        conn |> put_status(422) |> page(attrs, errors(changeset))
    end
  end

  defp errors(changeset), do: changeset |> Ecto.Changeset.traverse_errors(&message/1) |> Map.new(fn {field, [first | _]} -> {field, first} end)

  # Something other than text in a field, which no browser sends from this form.
  defp message({_, [{:type, _} | _]}), do: "That could not be read."
  defp message({text, _}), do: text

  defp page(conn, attrs, errors, alert \\ nil) do
    kept = Map.new([:name, :email], fn key -> {key, with(v when is_binary(v) <- attrs[to_string(key)], do: v, else: (_ -> nil))} end)
    title = if errors != %{} or alert, do: "Error: create your account", else: "Create your account"
    render(conn, :sign_up, page_title: title, kept: kept, errors: errors, first_bad: Enum.find([:name, :email, :password], :name, &errors[&1]), alert: alert, unclaimed: Accounts.unclaimed?(), demo: show_demo?(conn))
  end

  defp show_demo?(conn), do: Volley.Demo.enabled?() and conn.assigns.current_scope == nil
end
