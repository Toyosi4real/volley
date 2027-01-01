defmodule Volley.CampaignsTest do
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  alias Volley.{Audience, Campaigns, Messaging, Message, Settings}
  alias Volley.Campaigns.{Runner, Scheduler}
  alias Volley.Carrier.Fake

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    :ok
  end

  defp done(c), do: eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)

  test "a campaign texts everyone on the list once, with their own merge fields, and completes" do
    {list, _} = list_with(25)
    {:ok, c} = Campaigns.launch(campaign(list, %{body: "Hi {{first_name}}, it's on"}))
    done(c)

    bodies = for _ <- 1..25, do: (assert_receive({:sms, %{body: b}, _}); b)
    assert Enum.sort(bodies) == Enum.sort(for i <- 1..25, do: "Hi Person#{i}, it's on")
    refute_receive {:sms, _, _}, 100
    assert %{total: 25, sent: 25, handed: 25, segments: 25} = Campaigns.stats(scope(), c.id)
    c = Campaigns.get(scope(), c.id)
    assert c.started_at && c.finished_at
    refute Runner.running?(c.id)
  end

  test "validation: empty and overlong messages, bad merge fields, bad rates, past schedules" do
    {list, _} = list_with(1)
    errs = fn attrs -> {:error, cs} = Campaigns.create(scope(), Map.merge(%{name: "x", body: "hi", list_id: list.id}, attrs)); errors_on(cs) end
    assert %{body: ["is empty"]} = errs.(%{body: "   "})
    assert %{body: ["is too long: carriers accept at most 10 parts, and this is 11"]} = errs.(%{body: String.duplicate("a", 1531)})
    assert %{body: ["has a merge field that is not written correctly: {first_name}"]} = errs.(%{body: "Hi {first_name}"})
    assert %{rate_per_second: [_]} = errs.(%{rate_per_second: 0})
    assert %{rate_per_second: [_]} = errs.(%{rate_per_second: 500})
    assert %{scheduled_at: ["is in the past"]} = errs.(%{scheduled_at: ~U[2020-01-01 00:00:00Z]})
    assert %{name: ["is needed"], list_id: ["has not been chosen"]} = errs.(%{name: " ", list_id: nil})
  end

  test "a list nobody can be texted on cannot be launched" do
    {list, [c]} = list_with(1)
    Audience.opt_out(c, "manual")
    assert {:error, "Nobody on this list can be texted" <> _} = Campaigns.launch(campaign(list))
    {:ok, empty} = Audience.create_list(scope(), %{name: "Empty"})
    assert {:error, "Nobody on this list" <> _} = Campaigns.launch(campaign(empty))
  end

  test "launching twice cannot text anyone twice" do
    {list, _} = list_with(5)
    c = campaign(list)
    {:ok, launched} = Campaigns.launch(c)
    assert {:error, "This campaign has already been started."} = Campaigns.launch(launched)
    done(c)
    # even a stale copy that still says "draft" adds no second message per contact
    Campaigns.launch(c)
    eventually(fn -> not Runner.running?(c.id) end)
    assert Repo.aggregate(from(m in Message, where: m.campaign_id == ^c.id), :count) == 5
    for _ <- 1..5, do: assert_receive({:sms, _, _})
    refute_receive {:sms, _, _}, 150
  end

  test "someone who opts out after launch but before their turn is not texted" do
    {list, contacts} = list_with(30)
    last = List.last(contacts)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 10}))
    Audience.opt_out(last, "manual")
    done(c)
    assert %{sent: 29, skipped: 1} = Campaigns.stats(scope(), c.id)
    assert [%{error: "Opted out before this message was sent", contact: %{id: id}}] = Campaigns.recipients(scope(), c.id, %{status: "skipped"})
    assert id == last.id
  end

  test "the rate limit holds: 30 messages at 20 a second take about a second and a half" do
    {list, _} = list_with(30)
    started = System.monotonic_time(:millisecond)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 20}))
    done(c)
    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed >= 1300, "finished in #{elapsed} ms, faster than the limit allows"
    # At the slowest pace it would be half a minute. Closer than this is up to how busy the machine is.
    assert elapsed < 15_000

    times = for _ <- 1..30, do: (assert_receive({:sms, _, _}); System.monotonic_time(:millisecond))
    assert length(times) == 30
  end

  test "pause stops sending, resume carries on from where it was, nobody is texted twice" do
    {list, _} = list_with(40)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 20}))
    eventually(fn -> Campaigns.stats(scope(), c.id).handed >= 5 end)
    {:ok, c} = Campaigns.pause(c)
    refute Runner.running?(c.id)
    eventually(fn -> Campaigns.stats(scope(), c.id).sending == 0 end)
    at_pause = Campaigns.stats(scope(), c.id).sent
    assert at_pause < 40
    Process.sleep(250)
    assert Campaigns.stats(scope(), c.id).sent == at_pause
    assert {:error, _} = Campaigns.pause(c)

    {:ok, c} = Campaigns.resume(c)
    done(c)
    assert %{sent: 40} = Campaigns.stats(scope(), c.id)
    phones = for _ <- 1..40, do: (assert_receive({:sms, %{to: to}, _}); to)
    assert length(Enum.uniq(phones)) == 40
    refute_receive {:sms, _, _}, 100
  end

  test "cancel stops for good: queued messages are never sent" do
    {list, _} = list_with(40)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 10}))
    eventually(fn -> Campaigns.stats(scope(), c.id).handed >= 3 end)
    {:ok, c} = Campaigns.cancel(c)
    eventually(fn -> Campaigns.stats(scope(), c.id).sending == 0 end)
    stats = Campaigns.stats(scope(), c.id)
    assert stats.cancelled > 0 and stats.queued == 0
    assert stats.sent + stats.cancelled == 40
    Process.sleep(200)
    assert Campaigns.stats(scope(), c.id).sent == stats.sent
    assert {:error, "Only a paused campaign can be resumed."} = Campaigns.resume(c)
    assert {:error, "This campaign has already finished."} = Campaigns.cancel(c)
  end

  test "a busy carrier is retried with a delay; a refusal is final at once" do
    {:ok, agent} = Agent.start_link(fn -> %{} end)

    Fake.setup(self(), fn %{to: to} ->
      n = Agent.get_and_update(agent, fn seen -> {Map.get(seen, to, 0), Map.update(seen, to, 1, &(&1 + 1))} end)

      cond do
        to == "+14155550101" and n == 0 -> {:error, :transient, "503"}
        to == "+14155550102" -> {:error, :permanent, "Number is a landline"}
        true -> {:ok, "ok-#{to}"}
      end
    end)

    {list, _} = list_with(3)
    {:ok, c} = Campaigns.launch(campaign(list))
    eventually(fn -> statuses(c.id) == %{"queued" => 1, "failed" => 1, "sent" => 1} end)
    [retrying] = Campaigns.recipients(scope(), c.id, %{status: "queued"})
    assert %{attempts: 1, error: "503"} = retrying
    assert DateTime.compare(retrying.not_before, DateTime.utc_now()) == :gt
    assert Campaigns.get(scope(), c.id).status == "running"

    done(c)
    assert %{sent: 2, failed: 1} = Campaigns.stats(scope(), c.id)
    assert Repo.get(Message, retrying.id).attempts == 2
    assert [{"Number is a landline", 1}] = Campaigns.failure_reasons(scope(), c.id)
  end

  test "a carrier adapter that crashes fails the message instead of leaving the campaign stuck" do
    {list, _} = list_with(2)
    Fake.setup(self(), fn %{to: to} -> if String.ends_with?(to, "0101"), do: raise("socket closed"), else: {:ok, "OK"} end)

    {:ok, c} = Campaigns.launch(campaign(list))
    done(c)

    assert statuses(c.id) == %{"sent" => 1, "failed" => 1}
    assert [{"The carrier connection broke, so this may or may not have been sent: socket closed", 1}] = Campaigns.failure_reasons(scope(), c.id)
  end

  test "sending hours: people outside their local window are held, the rest are sent" do
    # A window that is open now in UTC and shut in a zone twelve hours away.
    now = DateTime.utc_now()
    minute = now.hour * 60 + now.minute
    Settings.put(scope(), "default_timezone", "Etc/UTC")
    Settings.put(scope(), "quiet_start", to_string(max(minute - 120, 0)))
    Settings.put(scope(), "quiet_end", to_string(min(minute + 120, 1440)))

    {list, [_a, b]} = list_with(2)
    Repo.update_all(from(c in Volley.Contact, where: c.id == ^b.id), set: [timezone: "Etc/GMT+12"])
    {:ok, c} = Campaigns.launch(campaign(list, %{quiet_hours: true}))

    eventually(fn -> Campaigns.stats(scope(), c.id).sent == 1 end)
    assert_receive {:sms, %{to: "+14155550101"}, _}
    {1, opens} = eventually(fn -> case Campaigns.waiting(scope(), c.id) do {1, t} -> {1, t}; _ -> nil end end)
    assert DateTime.compare(opens, now) == :gt
    assert Campaigns.get(scope(), c.id).status == "running"
    refute_receive {:sms, %{to: "+14155550102"}, _}, 300

    # with sending hours off for the campaign, the held message goes
    Campaigns.cancel(Campaigns.get(scope(), c.id))
  end

  test "after a restart: running campaigns resume, and a message caught mid-send is failed, not resent" do
    {list, _} = list_with(6)
    c = campaign(list)
    # the state a crash leaves behind: running, some queued, one claimed but with no answer recorded
    {:ok, c} = Campaigns.launch(c)
    Runner.stop(c.id)
    eventually(fn -> Campaigns.stats(scope(), c.id).sending == 0 end)
    for _ <- 1..Campaigns.stats(scope(), c.id).sent//1, do: assert_receive({:sms, _, _})
    Repo.update_all(from(m in Message, where: m.campaign_id == ^c.id), set: [status: "queued", sent_at: nil])
    [stuck | _] = Repo.all(from m in Message, where: m.campaign_id == ^c.id, order_by: m.id)
    Repo.update_all(from(m in Message, where: m.id == ^stuck.id), set: [status: "sending", attempts: 1])

    assert %{resumed: 1, interrupted: 1} = Scheduler.recover()
    done(c)
    assert %{sent: 5, failed: 1} = Campaigns.stats(scope(), c.id)
    assert Repo.get(Message, stuck.id).error == "Interrupted by a restart: it may or may not have been sent"
    for _ <- 1..5, do: assert_receive({:sms, _, _})
    refute_receive {:sms, _, _}, 100
  end

  test "scheduled campaigns start when due and not before" do
    {list, _} = list_with(2)
    at = DateTime.add(DateTime.utc_now(:second), 3600)
    {:ok, c} = Campaigns.create(scope(), %{name: "Later", body: "Hi", list_id: list.id, scheduled_at: at, quiet_hours: false})
    assert c.status == "scheduled"

    Scheduler.run_due()
    assert Campaigns.get(scope(), c.id).status == "scheduled"
    refute_receive {:sms, _, _}, 50

    Scheduler.run_due(DateTime.add(at, 1))
    done(c)
    assert %{sent: 2} = Campaigns.stats(scope(), c.id)
  end

  test "the estimate shows the real first recipient, the part count and the cost" do
    Settings.put(scope(), "price_micros", "8000")
    {list, [first | _]} = list_with(10)
    Audience.opt_out(first, "manual")
    est = Campaigns.estimate(scope(), "Hi {{first_name}} " <> String.duplicate("x", 160), list.id)
    assert est.preview =~ "Hi Person2 "
    assert %{segments: 2, encoding: :gsm7} = est.count
    assert est.counts == %{total: 10, subscribed: 9, opted_out: 1}
    assert est.cost_micros == 2 * 9 * 8000
    assert %{counts: %{total: 0}, cost_micros: 0} = Campaigns.estimate(scope(), "Hi", nil)
  end

  test "the list shows every campaign with its numbers; finished ones can be deleted" do
    {list, _} = list_with(3)
    {:ok, c} = Campaigns.launch(campaign(list))
    draft = campaign(list, %{name: "Draft"})
    assert {:error, "Cancel the campaign" <> _} = Campaigns.delete(Campaigns.get(scope(), c.id))
    {:ok, paused} = Campaigns.pause(Campaigns.get(scope(), c.id))
    assert {:error, "Cancel the campaign" <> _} = Campaigns.delete(paused)
    {:ok, _} = Campaigns.resume(paused)
    done(c)
    assert [%{campaign: %{name: "Draft"}, stats: %{total: 0}}, %{campaign: %{status: "completed"}, stats: %{sent: 3}}] = Campaigns.list(scope())
    assert :ok = Campaigns.delete(Campaigns.get(scope(), c.id))
    assert :ok = Campaigns.delete(draft)
    assert Campaigns.list(scope()) == []
    assert Repo.aggregate(Message, :count) == 0
    _ = Messaging
  end

  test "a message the carrier was too busy for when the campaign was cancelled is cancelled too, not left queued" do
    test = self()
    Fake.setup(test, fn _ ->
      send(test, {:holding, self()})
      receive do: (:go -> {:error, :transient, "503"})
    end)

    {list, _} = list_with(1)
    {:ok, c} = Campaigns.launch(campaign(list))
    assert_receive {:holding, carrier}
    {:ok, _} = Campaigns.cancel(c)
    send(carrier, :go)

    eventually(fn -> statuses(c.id) == %{"cancelled" => 1} end)
  end

  test "what a stale copy says never undoes what has happened since" do
    {list, _} = list_with(3)
    draft = campaign(list)
    {:ok, running} = Campaigns.launch(draft)
    done(running)

    # Copies read before it finished: another window, or a click that lost the race.
    assert {:error, "Only a running campaign can be paused."} = Campaigns.pause(running)
    assert {:error, "This campaign has already finished."} = Campaigns.cancel(running)
    assert {:error, "This campaign has already been started."} = Campaigns.launch(draft)
    assert Campaigns.get(scope(), draft.id).status == "completed"

    # And the other way round: a copy that says "draft" does not delete one that is sending.
    draft = campaign(list, %{rate_per_second: 1})
    {:ok, _} = Campaigns.launch(draft)
    assert {:error, "Cancel the campaign before deleting it."} = Campaigns.delete(draft)
    {:ok, _} = Campaigns.cancel(draft)
    assert :ok = Campaigns.delete(draft)
    assert Campaigns.get(scope(), draft.id) == nil
  end

  test "a campaign whose process died is picked up again, and a send that was never answered does not hold it open" do
    {list, _} = list_with(4)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 1}))
    # as if it had crashed too often to be restarted: still "running", with no process
    Runner.stop(c.id)
    refute Runner.running?(c.id)
    eventually(fn -> Campaigns.stats(scope(), c.id).sending == 0 end)

    now = DateTime.utc_now(:second)
    [old, recent | _] = Repo.all(from m in Message, where: m.campaign_id == ^c.id and m.status == "queued", order_by: m.id)
    Repo.update_all(from(m in Message, where: m.id == ^old.id), set: [status: "sending", updated_at: DateTime.add(now, -121)])
    Repo.update_all(from(m in Message, where: m.id == ^recent.id), set: [status: "sending", updated_at: DateTime.add(now, -20)])

    assert %{restarted: 1, lost: 1} = Scheduler.watch(now)
    assert Runner.running?(c.id)
    assert %{status: "failed", error: "The carrier never answered" <> _} = Repo.get(Message, old.id)
    assert Repo.get(Message, recent.id).status == "sending"
    assert %{restarted: 0, lost: 0} = Scheduler.watch(now)
  end

  test "a slow campaign does not make people who can be texted now wait behind a crowd who are asleep" do
    now = DateTime.utc_now()
    minute = now.hour * 60 + now.minute
    Settings.put(scope(), "default_timezone", "Etc/UTC")
    Settings.put(scope(), "quiet_start", to_string(max(minute - 120, 0)))
    Settings.put(scope(), "quiet_end", to_string(min(minute + 120, 1440)))

    {list, _} = list_with(400, "Night and day", %{timezone: "Etc/GMT+12"})
    {:ok, awake} = Audience.create_contact(scope(), %{phone: "4155550900", timezone: "Etc/UTC"}, list.id)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 1, quiet_hours: true}))

    phone = awake.phone
    assert_receive {:sms, %{to: ^phone}, _}
    assert {400, _} = Campaigns.waiting(scope(), c.id)
  end

  test "changing the sending hours lets go of people held under the old ones, but not of a retry's delay" do
    now = DateTime.utc_now()
    minute = now.hour * 60 + now.minute
    # shut now: a one-minute window that is not this one
    shut = if minute < 720, do: 1400, else: 10
    Settings.put(scope(), "default_timezone", "Etc/UTC")
    Settings.put(scope(), "quiet_start", to_string(shut))
    Settings.put(scope(), "quiet_end", to_string(shut + 1))

    {list, _} = list_with(3)
    {:ok, c} = Campaigns.launch(campaign(list, %{quiet_hours: true}))
    eventually(fn -> match?({3, _}, Campaigns.waiting(scope(), c.id)) end)
    [busy | _] = Campaigns.recipients(scope(), c.id)
    Repo.update_all(from(m in Message, where: m.id == ^busy.id), set: [error: "The carrier is busy (503)"])

    :ok = Settings.update(scope(), %{"workspace" => "Renamed"})
    refute_receive {:sms, _, _}, 150
    :ok = Settings.update(scope(), %{"quiet_start" => "0", "quiet_end" => "1440"})
    eventually(fn -> Campaigns.stats(scope(), c.id).sent == 2 end)
    assert Repo.get(Message, busy.id).status == "queued"
  end

  test "the forecast counts parts person by person, so names that need more are not a surprise on the bill" do
    {list, _} = list_with(3)
    {:ok, _} = Audience.create_contact(scope(), %{phone: "4155550201", first_name: "Łukasz"}, list.id)
    {:ok, _} = Audience.create_contact(scope(), %{phone: "4155550202", first_name: String.duplicate("Long", 20)}, list.id)
    {:ok, gone} = Audience.create_contact(scope(), %{phone: "4155550203", first_name: "Łucja"}, list.id)
    Audience.opt_out(gone, "manual")
    body = "Hi {{first_name}}, " <> String.duplicate("a", 100)

    f = Campaigns.forecast(scope(), [body], list.id)
    assert %{people: 5, parts: [{1, 3}, {2, 2}], usual: 1, unicode: 1, empty: 0} = f
    assert f.cost_micros == 7 * 8300
    # and that is what it comes to
    {:ok, c} = Campaigns.launch(campaign(list, %{body: body}))
    done(c)
    assert Campaigns.stats(scope(), c.id).cost_micros == f.cost_micros

    # Two versions: each person at the dearer one. Nobody at all: nothing.
    assert Campaigns.forecast(scope(), ["Hi", body], list.id).cost_micros == f.cost_micros
    {:ok, empty} = Audience.create_list(scope(), %{name: "Empty"})
    assert %{people: 0, parts: [], cost_micros: 0} = Campaigns.forecast(scope(), [body], empty.id)
    assert %{empty: 5, parts: []} = Campaigns.forecast(scope(), ["{{company}}"], list.id)
  end

  test "a STOP that arrives while a batch is being worked through still wins" do
    {list, [c]} = list_with(1)
    test = self()

    # Runs in the sending process right after it has read who is next, before it hands anything over.
    :telemetry.attach("late-stop", [:volley, :repo, :query], fn _, _, meta, _ ->
      if meta.source == "contacts" and self() != test and Process.get(:"$initial_call") |> inspect() =~ "Runner" and !Process.put(:late_stop, true) do
        Audience.opt_out(c, "keyword")
        send(test, :stopped)
      end
    end, nil)

    on_exit(fn -> :telemetry.detach("late-stop") end)
    {:ok, campaign} = Campaigns.launch(campaign(list))
    assert_receive :stopped
    done(campaign)
    refute_received {:sms, _, _}
    assert %{status: "skipped", error: "Opted out" <> _} = Repo.one(from m in Volley.Message, where: m.campaign_id == ^campaign.id)
  end

  test "a campaign edited in another window in the moment it starts goes out as edited" do
    {list, _} = list_with(2)
    c = campaign(list, %{body: "Old words"})
    test = self()

    # Runs between the messages being written out and the campaign being claimed.
    :telemetry.attach("late-edit", [:volley, :repo, :query], fn _, _, meta, _ ->
      if self() == test and meta.source == "contacts" and meta.query =~ "ORDER BY" and !Process.put(:late_edit, true), do: Repo.update_all(from(x in Volley.Campaign, where: x.id == ^c.id), set: [body: "New words"])
    end, nil)

    on_exit(fn -> :telemetry.detach("late-edit") end)
    {:ok, _} = Campaigns.launch(c)
    assert Process.get(:late_edit)
    for _ <- 1..2, do: assert_receive({:sms, %{body: "New words"}, _})
  end

  test "a scheduled campaign started by hand just as it falls due is not cancelled by the schedule" do
    {list, _} = list_with(3)
    at = DateTime.add(DateTime.utc_now(:second), 60)
    {:ok, c} = Campaigns.create(scope(), %{name: "Sale", body: "Hi", list_id: list.id, scheduled_at: at, quiet_hours: false, rate_per_second: 1})
    test = self()

    # The click lands after the schedule has read the campaign and before it starts it.
    :telemetry.attach("click", [:volley, :repo, :query], fn _, _, meta, _ ->
      if self() == test and meta.source == "contacts" and !Process.put(:clicked, true), do: {:ok, _} = Campaigns.launch(c)
    end, nil)

    on_exit(fn -> :telemetry.detach("click") end)
    ExUnit.CaptureLog.capture_log(fn -> Scheduler.run_due(DateTime.add(at, 1)) end)
    assert Process.get(:clicked)
    assert %{status: "running", stop_reason: nil} = Campaigns.get(scope(), c.id)
    assert Campaigns.stats(scope(), c.id).cancelled == 0
  end

  test "trouble with one scheduled campaign holds up neither the others nor the schedule" do
    {list, _} = list_with(1)
    at = DateTime.add(DateTime.utc_now(:second), 60)
    [bad, good] = for n <- ["Bad", "Good"], do: elem(Campaigns.create(scope(), %{name: n, body: n, list_id: list.id, scheduled_at: at, quiet_hours: false}), 1)
    Repo.query!("CREATE TRIGGER trouble BEFORE INSERT ON messages WHEN NEW.body = 'Bad' BEGIN SELECT RAISE(ABORT, 'disk trouble'); END")

    log = ExUnit.CaptureLog.capture_log(fn -> Scheduler.run_due(DateTime.add(at, 1)) end)
    assert log =~ "starting campaign #{bad.id} failed, and will be tried again"
    done(good)
    assert Campaigns.get(scope(), bad.id).status == "scheduled"

    # And when the database itself cannot be read, the tick survives it.
    Repo.query!("ALTER TABLE campaigns RENAME TO elsewhere")
    assert ExUnit.CaptureLog.capture_log(fn -> assert {:noreply, nil} = Scheduler.handle_info(:tick, nil) end) =~ "looking after running campaigns failed"
  end

  test "a campaign that keeps crashing does not take the others down with it" do
    {list, _} = list_with(3)
    [bad, good] = for _ <- 1..2, do: elem(Campaigns.launch(campaign(list, %{rate_per_second: 1})), 1)
    pid = fn c -> [{pid, _}] = Registry.lookup(Volley.Campaigns.Registry, c.id); pid end
    before = pid.(good)

    for _ <- 1..6 do
      dying = pid.(bad)
      # Killed between two ticks: in the middle of a query it would take the test's database connection with it.
      :sys.suspend(dying)
      Process.exit(dying, :kill)
      eventually(fn -> not Process.alive?(dying) and not Runner.running?(bad.id) end)
      Scheduler.watch()
      assert Runner.running?(bad.id)
    end

    assert pid.(good) == before
  end

  test "a carrier that refuses the account pauses the campaign instead of failing the whole list" do
    Fake.setup(self(), fn _ -> {:error, :account, "Authenticate (Twilio 20003)"} end)
    {list, _} = list_with(5)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 2}))
    eventually(fn -> Campaigns.get(scope(), c.id).status == "paused" and Campaigns.stats(scope(), c.id).queued == 5 end)
    assert Campaigns.get(scope(), c.id).stop_reason == "Fake refused the account: Authenticate (Twilio 20003)"

    # Put right, it carries on with everyone, and the reason is gone.
    Fake.setup(self())
    {:ok, c} = Campaigns.set_rate(Campaigns.get(scope(), c.id), 100)
    {:ok, c} = Campaigns.resume(c)
    assert c.stop_reason == nil
    done(c)
    assert %{sent: 5, failed: 0} = Campaigns.stats(scope(), c.id)
  end
end
