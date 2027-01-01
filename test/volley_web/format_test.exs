defmodule VolleyWeb.FormatTest do
  use ExUnit.Case, async: true
  alias VolleyWeb.Format

  defp seconds_ago(s), do: DateTime.add(DateTime.utc_now(), -s)

  test "numbers get thousands separators" do
    assert Format.num(nil) == "0"
    assert Format.num(999) == "999"
    assert Format.num(1480) == "1,480"
    assert Format.num(1_234_567) == "1,234,567"
    assert Format.counted(1, "person", "people") == "1 person"
    assert Format.counted(0, "person", "people") == "0 people"
    assert Format.counted(1480, "person", "people") == "1,480 people"
  end

  test "money: fractions of a cent keep four places, everything else is dollars and cents" do
    assert Format.money(0) == "$0.00"
    assert Format.money(8300) == "$0.0083"
    assert Format.money(7950) == "$0.00795"
    assert Format.money(10_000) == "$0.01"
    assert Format.money(12_450_000) == "$12.45"
    assert Format.money(1_234_567_800) == "$1,234.57"
  end

  test "how long ago: one of anything is singular" do
    assert Format.ago(nil) == ""
    assert Format.ago(seconds_ago(10)) == "just now"
    assert Format.ago(seconds_ago(60)) == "1 min ago"
    assert Format.ago(seconds_ago(600)) == "10 min ago"
    assert Format.ago(seconds_ago(3600)) == "1 hour ago"
    assert Format.ago(seconds_ago(5400)) == "1 hour ago"
    assert Format.ago(seconds_ago(7199)) == "1 hour ago"
    assert Format.ago(seconds_ago(7200)) == "2 hours ago"
    assert Format.ago(seconds_ago(86_400)) == "1 day ago"
    assert Format.ago(seconds_ago(3 * 86_400)) == "3 days ago"
    assert Format.ago(DateTime.add(DateTime.utc_now(), 7300)) == "in 2 hours"
  end

  test "percentages, durations and names" do
    assert Format.pct(1, 0) == "–"
    assert Format.pct(1, 3) == "33.3%"
    assert Format.ratio(5, 4) == 100.0
    assert Format.duration(~U[2026-01-01 10:00:00Z], ~U[2026-01-01 10:00:42Z]) == "42 s"
    assert Format.duration(~U[2026-01-01 10:00:00Z], ~U[2026-01-01 11:05:00Z]) == "1 h 5 min"
    assert Format.duration(~U[2026-01-01 10:00:00Z], ~U[2026-01-01 10:03:00Z]) == "3 min"
    assert Format.duration(~U[2026-01-01 10:00:00Z], ~U[2026-01-01 10:03:05Z]) == "3 min 5 s"
    assert Format.duration(~U[2026-01-01 10:00:00Z], ~U[2026-01-01 12:00:30Z]) == "2 h"
    assert Format.duration(~U[2026-01-01 10:00:00Z], nil) == "–"
    assert Format.initials(%{first_name: "amara", last_name: "Okafor"}) == "AO"
    assert Format.initials(%{first_name: nil, last_name: ""}) == "#"
    assert Format.contact_name(%{first_name: nil, last_name: nil, phone: "+14155550123"}) == "+1 (415) 555-0123"
    assert Format.at(~U[2026-12-26 20:04:00Z], "America/New_York", ~U[2027-01-05 12:00:00Z]) == "Dec 26, 3:04 pm"
    # A year ago is not last month.
    assert Format.at(~U[2026-12-26 20:04:00Z], "America/New_York", ~U[2028-01-05 12:00:00Z]) == "Dec 26, 2026, 3:04 pm"
    assert Format.day(~U[2020-03-06 12:00:00Z], "Etc/UTC") == "Friday, Mar 6, 2020"
  end

  test "waits and countdowns" do
    assert Format.wait(1) == "1 minute"
    assert Format.wait(45) == "45 minutes"
    assert Format.wait(60) == "1 hour"
    assert Format.wait(90) == "90 minutes"
    assert Format.wait(240) == "4 hours"
    assert Format.wait(1440) == "1 day"

    now = ~U[2026-12-29 12:00:00Z]
    assert Format.until(~U[2026-12-29 11:59:00Z], now) == "any moment now"
    assert Format.until(~U[2026-12-29 12:00:40Z], now) == "in 40 s"
    assert Format.until(~U[2026-12-29 12:01:00Z], now) == "in 1 min"
    assert Format.until(~U[2026-12-29 12:11:30Z], now) == "in 12 min"
    assert Format.until(~U[2026-12-29 15:05:00Z], now) == "in 3 h 5 min"
    assert Format.until(~U[2026-12-29 12:59:30Z], now) == "in 1 h 0 min"
    assert Format.about(1) == "about 1 second"
    assert Format.about(3540) == "about 59 minutes"
    assert Format.about(3580) == "about 1 hour"
    assert Format.about(9000) == "about 2.5 hours"
  end
end
