defmodule Volley.Events do
  @moduledoc """
  What open pages are told when something changes. Every topic belongs to one
  account, so a page hears only about its own.

  The topics are `"audience"`, `"campaigns"`, `"inbox"` and `"nav"`.
  """
  @topics ~w(audience campaigns inbox nav)

  def subscribe(scope, topics), do: Enum.each(List.wrap(topics), &(:ok = Phoenix.PubSub.subscribe(Volley.PubSub, topic(scope, &1))))

  @doc "Tells the pages of the account that `owner`, a scope or any stored row, belongs to."
  def broadcast(owner, topic, message), do: Phoenix.PubSub.broadcast(Volley.PubSub, topic(owner, topic), message)

  defp topic(%{account_id: id}, name) when is_integer(id) and name in @topics, do: "account:#{id}:#{name}"
end
