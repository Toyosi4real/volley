defmodule Volley.Settings do
  @moduledoc "Workspace settings, stored as rows of text and read with defaults."
  import Ecto.Query
  alias Volley.Repo

  @defaults %{
    "workspace" => "My workspace",
    "sender_name" => "",
    "default_country" => "US",
    "default_timezone" => "America/New_York",
    "quiet_start" => "540",
    "quiet_end" => "1200",
    "price_micros" => "8300",
    "stop_reply" => "You are unsubscribed and will get no more messages from us. Reply START to rejoin.",
    "start_reply" => "You are subscribed again. Reply STOP at any time to unsubscribe.",
    "help_reply" => "Reply STOP to unsubscribe. Msg & data rates may apply."
  }

  # An automatic reply longer than this many parts is a mistake, or a campaign in the wrong place.
  @reply_parts 3

  def defaults, do: @defaults

  def all do
    stored = Repo.all(from s in "settings", select: {s.key, s.value}) |> Map.new()
    Map.merge(@defaults, stored)
  end

  def get(key), do: Map.fetch!(all(), key)

  def put(key, value) when is_map_key(@defaults, key) do
    Repo.insert_all("settings", [%{key: key, value: to_string(value)}], on_conflict: {:replace, [:value]}, conflict_target: :key)
    :ok
  end

  @doc "Checks and saves a map of settings. Returns `:ok` or `{:error, %{key => message}}`."
  def update(params) do
    params = params |> Map.take(Map.keys(@defaults)) |> name_zone()
    errors = Enum.reduce(params, %{}, fn {k, v}, acc -> case check(k, v) do :ok -> acc; {:error, m} -> Map.put(acc, k, m) end end)

    # A change to one end of the sending window is checked against the other end as it is stored.
    stored = if Map.has_key?(params, "quiet_start") or Map.has_key?(params, "quiet_end"), do: all(), else: @defaults

    errors =
      with {s, ""} <- Integer.parse(to_string(Map.get(params, "quiet_start", stored["quiet_start"]))),
           {e, ""} <- Integer.parse(to_string(Map.get(params, "quiet_end", stored["quiet_end"]))),
           true <- s >= e do
        Map.put(errors, "quiet_end", "must be later than the start")
      else
        _ -> errors
      end

    if errors == %{} do
      before = all()
      Enum.each(params, fn {k, v} -> put(k, String.trim(to_string(v))) end)
      after_change = all()
      if Enum.any?(["quiet_start", "quiet_end", "default_timezone"], &(before[&1] != after_change[&1])), do: Volley.Campaigns.recheck_hours()
      :ok
    else
      {:error, errors}
    end
  end

  # "Pacific" and "america/chicago" are saved under the zone's proper name.
  defp name_zone(%{"default_timezone" => text} = params) do
    case Volley.QuietHours.parse_zone(text) do
      {:ok, zone} -> %{params | "default_timezone" => zone}
      :error -> params
    end
  end

  defp name_zone(params), do: params

  defp check("default_timezone", v), do: if(Volley.QuietHours.valid_zone?(v), do: :ok, else: {:error, "is not a known time zone, e.g. America/Chicago"})
  defp check("default_country", v), do: if(v in Volley.Phone.countries(), do: :ok, else: {:error, "is not supported"})
  defp check(k, v) when k in ["quiet_start", "quiet_end"], do: int(v, 0, 1440)
  defp check("price_micros", v), do: int(v, 0, 1_000_000)
  defp check("workspace", v), do: if(String.trim(to_string(v)) == "", do: {:error, "is needed"}, else: :ok)
  defp check(k, v) when k in ["stop_reply", "start_reply", "help_reply"] do
    segments = Volley.Segments.count(String.trim(to_string(v))).segments

    cond do
      segments == 0 -> {:error, "Write a reply. Carriers expect one."}
      segments > @reply_parts -> {:error, "Keep it to #{@reply_parts} parts: this is #{segments}, sent and paid for every time."}
      true -> :ok
    end
  end

  defp check(_, _), do: :ok

  defp int(v, lo, hi) do
    case Integer.parse(to_string(v)) do
      {n, ""} when n >= lo and n <= hi -> :ok
      _ -> {:error, "must be a whole number from #{lo} to #{hi}"}
    end
  end

  def quiet_window(settings \\ all()), do: {String.to_integer(settings["quiet_start"]), String.to_integer(settings["quiet_end"])}
  def price_micros(settings \\ all()), do: String.to_integer(settings["price_micros"])
end
