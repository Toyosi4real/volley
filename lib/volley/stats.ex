defmodule Volley.Stats do
  @moduledoc "Workspace-wide numbers for the overview."
  import Ecto.Query
  alias Volley.{Repo, Message, Contact}

  def overview(days \\ 30) do
    since = DateTime.add(DateTime.utc_now(:second), -days, :day)

    {sent, delivered, failed, replied, segments, cost} =
      Repo.one(
        from m in Message,
          where: m.kind == "campaign" and m.sent_at >= ^since,
          select: {count(), sum(fragment("CASE WHEN ? = 'delivered' THEN 1 ELSE 0 END", m.status)), sum(fragment("CASE WHEN ? = 'failed' THEN 1 ELSE 0 END", m.status)),
            sum(fragment("CASE WHEN ? IS NOT NULL THEN 1 ELSE 0 END", m.replied_at)), sum(m.segments), sum(m.cost_micros)}
      )

    opted = Repo.one(from c in Contact, where: c.status == "opted_out" and c.opted_out_at >= ^since, select: count())
    %{sent: sent, delivered: delivered || 0, failed: failed || 0, replied: replied || 0, segments: segments || 0, cost_micros: cost || 0, opted_out: opted, days: days}
  end

  @doc """
  Delivered and failed per day for the last `days` days in the given zone,
  oldest first. Days are cut at the zone's current offset from UTC.
  """
  def daily(days \\ 14, zone \\ "Etc/UTC") do
    now = DateTime.utc_now()
    local = case DateTime.shift_zone(now, zone) do {:ok, l} -> l; _ -> now end
    offset = local.utc_offset + local.std_offset
    shift = "#{offset} seconds"
    today = DateTime.to_date(local)
    first = Date.add(today, -(days - 1))
    since = first |> DateTime.new!(~T[00:00:00], "Etc/UTC") |> DateTime.add(-offset)

    rows =
      Repo.all(
        from m in Message,
          where: m.kind == "campaign" and m.sent_at >= ^since,
          group_by: fragment("date(?, ?)", m.sent_at, ^shift),
          select: {fragment("date(?, ?)", m.sent_at, ^shift), sum(fragment("CASE WHEN ? = 'failed' THEN 0 ELSE 1 END", m.status)), sum(fragment("CASE WHEN ? = 'failed' THEN 1 ELSE 0 END", m.status))}
      )
      |> Map.new(fn {d, ok, bad} -> {d, {ok || 0, bad || 0}} end)

    for i <- 0..(days - 1) do
      date = Date.add(first, i)
      {ok, bad} = Map.get(rows, Date.to_iso8601(date), {0, 0})
      %{date: date, delivered: ok, failed: bad}
    end
  end
end
