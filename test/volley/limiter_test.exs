defmodule Volley.LimiterTest do
  use ExUnit.Case, async: false
  alias Volley.Accounts.Limiter

  setup do
    Limiter.reset()
    on_exit(&Limiter.reset/0)
  end

  defp tries(keys, n, now), do: for(_ <- 1..n, do: Limiter.take(keys, now))

  test "a few tries are free, then each waits twice as long as the one before, up to a limit" do
    key = [{:pair, "a@example.com", "1.1.1.1"}]
    assert tries(key, 5, 1000) |> Enum.all?(&(&1 == :ok))
    assert Limiter.take(key, 1000) == {:wait, 5}
    assert Limiter.take(key, 1003) == {:wait, 2}

    {waits, _} =
      Enum.map_reduce(1..9, 1005, fn _, now ->
        assert Limiter.take(key, now) == :ok
        {:wait, seconds} = Limiter.take(key, now)
        {seconds, now + seconds}
      end)

    assert waits == [10, 20, 40, 80, 160, 300, 300, 300, 300]
  end

  test "being turned away is not counted, so knocking does not keep the door shut" do
    key = [{:pair, "a@example.com", "1.1.1.1"}]
    tries(key, 5, 1000)
    assert tries(key, 50, 1001) |> Enum.uniq() == [{:wait, 4}]
    assert Limiter.take(key, 1005) == :ok
  end

  test "one address cannot make the owner of an email wait for long" do
    attacker = [{:pair, "a@example.com", "6.6.6.6"}, {:email, "a@example.com"}]
    owner = [{:pair, "a@example.com", "1.1.1.1"}, {:email, "a@example.com"}]

    # Two hours of trying as soon as each wait is over.
    Enum.reduce_while(Stream.cycle([0]), 1000, fn _, now ->
      if now > 8200, do: {:halt, now}, else: {:cont, case(Limiter.take(attacker, now), do: (:ok -> now; {:wait, s} -> now + s))}
    end)

    case Limiter.take(owner, 8200) do
      :ok -> :ok
      {:wait, seconds} -> assert seconds <= 30
    end
  end

  test "success clears what is the person's own and gives back one try elsewhere" do
    pair = {:pair, "a@example.com", "1.1.1.1"}
    email = {:email, "a@example.com"}
    tries([pair, email], 5, 1000)
    Limiter.succeeded([pair], [email])
    assert tries([pair], 5, 1000) |> Enum.all?(&(&1 == :ok))
    assert tries([email], 16, 1000) |> Enum.all?(&(&1 == :ok))
    assert {:wait, _} = Limiter.take([email], 1000)
  end

  test "a quarter of an hour without a try starts afresh" do
    key = [{:account, 1}]
    tries(key, 5, 1000)
    assert {:wait, _} = Limiter.take(key, 1001)
    assert tries(key, 5, 1900) |> Enum.all?(&(&1 == :ok))
  end

  test "the real clock, which may be far below zero, counts like any other" do
    for now <- [-576_460_751, 0, System.monotonic_time(:second)] do
      Limiter.reset()
      key = [{:pair, "a@example.com", "1.1.1.1"}]
      assert tries(key, 5, now) |> Enum.all?(&(&1 == :ok))
      assert Limiter.take(key, now) == {:wait, 5}
      Limiter.succeeded([], key)
      assert Limiter.take(key, now) == :ok
    end

    Limiter.reset()
    assert Limiter.take([{:account, 1}]) == :ok
  end

  test "many tries at the same moment are counted one by one" do
    key = [{:pair, "a@example.com", "1.1.1.1"}]
    answers = 1..40 |> Enum.map(fn _ -> Task.async(fn -> Limiter.take(key, 1000) end) end) |> Task.await_many()
    assert Enum.count(answers, &(&1 == :ok)) == 5
  end
end
