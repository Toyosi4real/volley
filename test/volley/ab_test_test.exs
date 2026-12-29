defmodule Volley.ABTestTest do
  use ExUnit.Case, async: true
  alias Volley.ABTest

  defp v(replies, base), do: %{"base" => base, "replies" => replies}

  test "group sizes: half the test share each, at least one person, never more than half the list" do
    assert ABTest.group_sizes(1000, 20) == {100, 800}
    assert ABTest.group_sizes(1480, 20) == {148, 1184}
    assert ABTest.group_sizes(101, 50) == {25, 51}
    assert ABTest.group_sizes(5, 5) == {1, 3}
    assert ABTest.group_sizes(4, 50) == {1, 2}
    assert ABTest.group_sizes(2, 50) == {1, 0}
    assert ABTest.group_sizes(1, 50) == {0, 1}
  end

  test "Fisher's exact test agrees with published values" do
    assert_in_delta ABTest.fisher(3, 4, 1, 4), 0.4857, 0.0001
    assert_in_delta ABTest.fisher(1, 10, 11, 14), 0.002759, 0.000001
    assert_in_delta ABTest.fisher(5, 50, 5, 50), 1.0, 1.0e-9
    assert ABTest.fisher(0, 10, 0, 10) == 1.0
    # the order of the groups does not matter
    assert_in_delta ABTest.fisher(22, 148, 9, 150), ABTest.fisher(9, 150, 22, 148), 1.0e-12
    # large groups stay within floating point
    assert ABTest.fisher(600, 10_000, 450, 10_000) < 0.0001
  end

  test "a winner is named only when chance is an unlikely explanation" do
    assert %{"outcome" => "winner", "winner" => "b", "p" => p} = ABTest.verdict(v(9, 150), v(24, 148))
    assert p < 0.05
    assert %{"outcome" => "winner", "winner" => "a"} = ABTest.verdict(v(24, 148), v(9, 150))
    # 6.0% against 7.4% on 150 people is well within chance
    assert %{"outcome" => "tie", "winner" => nil, "p" => p} = ABTest.verdict(v(9, 150), v(11, 148))
    assert p > 0.5
    assert %{"outcome" => "tie"} = ABTest.verdict(v(10, 100), v(10, 100))
    # twice the rate is still not a result on groups this small
    assert %{"outcome" => "tie"} = ABTest.verdict(v(3, 30), v(6, 30))
  end

  test "too little data is said to be too little, whichever way it leans" do
    assert %{"outcome" => "too_little", "short" => "replies", "winner" => nil} = ABTest.verdict(v(0, 150), v(4, 150))
    assert %{"outcome" => "too_little", "short" => "replies"} = ABTest.verdict(v(0, 40), v(0, 40))
    assert %{"outcome" => "too_little", "short" => "group"} = ABTest.verdict(v(8, 9), v(0, 200))
    assert %{"outcome" => "too_little", "short" => "group"} = ABTest.verdict(v(0, 0), v(0, 0))
  end

  test "the result is explained in words, with the numbers it rests on" do
    won = ABTest.verdict(v(9, 150), v(24, 148)) |> Map.put("picked_by", "rule")
    assert {"Variant B won.", why} = ABTest.explain(won, "b")
    assert why =~ "B drew replies from 16.2% (24 of 148) against 6.0% (9 of 150) for A."
    assert why =~ "by chance about 1 time in"
    assert why =~ "Variant B goes to everyone else."

    tie = ABTest.verdict(v(9, 150), v(11, 148)) |> Map.put("picked_by", "fallback")
    assert {"No clear winner.", why} = ABTest.explain(tie, "a")
    assert why =~ "A drew replies from 6.0% (9 of 150) and B from 7.4% (11 of 148)."
    assert why =~ "more often than not"
    assert why =~ "Variant A goes to everyone else, as the fallback you set."

    assert {"No clear winner.", why} = ABTest.explain(ABTest.verdict(v(10, 100), v(10, 100)))
    assert why =~ "Both variants drew replies at the same rate"
    assert why =~ "Nothing more is sent until you choose"

    few = ABTest.verdict(v(2, 150), v(1, 150)) |> Map.put("picked_by", "person")
    assert {"Too little data to pick a winner.", why} = ABTest.explain(few, "b")
    assert why =~ "Only 3 people replied across both variants (2 to A, 1 to B)."
    assert why =~ "You chose variant B for everyone else."

    assert {_, why} = ABTest.explain(ABTest.verdict(v(1, 3), v(0, 12)))
    assert why =~ "Only 3 of variant A's messages and 12 of variant B's got out without failing."

    early = %{"outcome" => "early", "a" => v(1, 20), "b" => v(4, 20), "picked_by" => "person"}
    assert {"You chose variant B before the wait ended.", why} = ABTest.explain(early, "b")
    assert why =~ "A had replies from 5.0% (1 of 20) and B from 20.0% (4 of 20)."
  end

  test "odds are worded for people" do
    assert ABTest.odds(0.0004) == "less than 1 time in 1,000"
    assert ABTest.odds(0.0125) == "about 1 time in 80"
    assert ABTest.odds(0.5) == "about half the time"
    assert ABTest.odds(0.9) == "more often than not"
  end
end
