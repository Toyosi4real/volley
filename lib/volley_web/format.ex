defmodule VolleyWeb.Format do
  @moduledoc "How numbers, money and times are written on screen."

  def num(nil), do: "0"
  def num(n) when is_integer(n), do: n |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, ",")

  @doc "A number with the word for what is counted: `1 person`, `1,480 people`."
  def counted(n, one, many), do: "#{num(n)} #{if n == 1, do: one, else: many}"

  @doc "Millionths of a dollar as dollars: 8300 is $0.0083, 12_450_000 is $12.45."
  def money(micros) when is_integer(micros) do
    cond do
      micros == 0 -> "$0.00"
      micros < 10_000 -> "$" <> decimal(micros / 1_000_000, 4, 6)
      true ->
        cents = round(micros / 10_000)
        "$" <> num(div(cents, 100)) <> "." <> String.pad_leading(to_string(rem(cents, 100)), 2, "0")
    end
  end

  @doc "A number with at least `least` decimals, and more, up to `most`, only if it has them: 0.795 is `0.795`, 0.8 is `0.80`."
  def decimal(n, least, most) do
    [whole, digits] = n |> :erlang.float_to_binary(decimals: most) |> String.split(".")
    whole <> "." <> (digits |> String.trim_trailing("0") |> String.pad_trailing(least, "0"))
  end

  def pct(_, 0), do: "–"
  def pct(part, whole), do: :erlang.float_to_binary(part * 100 / whole, decimals: 1) <> "%"

  def ratio(_, 0), do: 0.0
  def ratio(part, whole), do: min(100.0, part * 100 / whole)

  def ago(nil), do: ""

  def ago(%DateTime{} = t) do
    s = DateTime.diff(DateTime.utc_now(), t)

    cond do
      s < 0 -> "in " <> span(-s)
      s < 45 -> "just now"
      true -> span(s) <> " ago"
    end
  end

  defp span(s) when s < 90, do: "1 min"
  defp span(s) when s < 3600, do: "#{div(s, 60)} min"
  defp span(s) when s < 7200, do: "1 hour"
  defp span(s) when s < 86_400, do: "#{div(s, 3600)} hours"
  defp span(s) when s < 172_800, do: "1 day"
  defp span(s), do: "#{div(s, 86_400)} days"

  @doc "A time in the workspace's zone: `Dec 26, 3:04 pm`, with the year when it is more than half a year off."
  def at(t, zone, now \\ DateTime.utc_now())
  def at(nil, _zone, _now), do: "–"
  def at(%DateTime{} = t, zone, now), do: "#{date(t, zone, now)}, #{t |> local(zone) |> clock()}"

  defp date(t, zone, now) do
    local = local(t, zone)
    "#{Calendar.strftime(local, "%b")} #{local.day}#{if abs(DateTime.diff(now, t, :day)) > 180, do: ", #{local.year}"}"
  end

  def clock(%DateTime{} = t, zone), do: t |> local(zone) |> clock()

  defp clock(local) do
    h = case rem(local.hour, 12) do 0 -> 12; x -> x end
    "#{h}:#{String.pad_leading(to_string(local.minute), 2, "0")} #{if local.hour < 12, do: "am", else: "pm"}"
  end

  def day(%DateTime{} = t, zone) do
    local = local(t, zone)
    today = DateTime.utc_now() |> local(zone) |> DateTime.to_date()

    case Date.diff(today, DateTime.to_date(local)) do
      0 -> "Today"
      1 -> "Yesterday"
      _ -> "#{Calendar.strftime(local, "%A")}, #{date(t, zone, DateTime.utc_now())}"
    end
  end

  def local(%DateTime{} = t, zone) do
    case DateTime.shift_zone(t, zone, Tz.TimeZoneDatabase) do
      {:ok, l} -> l
      _ -> t
    end
  end

  def duration(nil, _), do: "–"
  def duration(_, nil), do: "–"

  def duration(from, to) do
    s = max(DateTime.diff(to, from), 0)

    cond do
      s < 60 -> "#{s} s"
      s < 3600 -> units(div(s, 60), "min", rem(s, 60), "s")
      true -> units(div(s, 3600), "h", div(rem(s, 3600), 60), "min")
    end
  end

  # "3 min", not "3 min 0 s".
  defp units(big, unit, 0, _), do: "#{big} #{unit}"
  defp units(big, unit, small, small_unit), do: "#{big} #{unit} #{small} #{small_unit}"

  @doc "A length of time set in minutes, in the largest unit that fits: `45 minutes`, `2 hours`, `1 day`."
  def wait(minutes) when rem(minutes, 1440) == 0, do: counted(div(minutes, 1440), "day", "days")
  def wait(minutes) when rem(minutes, 60) == 0, do: counted(div(minutes, 60), "hour", "hours")
  def wait(minutes), do: counted(minutes, "minute", "minutes")

  @doc "Roughly how long something takes, from seconds: `about 50 seconds`, `about 2.5 hours`."
  def about(s) when s < 60, do: "about #{counted(max(s, 1), "second", "seconds")}"
  # Up to 59 minutes: the last minute of the hour is an hour, not "60 minutes".
  def about(s) when s <= 3540, do: "about #{counted(ceil(s / 60), "minute", "minutes")}"

  def about(s) do
    s = max(s, 3600)

    case Float.round(s / 3600, 1) do
      1.0 -> "about 1 hour"
      h -> "about #{if h == trunc(h), do: trunc(h), else: h} hours"
    end
  end

  @doc "How many parts people's messages take, from a forecast: `1`, or `1 for 994 people, 2 for 2`."
  def parts_each(%{parts: []}), do: "–"
  def parts_each(%{parts: [{parts, _}]}), do: to_string(parts)
  def parts_each(%{parts: [{parts, n} | rest]}), do: Enum.join(["#{parts} for #{counted(n, "person", "people")}" | Enum.map(rest, fn {p, n} -> "#{p} for #{num(n)}" end)], ", ")

  @doc "How long until a moment, for a countdown: `in 40 s`, `in 12 min`, `in 3 h 5 min`."
  def until(%DateTime{} = t, now \\ DateTime.utc_now()) do
    case DateTime.diff(t, now) do
      s when s <= 0 -> "any moment now"
      s when s < 60 -> "in #{s} s"
      s when s <= 3540 -> "in #{div(s + 59, 60)} min"
      s -> then(div(s + 59, 60), &"in #{div(&1, 60)} h #{rem(&1, 60)} min")
    end
  end

  def initials(contact) do
    case {contact.first_name, contact.last_name} do
      {f, l} when f not in [nil, ""] and l not in [nil, ""] -> String.upcase(String.first(f) <> String.first(l))
      {f, _} when f not in [nil, ""] -> String.upcase(String.first(f))
      {_, l} when l not in [nil, ""] -> String.upcase(String.first(l))
      _ -> "#"
    end
  end

  def contact_name(contact), do: Volley.Contact.name(contact) || Volley.Phone.pretty(contact.phone)

  def status_label("queued"), do: "Queued"
  def status_label("sending"), do: "Sending"
  def status_label("sent"), do: "Sent"
  def status_label("delivered"), do: "Delivered"
  def status_label("failed"), do: "Failed"
  def status_label("skipped"), do: "Skipped"
  def status_label("cancelled"), do: "Cancelled"
  def status_label("received"), do: "Received"
  def status_label("draft"), do: "Draft"
  def status_label("scheduled"), do: "Scheduled"
  def status_label("running"), do: "Sending"
  def status_label("paused"), do: "Paused"
  def status_label("completed"), do: "Completed"
  def status_label("subscribed"), do: "Subscribed"
  def status_label("opted_out"), do: "Opted out"
  def status_label(other), do: other
end
