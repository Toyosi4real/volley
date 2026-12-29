defmodule Volley.ABTest do
  @moduledoc """
  The arithmetic of an A/B test: how big the two test groups are, and whether
  the replies they drew show a real difference or only chance.

  A variant's reply rate is the people who wrote back with anything other
  than an opt-out, out of the messages that went out and did not fail. Two
  rates are compared with Fisher's exact test, which stays honest with the
  small counts text campaigns produce. A winner is named only when a gap that
  wide would turn up by chance less than one time in twenty; otherwise the
  result is reported as a tie, or as too little data, and nothing is decided
  by noise.
  """

  @min_group 10
  @min_replies 5
  @alpha 0.05

  def min_group, do: @min_group
  def min_replies, do: @min_replies

  @doc "People in each test group and people left waiting, for a list of `eligible` and a test share in percent."
  def group_sizes(eligible, percent) when eligible >= 2 do
    each = (eligible * percent / 200) |> round() |> max(1) |> min(div(eligible, 2))
    {each, eligible - 2 * each}
  end

  def group_sizes(eligible, _percent), do: {0, eligible}

  @doc "Replies as a share of the messages that got out, from 0.0 to 1.0."
  def rate(%{"base" => base, "replies" => replies}) when base > 0, do: replies / base
  def rate(_), do: 0.0

  @doc """
  Compares two variants' figures (`%{"base" => sent and not failed, "replies" => n}`).
  The outcome is `"winner"` with the winning variant, `"tie"`, or `"too_little"`.
  """
  def verdict(%{"base" => na, "replies" => ra} = a, %{"base" => nb, "replies" => rb} = b) do
    base = %{"a" => a, "b" => b, "winner" => nil, "p" => nil}

    cond do
      na < @min_group or nb < @min_group ->
        Map.merge(base, %{"outcome" => "too_little", "short" => "group"})

      ra + rb < @min_replies ->
        Map.merge(base, %{"outcome" => "too_little", "short" => "replies"})

      true ->
        p = fisher(ra, na, rb, nb)

        cond do
          p < @alpha and ra / na > rb / nb -> Map.merge(base, %{"outcome" => "winner", "winner" => "a", "p" => p})
          p < @alpha -> Map.merge(base, %{"outcome" => "winner", "winner" => "b", "p" => p})
          true -> Map.merge(base, %{"outcome" => "tie", "p" => p})
        end
    end
  end

  @doc """
  Fisher's exact test, two-sided: the chance of a split at least as lopsided
  as `ra` of `na` against `rb` of `nb` if both groups reply at the same rate.
  """
  def fisher(ra, na, rb, nb) when ra <= na and rb <= nb do
    total = na + nb
    replies = ra + rb
    logs = log_factorials(total)
    lf = fn n -> elem(logs, n) end
    choose = fn n, k -> lf.(n) - lf.(k) - lf.(n - k) end
    all = choose.(total, replies)
    prob = fn x -> :math.exp(choose.(na, x) + choose.(nb, replies - x) - all) end
    seen = prob.(ra)

    max(0, replies - nb)..min(na, replies)
    |> Enum.map(prob)
    |> Enum.filter(&(&1 <= seen * (1 + 1.0e-7)))
    |> Enum.sum()
    |> min(1.0)
  end

  defp log_factorials(n) do
    {list, _} = Enum.map_reduce(0..n, 0.0, fn i, acc -> acc = if(i < 2, do: 0.0, else: acc + :math.log(i)); {acc, acc} end)
    List.to_tuple(list)
  end

  @doc "How often chance alone produces a gap this wide, in words."
  def odds(p) when p < 0.001, do: "less than 1 time in 1,000"
  def odds(p) when p <= 0.34, do: "about 1 time in #{round(1 / p)}"
  def odds(p) when p < 0.6, do: "about half the time"
  def odds(_), do: "more often than not"

  @doc """
  The result in plain words: `{headline, explanation}`. `result` is what
  `verdict/2` returned, as stored with the campaign, plus `"picked_by"`:
  `"rule"` (a clear winner), `"fallback"` (no clear winner, variant A sent),
  `"person"`, or nothing while a person has yet to choose.
  """
  def explain(%{"outcome" => outcome} = result, sent_variant \\ nil) do
    a = result["a"]
    b = result["b"]
    by = result["picked_by"]

    {headline, why} =
      case outcome do
        "winner" ->
          {w, l} = if result["winner"] == "a", do: {{"A", a}, {"B", b}}, else: {{"B", b}, {"A", a}}

          {"Variant #{elem(w, 0)} won.",
           "#{elem(w, 0)} drew replies from #{share(elem(w, 1))} against #{share(elem(l, 1))} for #{elem(l, 0)}. If the two messages were equally good, a gap this wide would turn up by chance #{odds(result["p"])}, so it is unlikely to be luck."}

        "tie" ->
          {"No clear winner.",
           if(a["replies"] * b["base"] == b["replies"] * a["base"],
             do: "Both variants drew replies at the same rate: #{share(a)} for A and #{share(b)} for B.",
             else: "A drew replies from #{share(a)} and B from #{share(b)}. A gap this small turns up by chance #{odds(result["p"])} even when two messages are equally good, so the test cannot tell them apart."
           )}

        "too_little" ->
          {"Too little data to pick a winner.",
           if(result["short"] == "group",
             do: "Only #{a["base"]} of variant A's messages and #{b["base"]} of variant B's got out without failing. Each needs at least #{@min_group} before a reply rate means anything.",
             else: few_replies(a["replies"], b["replies"])
           )}

        "early" ->
          {"You chose variant #{label(sent_variant)} before the wait ended.", "At that point A had replies from #{share(a)} and B from #{share(b)}."}
      end

    then_what =
      case {by, outcome} do
        {_, "early"} -> "Variant #{label(sent_variant)} goes to everyone else."
        {"rule", _} -> "Variant #{label(sent_variant)} goes to everyone else."
        {"fallback", _} -> "Variant A goes to everyone else, as the fallback you set."
        {"person", _} -> "You chose variant #{label(sent_variant)} for everyone else."
        _ -> "Nothing more is sent until you choose which variant everyone else gets."
      end

    {headline, why <> " " <> then_what}
  end

  defp few_replies(0, 0), do: "Nobody replied to either variant, so there is nothing to compare."
  defp few_replies(ra, rb), do: "Only #{people(ra + rb)} replied across both variants (#{ra} to A, #{rb} to B). With fewer than #{@min_replies} replies, any difference is noise."

  @doc "A variant's reply rate with its counts: `14.9% (22 of 148)`."
  def share(%{"base" => base, "replies" => replies} = v), do: "#{percent(rate(v))} (#{replies} of #{base})"

  def percent(rate), do: :erlang.float_to_binary(rate * 100, decimals: 1) <> "%"

  defp label(variant), do: String.upcase(variant || "a")
  defp people(1), do: "1 person"
  defp people(n), do: "#{n} people"
end
