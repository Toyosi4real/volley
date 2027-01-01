defmodule Volley.TestHelpers do
  @moduledoc false
  alias Volley.EveryRepo, as: Repo
  alias Volley.{Accounts, Audience, Campaigns}
  import Ecto.Query

  # Only a test that is failing anyway waits this long. A shorter limit fails
  # good tests on a machine that is busy with something else.
  @patience 45_000

  @doc "Waits until `fun` returns something truthy, and fails if it never does."
  def eventually(fun), do: wait(fun, System.monotonic_time(:millisecond) + @patience)

  defp wait(fun, deadline) do
    case fun.() do
      x when x in [nil, false] ->
        if System.monotonic_time(:millisecond) > deadline, do: ExUnit.Assertions.flunk("condition was not met in time")
        Process.sleep(15)
        wait(fun, deadline)

      value ->
        value
    end
  end

  @doc "The account the tests work in unless they say otherwise. It holds the server's carrier."
  def scope do
    case Process.get(:scope) do
      nil ->
        found = Accounts.get_by_email("owner@example.com") || Volley.Repo.insert!(%Accounts.Account{name: "My workspace", email: "owner@example.com", password_hash: Accounts.Password.hash(password()), carrier: "server"})
        scope = Accounts.Scope.for_account(found)
        Process.put(:scope, scope)
        scope

      scope ->
        scope
    end
  end

  @doc "Runs `fun` as if another account were the one the tests work in."
  def as(other, fun) do
    before = Process.put(:scope, other)
    result = fun.()
    if before, do: Process.put(:scope, before), else: Process.delete(:scope)
    result
  end

  @doc "A second business, which must never see or touch what the first one has."
  def other_scope(email \\ "other@example.com") do
    Accounts.Scope.for_account(Accounts.get_by_email(email) || Volley.Repo.insert!(%Accounts.Account{name: "Other business", email: email, password_hash: Accounts.Password.hash(password())}))
  end

  def password, do: "a long enough password"

  @doc "A list of `n` contacts with numbers +1415555 0100 upward."
  def list_with(n, name \\ "Test list", attrs \\ %{}) do
    {:ok, list} = Audience.create_list(scope(), %{name: name})

    contacts =
      for i <- 1..n//1 do
        {:ok, c} = Audience.create_contact(scope(), Map.merge(%{phone: "+1415555#{String.pad_leading(to_string(100 + i), 4, "0")}", first_name: "Person#{i}"}, attrs), list.id)
        c
      end

    {list, contacts}
  end

  def campaign(list, attrs \\ %{}) do
    {:ok, c} = Campaigns.create(scope(), Map.merge(%{name: "Test campaign", body: "Hi {{first_name|there}}", list_id: list.id, rate_per_second: 100, quiet_hours: false}, attrs))
    c
  end

  def statuses(campaign_id) do
    Repo.all(from m in Volley.Message, where: m.campaign_id == ^campaign_id and m.kind == "campaign", select: m.status) |> Enum.frequencies()
  end

  @doc "Stops campaign processes and lets in-flight sends finish before the test's database goes away."
  def quiesce do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(Volley.Campaigns.Supervisor), is_pid(pid) do
      try do
        GenServer.stop(pid, :normal, 15_000)
      catch
        :exit, _ -> :ok
      end
    end

    eventually(fn -> Task.Supervisor.children(Volley.TaskSupervisor) == [] end)
  end
end
