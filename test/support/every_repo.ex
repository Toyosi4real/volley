defmodule Volley.EveryRepo do
  @moduledoc """
  The repository as the tests look at it: from outside, across every
  account. The code under test uses `Volley.Repo`, which refuses that unless asked.
  """
  alias Volley.Repo
  @any [account_id: :any]

  def all(q), do: Repo.all(q, @any)
  def one(q), do: Repo.one(q, @any)
  def get(q, id), do: Repo.get(q, id, @any)
  def get_by(q, clauses), do: Repo.get_by(q, clauses, @any)
  def aggregate(q, what), do: Repo.aggregate(q, what, @any)
  def update_all(q, updates), do: Repo.update_all(q, updates, @any)
  def delete_all(q), do: Repo.delete_all(q, @any)
  defdelegate insert!(row), to: Repo
  defdelegate insert_all(table, rows), to: Repo
  defdelegate query!(sql, params \\ []), to: Repo
end
