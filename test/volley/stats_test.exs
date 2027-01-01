defmodule Volley.StatsTest do
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  alias Volley.{Campaigns, Messaging, Stats, Message}
  alias Volley.Carrier.Fake

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    :ok
  end

  defp sent(n) do
    {list, contacts} = list_with(n)
    {:ok, c} = Campaigns.launch(campaign(list))
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    messages = Repo.all(from m in Message, where: m.campaign_id == ^c.id, order_by: m.contact_id)
    {contacts, messages}
  end

  test "an empty workspace is all zeroes" do
    assert %{sent: 0, delivered: 0, failed: 0, replied: 0, segments: 0, cost_micros: 0, opted_out: 0, days: 30} = Stats.overview(scope())
    days = Stats.daily(scope())
    assert length(days) == 14
    assert Enum.all?(days, &(&1.delivered == 0 and &1.failed == 0))
  end

  test "the overview counts what was sent, delivered, failed, answered and paid for" do
    {[a, b, _c], [ma, mb, _mc]} = sent(3)
    Messaging.record_status(ma.id, "delivered", nil)
    Messaging.record_status(mb.id, "failed", "Landline")
    {:ok, _} = Messaging.receive_inbound(scope(), a.phone, "Thanks!")
    {:ok, _} = Messaging.receive_inbound(scope(), a.phone, "STOP")
    # two replies to one message count once, and a reply after a failed message is not credited to it
    {:ok, _} = Messaging.receive_inbound(scope(), b.phone, "?")
    {:ok, _} = Messaging.receive_inbound(scope(), b.phone, "??")

    assert %{sent: 3, delivered: 1, failed: 1, replied: 1, segments: 3, cost_micros: 24_900, opted_out: 1} = Stats.overview(scope())

    # nothing from before the period is counted
    Repo.update_all(Message, set: [sent_at: DateTime.add(DateTime.utc_now(:second), -40, :day)])
    assert %{sent: 0, delivered: 0, cost_micros: 0} = Stats.overview(scope())
    assert %{sent: 3} = Stats.overview(scope(), 60)
  end

  test "the daily chart has one entry a day, oldest first, with today last" do
    {_, [ma, mb, mc]} = sent(3)
    Messaging.record_status(mb.id, "failed", "Landline")
    Repo.update_all(from(m in Message, where: m.id == ^mc.id), set: [sent_at: DateTime.add(DateTime.utc_now(:second), -2, :day)])
    Repo.update_all(from(m in Message, where: m.id == ^ma.id), set: [sent_at: DateTime.add(DateTime.utc_now(:second), -20, :day)])

    days = Stats.daily(scope(), 7)
    today = Date.utc_today()
    assert Enum.map(days, & &1.date) == Enum.map(6..0//-1, &Date.add(today, -&1))
    assert %{delivered: 0, failed: 1} = List.last(days)
    assert %{delivered: 0, waiting: 1, failed: 0} = Enum.at(days, 4)
    # Sent is not delivered until the carrier says so.
    Messaging.record_status(mc.id, "delivered", nil)
    assert %{delivered: 1, waiting: 0} = Enum.at(Stats.daily(scope(), 7), 4)
    assert Enum.sum(Enum.map(days, &(&1.delivered + &1.waiting + &1.failed))) == 2
  end

  test "days are cut at the workspace's midnight, not at UTC's" do
    {_, [m]} = sent(1)
    # 03:30 UTC today is still yesterday evening in New York and already today in Lagos
    at = DateTime.new!(Date.utc_today(), ~T[03:30:00], "Etc/UTC")
    Repo.update_all(from(x in Message, where: x.id == ^m.id), set: [sent_at: at])

    on = fn zone -> Stats.daily(scope(), 3, zone) |> Enum.find(&(&1.waiting == 1)) |> Map.fetch!(:date) end
    assert on.("Africa/Lagos") == Date.utc_today()
    assert on.("America/New_York") == Date.add(Date.utc_today(), -1)
  end

  test "a day keeps its own midnight when the clocks have changed since" do
    {_, [m]} = sent(1)
    now = ~U[2026-03-10 16:00:00Z]
    on = fn at, zone ->
      Repo.update_all(from(x in Message, where: x.id == ^m.id), set: [sent_at: at])
      Stats.daily(scope(), 14, zone, now) |> Enum.find(&(&1.waiting == 1)) |> Map.fetch!(:date)
    end

    # New York moved to summer time on March 8. 04:30 UTC on the 7th was 23:30 on the 6th there.
    assert on.(~U[2026-03-07 04:30:00Z], "America/New_York") == ~D[2026-03-06]
    assert on.(~U[2026-03-07 05:00:00Z], "America/New_York") == ~D[2026-03-07]
    assert on.(~U[2026-03-09 04:30:00Z], "America/New_York") == ~D[2026-03-09]
    # In Havana the clocks go forward at midnight, so March 8 starts at 1am.
    assert on.(~U[2026-03-08 05:00:00Z], "America/Havana") == ~D[2026-03-08]
    assert on.(~U[2026-03-08 04:59:59Z], "America/Havana") == ~D[2026-03-07]
  end

  test "the overview's opt-outs are the ones campaigns caused, not a do-not-text list carried over" do
    {[a | _], _} = sent(1)
    rows = for i <- 1..20, do: {i, ["41555502#{String.pad_leading(to_string(i), 2, "0")}"]}
    rows |> then(&Volley.Audience.plan_import(scope(), &1, %{phone: 0}, all_opted_out: true)) |> then(&Volley.Audience.run_import(scope(), &1))
    assert %{opted_out: 0} = Stats.overview(scope())
    {:ok, _} = Messaging.receive_inbound(scope(), a.phone, "STOP")
    assert %{opted_out: 1} = Stats.overview(scope())
  end
end
