defmodule Volley.QuietHours do
  @moduledoc """
  Keeps messages inside a sending window in the recipient's own local time,
  for example 9:00 to 20:00. In the United States, marketing texts outside
  8:00 to 21:00 local time breach the TCPA; a narrower default leaves room
  for a wrong time zone.
  """

  @doc """
  `:ok` if `now` falls inside the window, else `{:wait, utc_datetime}` with
  the next moment the window opens. `window` is `{start_minute, end_minute}`
  counted from local midnight, with start before end.
  """
  @spec check(DateTime.t(), String.t(), {non_neg_integer, non_neg_integer}) :: :ok | {:wait, DateTime.t()}
  def check(%DateTime{} = now, timezone, {start_min, end_min}) when start_min < end_min do
    local = shift(now, timezone)
    minute = local.hour * 60 + local.minute

    cond do
      minute >= start_min and minute < end_min -> :ok
      minute < start_min -> {:wait, opening(local, DateTime.to_date(local), start_min)}
      true -> {:wait, opening(local, Date.add(DateTime.to_date(local), 1), start_min)}
    end
  end

  defp shift(now, timezone) do
    case DateTime.shift_zone(now, timezone, Tz.TimeZoneDatabase) do
      {:ok, local} -> local
      {:error, _} -> now
    end
  end

  defp opening(local, date, start_min) do
    time = Time.new!(div(start_min, 60), rem(start_min, 60), 0)

    opened =
      case DateTime.new(date, time, local.time_zone, Tz.TimeZoneDatabase) do
        {:ok, dt} -> dt
        # the clocks go back: take the first of the two
        {:ambiguous, dt, _} -> dt
        # the clocks go forward over this time: take the moment just after
        {:gap, _, dt} -> dt
        {:error, _} -> DateTime.new!(date, time, "Etc/UTC")
      end

    opened |> DateTime.shift_zone!("Etc/UTC", Tz.TimeZoneDatabase) |> DateTime.truncate(:second)
  end

  def valid_zone?(zone) when is_binary(zone), do: match?({:ok, _}, DateTime.now(zone, Tz.TimeZoneDatabase))
  def valid_zone?(_), do: false

  @doc "Minutes from midnight as a clock time: 540 is `9am`, 1230 is `8:30pm`. 1440, the end of the day, is `midnight`."
  def format_minutes(1440), do: "midnight"

  def format_minutes(min) when min in 0..1439 do
    h = div(min, 60)
    m = rem(min, 60)
    suffix = if h < 12, do: "am", else: "pm"
    h12 = case rem(h, 12) do 0 -> 12; x -> x end
    if m == 0, do: "#{h12}#{suffix}", else: "#{h12}:#{String.pad_leading(to_string(m), 2, "0")}#{suffix}"
  end
end
