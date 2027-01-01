defmodule Volley.Accounts.Scope do
  @moduledoc """
  Whose data is being worked with. Every function that finds stored data by
  an id, a number or a search takes a scope first, and sees only that
  account's rows. Background work, which has no signed-in person, makes one
  from the `account_id` of the row it is working on.
  """
  alias Volley.Accounts.Account

  @enforce_keys [:account_id]
  defstruct [:account_id, :account]

  def for_account(%Account{id: id} = account), do: %__MODULE__{account_id: id, account: account}
  def for_account(nil), do: nil

  def for_id(id) when is_integer(id), do: %__MODULE__{account_id: id}

  @doc "The scope a stored contact, campaign or message belongs to."
  def of(%{account_id: id}) when is_integer(id), do: for_id(id)

  @doc "The option that limits a query to the account of a scope or of a stored row: `Repo.all(query, mine(scope))`."
  def mine(%{account_id: id}) when is_integer(id), do: [account_id: id]
end
