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

  @doc "Zones worth suggesting in a form, the American ones first. Any other is accepted too."
  def common_zones do
    ~w(America/New_York America/Chicago America/Denver America/Phoenix America/Los_Angeles America/Anchorage Pacific/Honolulu
       America/Toronto America/Vancouver America/Halifax America/Mexico_City America/Sao_Paulo America/Bogota America/Argentina/Buenos_Aires
       Europe/London Europe/Dublin Europe/Lisbon Europe/Paris Europe/Berlin Europe/Madrid Europe/Rome Europe/Amsterdam Europe/Stockholm Europe/Athens
       Africa/Lagos Africa/Accra Africa/Nairobi Africa/Johannesburg Africa/Cairo
       Asia/Dubai Asia/Karachi Asia/Kolkata Asia/Dhaka Asia/Singapore Asia/Manila Asia/Hong_Kong Asia/Tokyo Asia/Seoul
       Australia/Perth Australia/Adelaide Australia/Brisbane Australia/Sydney Pacific/Auckland)
  end

  # What people and CRMs write instead of a zone's proper name. The short ones
  # come before the zones of the same name: "EST" exists, but as five hours
  # behind all year, an hour wrong for New York every summer. IST is left out: it
  # is India, Ireland or Israel, so the import points it out instead of guessing.
  @spoken %{
    "eastern" => "America/New_York", "est" => "America/New_York", "edt" => "America/New_York", "et" => "America/New_York",
    "central" => "America/Chicago", "cst" => "America/Chicago", "cdt" => "America/Chicago", "ct" => "America/Chicago",
    "mountain" => "America/Denver", "mst" => "America/Denver", "mdt" => "America/Denver", "mt" => "America/Denver",
    "arizona" => "America/Phoenix",
    "pacific" => "America/Los_Angeles", "pst" => "America/Los_Angeles", "pdt" => "America/Los_Angeles", "pt" => "America/Los_Angeles",
    "alaska" => "America/Anchorage", "akst" => "America/Anchorage", "akdt" => "America/Anchorage",
    "hawaii" => "Pacific/Honolulu", "hawaiian" => "Pacific/Honolulu", "hst" => "Pacific/Honolulu",
    "atlantic" => "America/Halifax", "ast" => "America/Halifax", "adt" => "America/Halifax",
    "bst" => "Europe/London", "uk" => "Europe/London", "british" => "Europe/London",
    "cet" => "Europe/Paris", "cest" => "Europe/Paris", "central european" => "Europe/Paris", "w europe" => "Europe/Berlin", "romance" => "Europe/Paris",
    "eet" => "Europe/Athens", "eest" => "Europe/Athens", "eastern european" => "Europe/Athens",
    "wat" => "Africa/Lagos", "west africa" => "Africa/Lagos", "eat" => "Africa/Nairobi", "east africa" => "Africa/Nairobi", "sast" => "Africa/Johannesburg", "south africa" => "Africa/Johannesburg",
    "india" => "Asia/Kolkata", "jst" => "Asia/Tokyo", "japan" => "Asia/Tokyo", "sgt" => "Asia/Singapore",
    "aest" => "Australia/Sydney", "aedt" => "Australia/Sydney", "awst" => "Australia/Perth", "nzst" => "Pacific/Auckland", "nzdt" => "Pacific/Auckland", "new zealand" => "Pacific/Auckland"
  }


  @doc """
  A time zone as people write it, as its proper name: `Eastern Time (US & Canada)`,
  `PST` and `america/new york` are all understood. `:error` if it is not.
  """
  @spec parse_zone(String.t()) :: {:ok, String.t()} | :error
  def parse_zone(text) when is_binary(text) do
    text = String.trim(text)
    spoken = text |> String.downcase() |> String.replace(~r/\(.*?\)|\b(time|standard|daylight|us|usa)\b|[^a-z ]/, " ") |> String.split() |> Enum.join(" ")
    joined = String.replace(text, ~r/\s+/, "_")
    titled = Regex.replace(~r/[a-z]+/i, joined, &String.capitalize/1)

    cond do
      zone = @spoken[spoken] -> {:ok, zone}
      zone = Enum.find([joined, titled, String.upcase(joined)], &valid_zone?/1) -> {:ok, zone}
      zone = city(titled) -> {:ok, zone}
      true -> :error
    end
  end

  def parse_zone(_), do: :error

  # "London" or "los angeles" on its own, for the cities suggested in forms.
  defp city(name), do: Enum.find(common_zones(), &String.ends_with?(&1, "/" <> name))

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
