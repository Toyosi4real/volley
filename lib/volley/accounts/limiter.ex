defmodule Volley.Accounts.Limiter do
  @moduledoc """
  Slows down guessing. Each try is counted against one or more keys; once a
  key has used up its free tries, every further one has to wait, twice as
  long each time up to a limit. A key that has been quiet for a quarter of an
  hour starts afresh.

  A try is counted when it starts and given back if it succeeds, so many at
  the same moment cannot slip through together. A try that is turned away is
  not counted, so hammering on a closed door does not keep it closed for
  the person whose door it is.

  The counts are in memory: a restart forgets them.
  """
  use GenServer

  @quiet 15 * 60

  # {free tries, first wait, longest wait}, in seconds
  @rules %{
    # One address trying one email: where nearly all guessing is stopped.
    pair: {5, 5, 300},
    # One email from anywhere. The wait stays short, because the owner is made to wait too.
    email: {20, 2, 30},
    # One address trying many emails. An office may share one, so this is short as well.
    address: {30, 2, 60},
    sign_up: {10, 5, 60},
    # The password asked for again on the account page.
    account: {5, 5, 300}
  }

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Counts a try against every key, or says how many seconds to wait: `:ok` or `{:wait, seconds}`."
  def take(keys, now \\ now()), do: GenServer.call(__MODULE__, {:take, keys, now})

  @doc "The try succeeded: `cleared` keys start afresh, and `returned` ones get that one try back."
  def succeeded(cleared, returned \\ []), do: GenServer.call(__MODULE__, {:succeeded, cleared, returned})

  def reset, do: GenServer.call(__MODULE__, :reset)

  @impl true
  def init(_) do
    Process.send_after(self(), :tidy, @quiet * 1000)
    {:ok, %{}}
  end

  @impl true
  def handle_call({:take, keys, now}, _from, seen) do
    entries = Map.new(keys, &{&1, current(seen[&1], now)})

    case entries |> Enum.map(fn {_, e} -> e.until - now end) |> Enum.max() do
      wait when wait > 0 -> {:reply, {:wait, wait}, seen}
      _ -> {:reply, :ok, Map.merge(seen, Map.new(entries, fn {key, e} -> {key, count(key, e, now)} end))}
    end
  end

  def handle_call({:succeeded, cleared, returned}, _from, seen) do
    seen = Map.drop(seen, cleared)
    {:reply, :ok, Enum.reduce(returned, seen, fn key, seen -> if seen[key], do: update_in(seen[key], &%{&1 | tries: max(&1.tries - 1, 0), until: &1.last}), else: seen end)}
  end

  def handle_call(:reset, _from, _), do: {:reply, :ok, %{}}

  @impl true
  def handle_info(:tidy, seen) do
    Process.send_after(self(), :tidy, @quiet * 1000)
    now = now()
    {:noreply, Map.reject(seen, fn {_, e} -> now - e.last >= @quiet end)}
  end

  defp current(nil, now), do: %{tries: 0, last: now, until: now}
  defp current(e, now), do: if(now - e.last >= @quiet, do: current(nil, now), else: e)

  defp count(key, e, now) do
    {free, first, longest} = Map.fetch!(@rules, elem(key, 0))
    tries = e.tries + 1
    wait = if tries < free, do: 0, else: min(longest, first * Integer.pow(2, min(tries - free, 20)))
    %{tries: tries, last: now, until: now + wait}
  end

  # Seconds on a clock nobody can set back. It starts anywhere, often below zero, so only differences mean anything.
  defp now, do: System.monotonic_time(:second)
end
