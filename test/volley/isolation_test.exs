defmodule Volley.IsolationTest do
  # Two businesses on one server. Nothing one does may show, change or count what the other has.
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  alias Volley.{Accounts, Audience, Campaigns, Contact, Events, Export, Message, Messaging, Settings, Stats}
  alias Volley.Accounts.Scope
  alias Volley.Campaigns.{AB, Runner, Scheduler}
  alias Volley.Carrier.Fake

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
  end

  # The other business, with one of everything.
  defp rival do
    rival = other_scope()

    as(rival, fn ->
      {list, [contact | _] = contacts} = list_with(4, "Rival list", %{company: "Rival Ltd", tags: ["secret"]})
      {:ok, c} = Campaigns.launch(campaign(list, %{name: "Rival sale", ab_test: true, body_b: "Hey?", ab_sample_percent: 50, ab_wait_minutes: 60, ab_fallback: "ask"}))
      eventually(fn -> Campaigns.get(rival, c.id).ab_phase == "waiting" end)
      {:ok, _} = Messaging.receive_inbound(rival, contact.phone, "rival secret words")
      draft = campaign(list, %{name: "Rival draft"})
      %{scope: rival, list: list, contact: contact, contacts: contacts, campaign: Campaigns.get(rival, c.id), draft: draft}
    end)
  end

  # Everything stored for an account, as the database has it.
  defp snapshot(scope) do
    for table <- ~w(contacts lists campaigns messages settings suppressions), into: %{} do
      {table, Repo.query!("SELECT * FROM #{table} WHERE account_id = ? ORDER BY 1, 2", [scope.account_id]).rows}
    end
    |> Map.put("list_members", Repo.query!("SELECT m.* FROM list_members m JOIN lists l ON l.id = m.list_id WHERE l.account_id = ? ORDER BY 1, 2", [scope.account_id]).rows)
  end

  test "nothing of another account can be found, counted or read, by id, number or search" do
    r = rival()
    me = scope()
    {id, cid, lid} = {r.campaign.id, r.contact.id, r.list.id}

    assert Audience.lists(me) == []
    assert Audience.get_list(me, lid) == nil
    assert Audience.list_counts(me, lid).total == 0
    assert Audience.sample_contact(me, lid) == nil
    assert Audience.get_contact(me, cid) == nil
    assert Audience.get_contact_by_phone(me, r.contact.phone) == nil
    assert Audience.contact_lists(me, cid) == []
    for opts <- [%{}, %{list_id: lid}, %{q: "Rival"}, %{q: "secret"}, %{q: "555"}, %{status: "subscribed"}] do
      assert Audience.count_contacts(me, opts) == 0
      assert Audience.contacts(me, opts) == []
      assert Audience.contacts_after(me, opts, 0, 50) == []
      assert me |> Export.contacts(opts) |> Enum.join() |> String.split("\n", trim: true) |> length() == 1
    end
    assert Audience.status_counts(me).all == 0
    assert Audience.suppressed_count(me) == 0

    assert Campaigns.list(me) == []
    assert Campaigns.get(me, id) == nil
    assert Campaigns.scheduled_for(me, lid) == []
    assert Campaigns.recipients(me, id) == []
    assert Campaigns.failure_reasons(me, id) == []
    assert me |> Campaigns.throughput(id) |> inspect() == me |> Campaigns.throughput(0) |> inspect()
    assert Campaigns.stats(me, id) == Campaigns.stats(me, 0)
    assert Campaigns.waiting(me, id) == Campaigns.waiting(me, 0)
    assert Campaigns.forecast(me, ["Hi"], lid) == Campaigns.forecast(me, ["Hi"], 0)
    assert AB.figures(me, id) == AB.figures(me, 0)
    assert AB.held(me, id) == 0
    assert AB.others(me, id) == 0

    assert Messaging.conversations(me) == []
    assert Messaging.conversations(me, %{q: "rival secret"}) == []
    assert Messaging.thread(me, cid) == []
    assert Messaging.unread_count(me) == 0
    assert %{sent: 0, replied: 0} = Stats.overview(me, 30)
    assert Stats.daily(me, 14, "Etc/UTC") |> Enum.all?(&(inspect(&1) =~ ~r/0/ and not (inspect(&1) =~ ~r/sent: [1-9]/)))

    # The same questions from their own side do have answers, so the silence above means something.
    assert Audience.count_contacts(r.scope, %{q: "Rival"}) == 4
    assert AB.held(r.scope, id) == 2
    assert Messaging.unread_count(r.scope) == 1
    assert [_] = Messaging.conversations(r.scope, %{q: "rival secret"})
  end

  test "nothing of another account can be changed through its ids" do
    r = rival()
    me = scope()
    {:ok, mine} = Audience.create_contact(me, %{phone: "+14155559999"})
    before = snapshot(r.scope)

    assert {:error, _} = Audience.update_list(me, r.list.id, %{name: "Taken"})
    Audience.delete_list(me, r.list.id)
    Audience.delete_contact(me, r.contact.id)
    Messaging.mark_read(me, r.contact.id)
    Campaigns.halt(me, r.campaign.id, "stopped")
    Campaigns.recheck_hours(me)
    assert_raise Ecto.NoResultsError, fn -> Audience.add_to_list(me, r.list.id, [mine.id]) end
    # My list, their person: the database itself refuses.
    {:ok, list} = Audience.create_list(me, %{name: "Mine"})
    assert_raise Exqlite.Error, ~r/different accounts/, fn -> Audience.add_to_list(me, list.id, [r.contact.id]) end
    # A list of theirs ticked on my contact is passed over.
    assert {:ok, _} = Audience.update_contact(mine, %{first_name: "A"}, [r.list.id, list.id])
    assert [%{name: "Mine"}] = Audience.contact_lists(me, mine.id)
    assert {:error, %{errors: [list_id: _]}} = Campaigns.create(me, %{name: "Mine", body: "Hi", list_id: r.list.id})
    assert {:error, _} = Campaigns.update(campaign(list), %{list_id: r.list.id})

    assert snapshot(r.scope) == before
  end

  test "the same number, list name and import can exist in both, each with its own opt-out" do
    r = rival()
    me = scope()
    {:ok, headers, rows} = Audience.read_csv(me, "Name,Phone\nAmara,#{r.contact.phone}\n")
    plan = Audience.plan_import(me, rows, Audience.guess_mapping(me, headers, rows))
    assert %{new: 1, existing: 0} = plan
    {:ok, list} = Audience.create_list(me, %{name: "Rival list"})
    Audience.run_import(me, plan, list.id)
    ours = Audience.get_contact_by_phone(me, r.contact.phone)
    assert ours.id != r.contact.id

    {:ok, _} = Messaging.receive_inbound(me, ours.phone, "STOP")
    assert Audience.get_contact(me, ours.id).status == "opted_out"
    assert Audience.get_contact(r.scope, r.contact.id).status == "subscribed"
    # Nor does a number one business deleted after it opted out hold for the other.
    Audience.delete_contact(me, ours.id)
    assert {Audience.suppressed_count(me), Audience.suppressed_count(r.scope)} == {1, 0}
    {:ok, third} = Audience.create_contact(other_scope("third@example.com"), %{phone: r.contact.phone})
    assert third.status == "subscribed"
  end

  test "settings are each account's own" do
    me = scope()
    r = other_scope()
    :ok = Settings.update(me, %{"workspace" => "Mine now", "default_country" => "GB", "price_micros" => "1"})
    assert Settings.get(r, "workspace") == "Other business"
    assert Settings.get(r, "default_country") == "US"
    assert Settings.price_micros(r) == 8300
    assert {:ok, %{phone: "+447911123456"}} = Audience.create_contact(me, %{phone: "07911 123456"})
    assert {:error, _} = Audience.create_contact(r, %{phone: "07911 123456"})
  end

  test "a running campaign sends only to its own account's people, at its own pace and within its own hours" do
    me = scope()
    r = other_scope()
    # One side may text at any hour. The other's hours are half a day away.
    %{hour: h} = DateTime.utc_now()
    far = rem(h + 12, 24) * 60
    :ok = Settings.update(r, %{"quiet_start" => "0", "quiet_end" => "1440", "default_timezone" => "Etc/UTC"})
    :ok = Settings.update(me, %{"quiet_start" => "#{far}", "quiet_end" => "#{far + 30}", "default_timezone" => "Etc/UTC"})
    {mine, _} = list_with(3, "Same name", %{first_name: "Mine"})
    c1 = campaign(mine, %{rate_per_second: 1, body: "from me"})
    c2 = as(r, fn -> {theirs, _} = list_with(3, "Same name", %{first_name: "Theirs"}); campaign(theirs, %{body: "from them", quiet_hours: true}) end)
    asleep = campaign(mine, %{quiet_hours: true})
    {:ok, _} = Campaigns.launch(c1)
    {:ok, _} = Campaigns.launch(c2)
    {:ok, _} = Campaigns.launch(asleep)

    # The quick one finishes without waiting for, or using up, the slow one's allowance.
    eventually(fn -> Campaigns.get(r, c2.id).status == "completed" end)
    assert Campaigns.get(me, c1.id).status == "running"
    eventually(fn -> Campaigns.get(me, c1.id).status == "completed" end)
    assert statuses(asleep.id) == %{"queued" => 3}
    assert {3, _} = Campaigns.waiting(me, asleep.id)

    for {c, s} <- [{c1, me}, {c2, r}] do
      messages = Repo.all(Ecto.Query.from(m in Message, where: m.campaign_id == ^c.id, preload: :contact))
      assert length(messages) == 3
      assert Enum.all?(messages, &(&1.account_id == s.account_id and &1.contact.account_id == s.account_id and &1.status == "sent"))
    end
  end

  test "the scheduler starts, recovers and revives everyone's campaigns, each within its account" do
    at = DateTime.add(DateTime.utc_now(:second), 3600)
    r = other_scope()
    make = fn -> {list, _} = list_with(2); campaign(list, %{scheduled_at: at, rate_per_second: 1}) end
    c1 = make.()
    c2 = as(r, make)
    Scheduler.run_due(DateTime.add(at, 1))
    assert Campaigns.get(scope(), c1.id).status == "running"
    assert Campaigns.get(r, c2.id).status == "running"

    for c <- [c1, c2], do: Runner.stop(c.id)
    assert %{restarted: 2} = Scheduler.watch()
    for c <- [c1, c2], do: Runner.stop(c.id)
    assert %{resumed: 2} = Scheduler.recover()
    for c <- [c1, c2], do: eventually(fn -> statuses(c.id) == %{"sent" => 2} end)
  end

  test "a page is told only of its own account's changes" do
    me = scope()
    Events.subscribe(me, ~w(audience campaigns inbox nav))
    r = rival()
    Settings.put(r.scope, "workspace", "Renamed")
    Audience.opt_out(r.contact, "manual")
    {:ok, _} = Messaging.send_reply(Audience.get_contact(r.scope, hd(tl(r.contacts)).id), "Hello")
    Campaigns.cancel(r.campaign)
    Campaigns.delete(r.draft)
    quiesce()
    # The fake carrier's own reports come to the test too; everything else would be a leak.
    assert {:messages, got} = Process.info(self(), :messages)
    assert Enum.reject(got, &match?({:sms, _, _}, &1)) == []

    {:ok, _} = Audience.create_contact(me, %{phone: "+14155559999"})
    assert_receive :audience_changed
    Settings.put(me, "workspace", "Mine")
    assert_receive :renamed
  end

  test "a receipt or reply finds its account from what is stored" do
    r = rival()
    me = scope()
    [m | _] = Repo.all(Ecto.Query.from(m in Message, where: m.contact_id == ^r.contact.id and m.kind == "campaign"))
    assert Messaging.scope_of(m.id) == Scope.for_id(r.scope.account_id)
    assert Messaging.scope_of(0) == nil
    assert Messaging.record_status(0, "delivered", nil) == :ignored
    {:ok, inbound} = Messaging.receive_inbound(me, r.contact.phone, "hello", id: "SM1")
    assert inbound.account_id == me.account_id
    assert inbound.campaign_id == nil
    # The carrier's id for a text is looked for among the account's own.
    {:ok, theirs} = Messaging.receive_inbound(r.scope, r.contact.phone, "hello", id: "SM1")
    assert theirs.id != inbound.id
  end

  test "a live carrier serves only the account that holds it" do
    Application.put_env(:volley, :carrier, Volley.Carrier.Twilio)
    test = self()
    Application.put_env(:volley, Volley.Carrier.Twilio, account_sid: "ACtest", auth_token: "t", from: "+15005550006", req_options: [plug: fn conn -> send(test, :called); Req.Test.json(conn, %{"sid" => "SM1"}) end])
    on_exit(fn -> Application.put_env(:volley, :carrier, Fake); Application.delete_env(:volley, Volley.Carrier.Twilio) end)

    refute Volley.Carrier.simulated?(scope())
    assert Volley.Carrier.simulated?(other_scope())
    assert Volley.Carrier.simulated?(Scope.for_account(Accounts.demo_account()))

    message = %{to: "+14155550101", body: "Hi", ref: 0, kind: "reply"}
    for _ <- 1..3, do: Volley.Carrier.send_sms(other_scope(), message)
    refute_received :called
    Volley.Carrier.send_sms(scope(), message)
    assert_received :called
  end

  describe "the two guards underneath" do
    test "a query that does not say whose rows it means is refused" do
      for table <- Volley.Repo.owned_tables() do
        q = Ecto.Query.from(x in table, select: count())
        assert_raise ArgumentError, ~r/does not say whose rows/, fn -> Volley.Repo.one(q) end
        assert_raise ArgumentError, fn -> Volley.Repo.one(q, account_id: nil) end
        assert_raise ArgumentError, fn -> Volley.Repo.delete_all(Ecto.Query.from(x in table)) end
        assert Volley.Repo.one(q, account_id: 1) == 0
      end

      assert_raise ArgumentError, fn -> Volley.Repo.all(Ecto.Query.from(s in Ecto.Query.subquery(Contact), select: s.id)) end
    end

    test "every table that holds an account's data is guarded" do
      %{rows: tables} = Repo.query!("SELECT m.name FROM sqlite_master m JOIN pragma_table_info(m.name) c ON c.name = 'account_id' WHERE m.type = 'table' ORDER BY 1")
      assert List.flatten(tables) -- ["account_sessions"] == Enum.sort(Volley.Repo.owned_tables())
      # What is left either has no account's data or, like list_members, points at rows that do.
      %{rows: rest} = Repo.query!("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY 1")
      assert List.flatten(rest) -- List.flatten(tables) == ["accounts", "list_members", "schema_migrations"]
    end

    test "only the scheduler, and finding whose a message is, look across accounts" do
      uses =
        for file <- Path.wildcard("lib/**/*.ex"), file != "lib/volley/repo.ex", line <- file |> File.read!() |> String.split("\n"), line =~ "account_id: :any", not (line =~ "`account_id: :any`"), do: {file, String.trim(line)}

      assert [{"lib/volley/campaigns/scheduler.ex", "@everyone [account_id: :any]"}, {"lib/volley/messaging.ex", "account_id = Repo.one(from(m in Message, where: m.id == ^ref, select: m.account_id)" <> _}] = Enum.sort(uses)
    end

    test "the database refuses rows without an account, rows that change theirs, and rows that mix two" do
      r = rival()
      {list, [c | _]} = list_with(1)
      mine = campaign(list)
      now = "2027-01-01T00:00:00"

      refused = fn sql, params, why -> assert_raise Exqlite.Error, why, fn -> Repo.query!(sql, params) end end
      refused.("INSERT INTO lists (name, inserted_at, updated_at) VALUES ('x', ?, ?)", [now, now], ~r/lists.account_id is missing/)
      refused.("UPDATE contacts SET account_id = ? WHERE id = ?", [r.scope.account_id, c.id], ~r/cannot change/)
      refused.("INSERT INTO list_members (list_id, contact_id) VALUES (?, ?)", [list.id, r.contact.id], ~r/different accounts/)
      refused.("UPDATE campaigns SET list_id = ? WHERE id = ?", [r.list.id, mine.id], ~r/different accounts/)
      refused.("UPDATE messages SET contact_id = ? WHERE contact_id = ?", [c.id, r.contact.id], ~r/different account/)
    end
  end
end
