defmodule Volley.TestHelpers do
  @moduledoc false
  alias Volley.{Audience, Campaigns, Repo}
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

  @doc "A list of `n` contacts with numbers +1415555 0100 upward."
  def list_with(n, name \\ "Test list", attrs \\ %{}) do
    {:ok, list} = Audience.create_list(%{name: name})

    contacts =
      for i <- 1..n//1 do
        {:ok, c} = Audience.create_contact(Map.merge(%{phone: "+1415555#{String.pad_leading(to_string(100 + i), 4, "0")}", first_name: "Person#{i}"}, attrs), list.id)
        c
      end

    {list, contacts}
  end

  def campaign(list, attrs \\ %{}) do
    {:ok, c} = Campaigns.create(Map.merge(%{name: "Test campaign", body: "Hi {{first_name|there}}", list_id: list.id, rate_per_second: 100, quiet_hours: false}, attrs))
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
