defmodule Volley.CampaignsABTest do
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  alias Volley.{Audience, Campaigns, Campaign, Messaging, Message, Settings}
  alias Volley.Campaigns.{AB, Runner, Scheduler}
  alias Volley.Carrier.Fake

  @a "Hi {{first_name}}, the sale is on."
  @b "Hi {{first_name}}, want first pick of the sale?"

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    :ok
  end

  defp ab_campaign(list, attrs \\ %{}), do: campaign(list, Map.merge(%{body: @a, ab_test: true, body_b: @b, ab_sample_percent: 20, ab_wait_minutes: 60}, attrs))
  defp phase(c, phase), do: eventually(fn -> Campaigns.get(scope(), c.id).ab_phase == phase end)
  defp done(c), do: eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
  defp wait_over(c), do: Repo.update_all(from(x in Campaign, where: x.id == ^c.id), set: [ab_decide_at: DateTime.add(DateTime.utc_now(:second), -1)])
  defp group(c, variant), do: Repo.all(from m in Message, where: m.campaign_id == ^c.id and m.ab_sample and m.variant == ^variant, order_by: m.id, preload: [:contact])
  defp held(c), do: Repo.all(from m in Message, where: m.campaign_id == ^c.id and m.kind == "campaign" and not m.ab_sample, order_by: m.id, preload: [:contact])
  defp reply(messages, text), do: Enum.each(messages, &({:ok, _} = Messaging.receive_inbound(scope(), &1.contact.phone, text)))

  # Every campaign text the carrier has been handed so far, as {phone, body}.
  defp texts(acc \\ []) do
    receive do
      {:sms, %{kind: "campaign", to: to, body: body}, _} -> texts([{to, body} | acc])
      {:sms, _, _} -> texts(acc)
    after
      100 -> Enum.reverse(acc)
    end
  end

  test "each variant goes to its own random group, the rest wait, and a clear winner is sent to everyone else" do
    {list, _} = list_with(100)
    {:ok, c} = Campaigns.launch(ab_campaign(list))
    assert c.ab_phase == "testing"
    phase(c, "waiting")

    first = texts()
    assert length(first) == 20
    assert Enum.count(first, fn {_, body} -> body =~ "the sale is on" end) == 10
    assert Enum.count(first, fn {_, body} -> body =~ "want first pick" end) == 10
    assert AB.held(scope(), c.id) == 80
    assert %{"a" => %{"group" => 10, "sent" => 10, "base" => 10, "replies" => 0}, "b" => %{"group" => 10, "sent" => 10}} = AB.figures(scope(), c.id)

    # Nothing more goes out while replies are awaited.
    c = Campaigns.get(scope(), c.id)
    assert c.status == "running"
    assert DateTime.diff(c.ab_decide_at, DateTime.utc_now()) in 3500..3600
    Process.sleep(200)
    assert texts() == []

    # Six of B's ten write back; one of A's asks to stop, which is not a reply in A's favour.
    group(c, "b") |> Enum.take(6) |> reply("Yes please")
    group(c, "a") |> Enum.take(1) |> reply("STOP")
    assert %{"a" => %{"replies" => 0, "opted_out" => 1}, "b" => %{"replies" => 6, "opted_out" => 0}} = AB.figures(scope(), c.id)

    wait_over(c)
    done(c)

    rest = texts()
    assert length(rest) == 80
    assert Enum.all?(rest, fn {_, body} -> body =~ "want first pick" end)
    # their own merge fields, and nobody at all is texted twice
    for m <- held(c), do: assert(m.body == "Hi #{m.contact.first_name}, want first pick of the sale?" and m.variant == "b" and m.status == "sent")
    assert length(Enum.uniq_by(first ++ rest, &elem(&1, 0))) == 100
    assert %{total: 100, sent: 100} = Campaigns.stats(scope(), c.id)

    c = Campaigns.get(scope(), c.id)
    assert %{ab_phase: "decided", ab_winner: "b", ab_result: %{"outcome" => "winner", "winner" => "b", "picked_by" => "rule", "p" => p}} = c
    assert p < 0.05
    assert c.ab_result["b"]["replies"] == 6 and c.ab_result["a"]["replies"] == 0
    assert {"Variant B won.", _} = Volley.ABTest.explain(c.ab_result, c.ab_winner)
  end

  test "the groups are drawn at random, not from the top of the list" do
    {list, contacts} = list_with(60)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 50}))
    phase(c, "waiting")
    ids = Enum.map(group(c, "a") ++ group(c, "b"), & &1.contact_id)
    assert length(ids) == 30 and length(Enum.uniq(ids)) == 30
    # the first thirty by id would be a 1 in 10^17 draw
    assert Enum.sort(ids) != contacts |> Enum.take(30) |> Enum.map(& &1.id)
    Campaigns.cancel(Campaigns.get(scope(), c.id))
  end

  test "a gap that could be chance is reported as no clear winner, and variant A is sent as the fallback" do
    {list, _} = list_with(100)
    {:ok, c} = Campaigns.launch(ab_campaign(list))
    phase(c, "waiting")
    group(c, "a") |> Enum.take(2) |> reply("Thanks")
    group(c, "b") |> Enum.take(4) |> reply("Yes")
    wait_over(c)
    done(c)

    c = Campaigns.get(scope(), c.id)
    assert %{ab_phase: "decided", ab_winner: "a", ab_result: %{"outcome" => "tie", "winner" => nil, "picked_by" => "fallback"}} = c
    assert Enum.all?(held(c), &(&1.variant == "a" and &1.body =~ "the sale is on"))
    assert {"No clear winner.", why} = Volley.ABTest.explain(c.ab_result, c.ab_winner)
    assert why =~ "20.0% (2 of 10)"
    assert why =~ "as the fallback"
  end

  test "with almost no replies the test says there is too little data rather than crowning the one reply" do
    {list, _} = list_with(100)
    {:ok, c} = Campaigns.launch(ab_campaign(list))
    phase(c, "waiting")
    group(c, "b") |> Enum.take(1) |> reply("Yes")
    wait_over(c)
    done(c)
    assert %{ab_winner: "a", ab_result: %{"outcome" => "too_little", "short" => "replies", "picked_by" => "fallback"}} = Campaigns.get(scope(), c.id)
  end

  test "set to ask: without a clear winner nothing more is sent until a person chooses" do
    {list, _} = list_with(40)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_fallback: "ask", ab_sample_percent: 50}))
    phase(c, "waiting")
    assert length(texts()) == 20
    assert {:error, "This campaign has no test" <> _} = AB.choose(Campaigns.get(scope(), c.id), "c")
    wait_over(c)
    phase(c, "undecided")

    Process.sleep(200)
    assert texts() == []
    c = Campaigns.get(scope(), c.id)
    assert %{status: "running", ab_winner: nil, ab_result: %{"outcome" => "too_little"}} = c
    assert Runner.running?(c.id)
    assert AB.held(scope(), c.id) == 20

    assert {:ok, c} = AB.choose(c, "b")
    assert %{ab_phase: "decided", ab_winner: "b", ab_result: %{"outcome" => "too_little", "picked_by" => "person"}} = c
    assert {:error, "This campaign has no test" <> _} = AB.choose(c, "a")
    done(c)
    rest = texts()
    assert length(rest) == 20 and Enum.all?(rest, fn {_, body} -> body =~ "want first pick" end)
  end

  test "a person can end the wait early by choosing a variant" do
    {list, _} = list_with(20)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    assert {:error, "The test messages are still going out."} = AB.choose(c, "a")
    phase(c, "waiting")
    assert {:ok, c} = AB.choose(Campaigns.get(scope(), c.id), "a")
    assert %{ab_winner: "a", ab_result: %{"outcome" => "early", "picked_by" => "person", "a" => %{"base" => 4}}} = c
    done(c)
    assert %{sent: 20} = Campaigns.stats(scope(), c.id)
    assert length(Enum.uniq_by(texts(), &elem(&1, 0))) == 20
  end

  test "someone held back who opts out during the test is never texted" do
    {list, _} = list_with(20)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    phase(c, "waiting")
    [quitter | _] = held(c)
    Audience.opt_out(quitter.contact, "manual")
    wait_over(c)
    done(c)
    assert %{sent: 19, skipped: 1} = Campaigns.stats(scope(), c.id)
    refute Enum.any?(texts(), fn {to, _} -> to == quitter.contact.phone end)
  end

  test "sending hours hold the test messages back, and the wait starts only after the last one has gone" do
    # A window that is open now in UTC and shut where these people live, twelve hours away.
    now = DateTime.utc_now()
    minute = now.hour * 60 + now.minute
    Settings.put(scope(), "default_timezone", "Etc/UTC")
    Settings.put(scope(), "quiet_start", to_string(max(minute - 120, 0)))
    Settings.put(scope(), "quiet_end", to_string(min(minute + 120, 1440)))

    {list, _} = list_with(8, "Night owls", %{timezone: "Etc/GMT+12"})
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 50, quiet_hours: true}))
    eventually(fn -> match?({4, _}, Campaigns.waiting(scope(), c.id)) end)
    Process.sleep(200)
    assert %{ab_phase: "testing", ab_decide_at: nil, status: "running"} = Campaigns.get(scope(), c.id)
    assert texts() == []
    assert AB.held(scope(), c.id) == 4

    # once their morning comes the test goes out, and only then does the clock start
    Settings.put(scope(), "quiet_start", "0")
    Settings.put(scope(), "quiet_end", "1440")
    Repo.update_all(from(m in Message, where: m.campaign_id == ^c.id), set: [not_before: nil])
    phase(c, "waiting")
    assert length(texts()) == 4
    assert AB.held(scope(), c.id) == 4
    Campaigns.cancel(Campaigns.get(scope(), c.id))
  end

  test "pausing during the wait sends nothing; resuming after it decides at once" do
    {list, _} = list_with(20)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    phase(c, "waiting")
    {:ok, c} = Campaigns.pause(Campaigns.get(scope(), c.id))
    wait_over(c)
    Process.sleep(200)
    assert %{ab_phase: "waiting", status: "paused"} = Campaigns.get(scope(), c.id)
    assert length(texts()) == 8
    {:ok, c} = Campaigns.resume(Campaigns.get(scope(), c.id))
    done(c)
    assert %{ab_phase: "decided", ab_winner: "a"} = Campaigns.get(scope(), c.id)
    assert length(texts()) == 12
  end

  test "a restart in the middle of a test resumes it: same groups, same deadline, nobody texted twice" do
    {list, _} = list_with(60)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    phase(c, "waiting")
    before = Campaigns.get(scope(), c.id)
    groups = {Enum.map(group(c, "a"), & &1.contact_id), Enum.map(group(c, "b"), & &1.contact_id)}

    # the server stops while replies are awaited
    Runner.stop(c.id)
    group(c, "b") |> reply("Yes please")
    assert %{resumed: 1, interrupted: 0} = Scheduler.recover()
    Process.sleep(200)
    assert %{ab_phase: "waiting", ab_decide_at: at} = Campaigns.get(scope(), c.id)
    assert at == before.ab_decide_at
    assert {Enum.map(group(c, "a"), & &1.contact_id), Enum.map(group(c, "b"), & &1.contact_id)} == groups
    assert length(texts()) == 24

    # and stops again after the deadline has passed
    Runner.stop(c.id)
    wait_over(c)
    assert %{resumed: 1} = Scheduler.recover()
    done(c)
    assert %{ab_winner: "b", ab_result: %{"outcome" => "winner"}} = Campaigns.get(scope(), c.id)
    rest = texts()
    assert length(rest) == 36 and length(Enum.uniq_by(rest, &elem(&1, 0))) == 36
    assert %{sent: 60} = Campaigns.stats(scope(), c.id)
  end

  test "a restart while the test groups are going out fails the message in flight and does not regroup anyone" do
    {list, _} = list_with(20)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    Runner.stop(c.id)
    eventually(fn -> Campaigns.stats(scope(), c.id).sending == 0 end)
    texts()
    Repo.update_all(from(m in Message, where: m.campaign_id == ^c.id and m.ab_sample), set: [status: "queued", sent_at: nil])
    [stuck | _] = group(c, "a")
    Repo.update_all(from(m in Message, where: m.id == ^stuck.id), set: [status: "sending", attempts: 1])

    assert %{resumed: 1, interrupted: 1} = Scheduler.recover()
    phase(c, "waiting")
    assert length(texts()) == 7
    assert %{"a" => %{"group" => 4, "failed" => 1, "base" => 3}, "b" => %{"group" => 4, "base" => 4}} = AB.figures(scope(), c.id)
    assert AB.held(scope(), c.id) == 12
    Campaigns.cancel(Campaigns.get(scope(), c.id))
  end

  test "launching again from a stale copy neither restarts the test nor texts anyone twice" do
    {list, _} = list_with(12)
    draft = ab_campaign(list, %{ab_sample_percent: 50})
    {:ok, c} = Campaigns.launch(draft)
    phase(c, "waiting")
    wait_over(c)
    done(c)
    decided = Campaigns.get(scope(), c.id)

    Campaigns.launch(draft)
    eventually(fn -> not Runner.running?(c.id) end)
    again = Campaigns.get(scope(), c.id)
    assert {again.ab_phase, again.ab_winner, again.ab_decided_at} == {decided.ab_phase, decided.ab_winner, decided.ab_decided_at}
    assert Repo.aggregate(from(m in Message, where: m.campaign_id == ^c.id), :count) == 12
    assert length(texts()) == 12
  end

  test "cancelling during a test sends the held messages to nobody" do
    {list, _} = list_with(20)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    phase(c, "waiting")
    {:ok, c} = Campaigns.cancel(Campaigns.get(scope(), c.id))
    assert %{sent: 8, cancelled: 12} = Campaigns.stats(scope(), c.id)
    assert {:error, _} = AB.choose(c, "a")
    Process.sleep(300)
    assert length(texts()) == 8
  end

  test "replies are counted once a person, opt-outs apart, and only for the test groups" do
    {list, _} = list_with(20)
    {:ok, c} = Campaigns.launch(ab_campaign(list, %{ab_sample_percent: 40}))
    phase(c, "waiting")
    [a1, a2, a3 | _] = group(c, "a")
    reply([a1, a1, a1], "Is it online too?")
    reply([a2], "Sounds good")
    reply([a2], "STOP")
    reply([a3], "unsubscribe")
    assert_receive {:sms, %{kind: "auto"}, _}
    assert_receive {:sms, %{kind: "auto"}, _}

    assert %{"a" => %{"replies" => 2, "opted_out" => 2, "base" => 4}, "b" => %{"replies" => 0, "opted_out" => 0}} = AB.figures(scope(), c.id)
    # the campaign's own count of replies still includes every kind
    assert %{replied: 2, opted_out: 2} = Campaigns.stats(scope(), c.id)
    Campaigns.cancel(Campaigns.get(scope(), c.id))
  end

  test "validation: variant B must exist and differ, the share and the wait have limits, small lists are refused" do
    {list, _} = list_with(3)
    errs = fn attrs -> {:error, cs} = Campaigns.create(scope(), Map.merge(%{name: "x", body: "hi", list_id: list.id, ab_test: true, body_b: "hello"}, attrs)); errors_on(cs) end
    assert %{body_b: ["is empty"]} = errs.(%{body_b: "  "})
    assert %{body_b: ["is the same as variant A"]} = errs.(%{body_b: " hi "})
    assert %{body_b: ["has a merge field that is not written correctly: {first_name}"]} = errs.(%{body_b: "Hi {first_name}"})
    assert %{ab_sample_percent: [_]} = errs.(%{ab_sample_percent: 80})
    assert %{ab_wait_minutes: [_]} = errs.(%{ab_wait_minutes: 0})
    assert %{ab_fallback: [_]} = errs.(%{ab_fallback: "b"})

    assert {:error, "An A/B test needs at least 4 people" <> _} = Campaigns.launch(ab_campaign(list))
    refute_receive {:sms, _, _}, 100

    # with the test switched off the second message is not kept, and the campaign is an ordinary one
    {:ok, plain} = Campaigns.create(scope(), %{name: "Plain", body: "hi", list_id: list.id, body_b: "hello", quiet_hours: false, rate_per_second: 100})
    assert %{ab_test: false, body_b: nil} = plain
    {:ok, plain} = Campaigns.launch(plain)
    done(plain)
    assert %{ab_phase: nil} = Campaigns.get(scope(), plain.id)
    assert [{_, "hi"}, {_, "hi"}, {_, "hi"}] = texts()
  end
end
