defmodule Volley.Repo do
  use Ecto.Repo,
    otp_app: :volley,
    adapter: Ecto.Adapters.SQLite3

  require Ecto.Query

  # Tables whose rows each belong to one account.
  @owned ~w(contacts lists campaigns messages settings suppressions)

  def owned_tables, do: @owned

  @doc """
  Keeps accounts apart. Every read, update and delete of a table in
  `owned_tables/0` has to say whose rows it means with `account_id:`, and is
  then limited to them here. One that does not say raises, so a forgotten
  scope is a crash in the tests and not a leak. Work that is rightly about
  every account, such as the scheduler looking for what is due, says
  `account_id: :any`.

  New rows are checked by triggers in the database itself; see the
  `AddAccounts` migration.
  """
  @impl true
  def prepare_query(operation, query, opts) do
    case {root(query), opts[:account_id]} do
      {:unowned, _} -> {query, opts}
      {_, :any} -> {query, opts}
      # The unary plus keeps SQLite from answering with the index on the account
      # alone, which for messages can be far longer than a campaign's or a contact's.
      {"messages", id} when is_integer(id) -> {Ecto.Query.from(x in query, where: fragment("+? = ?", x.account_id, ^id)), opts}
      {_, id} when is_integer(id) -> {Ecto.Query.from(x in query, where: field(x, :account_id) == ^id), opts}
      {table, _} -> raise ArgumentError, "a query on #{inspect(table)} (#{operation}) does not say whose rows it means; give it account_id:"
    end
  end

  defp root(%Ecto.Query{from: %{source: {table, _}}}) when is_binary(table), do: if(table in @owned, do: table, else: :unowned)
  defp root(%Ecto.Query{}), do: "a subquery"
end
