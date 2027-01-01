defmodule Volley.Stats do
  @moduledoc "One account's numbers for the overview."
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.{Repo, Message, Contact}

  def overview(scope, days \\ 30) do
    since = DateTime.add(DateTime.utc_now(:second), -days, :day)

    {sent, delivered, failed, replied, segments, cost} =
      Repo.one(
        from(m in Message,
          where: m.account_id == ^scope.account_id and m.kind == "campaign" and m.sent_at >= ^since,
          select: {count(), sum(fragment("CASE WHEN ? = 'delivered' THEN 1 ELSE 0 END", m.status)), sum(fragment("CASE WHEN ? = 'failed' THEN 1 ELSE 0 END", m.status)),
            sum(fragment("CASE WHEN ? IS NOT NULL THEN 1 ELSE 0 END", m.replied_at)), sum(m.segments), sum(m.cost_micros)}),
        mine(scope)
      )

    # Only people a campaign drove away. A do-not-text list carried over from
    # another service would otherwise look like a campaign gone badly wrong.
    opted = Repo.one(from(c in Contact, where: c.status == "opted_out" and c.opted_out_at >= ^since and like(c.opt_out_source, "campaign:%"), select: count()), mine(scope))
    %{sent: sent, delivered: delivered || 0, failed: failed || 0, replied: replied || 0, segments: segments || 0, cost_micros: cost || 0, opted_out: opted, days: days}
  end

  @doc """
  Messages per day for the last `days` days in the given zone, oldest first:
  delivered, failed, and `waiting`, the ones with no receipt yet.
  """
  def daily(scope, days \\ 14, zone \\ "Etc/UTC", now \\ DateTime.utc_now()) do
    today = now |> VolleyWeb.Format.local(zone) |> DateTime.to_date()

    # Each day runs from its own midnight to the next, so the day the clocks change is 23 or 25 hours long.
    for i <- (days - 1)..0//-1 do
      date = Date.add(today, -i)
      {from, to} = {midnight(date, zone), midnight(Date.add(date, 1), zone)}

      {ok, bad, waiting} =
        Repo.one(
          from(m in Message,
            where: m.account_id == ^scope.account_id and m.kind == "campaign" and m.sent_at >= ^from and m.sent_at < ^to,
            select: {filter(count(m.id), m.status == "delivered"), filter(count(m.id), m.status == "failed"), filter(count(m.id), m.status not in ["delivered", "failed"])}),
          mine(scope)
        )

      %{date: date, delivered: ok, failed: bad, waiting: waiting}
    end
  end

  # In a few zones the clocks change at midnight itself, and the day starts at the first moment after.
  defp midnight(date, zone) do
    case DateTime.new(date, ~T[00:00:00], zone) do
      {:ok, at} -> at
      {:ambiguous, first, _} -> first
      {:gap, _, after_gap} -> after_gap
      {:error, _} -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
    end
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end
end
