defmodule Volley.MessagingTest do
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  alias Volley.{Audience, Messaging, Campaigns, Message, Settings}
  alias Volley.Carrier.Fake

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    :ok
  end

  defp sent_campaign(n \\ 1) do
    {list, contacts} = list_with(n)
    c = campaign(list)
    {:ok, c} = Campaigns.launch(c)
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    {c, contacts}
  end

  test "STOP unsubscribes, is answered once, and is credited to the campaign it answers" do
    {c, [contact]} = sent_campaign()
    assert_receive {:sms, %{to: "+14155550101", body: "Hi Person1"}, {:ok, _}}

    {:ok, inbound} = Messaging.receive_inbound(scope(), "+1 (415) 555-0101", " Stop. ")
    assert inbound.campaign_id == c.id
    assert_receive {:sms, %{to: "+14155550101", body: "You are unsubscribed" <> _, kind: "auto"}, _}

    contact = Audience.get_contact(scope(), contact.id)
    assert %{status: "opted_out", opt_out_source: source, unread: 1} = contact
    assert source == "campaign:#{c.id}"
    assert %{replied: 0, opted_out: 1} = Campaigns.stats(scope(), c.id)
    assert {:error, "This person has opted out" <> _} = Messaging.send_reply(contact, "one more thing")
    refute_receive {:sms, _, _}, 100

    # A second STOP is kept in the thread but gets no second confirmation.
    {:ok, _} = Messaging.receive_inbound(scope(), "+14155550101", "STOP")
    refute_receive {:sms, _, _}, 100
    assert %{status: "opted_out", opt_out_source: ^source, unread: 2} = Audience.get_contact(scope(), contact.id)
  end

  test "deleting a campaign removes its report but keeps the replies it drew and the opt-out" do
    {c, [contact]} = sent_campaign()
    {:ok, _} = Messaging.receive_inbound(scope(), contact.phone, "Is this still on?")
    {:ok, _} = Messaging.receive_inbound(scope(), contact.phone, "STOP")
    assert_receive {:sms, %{kind: "auto"}, _}
    eventually(fn -> Repo.get_by(Message, contact_id: contact.id, kind: "auto").status == "sent" end)

    assert Campaigns.delete(Campaigns.get(scope(), c.id)) == :ok

    assert [%{body: "Is this still on?", campaign_id: nil}, %{body: "STOP"}, %{kind: "auto"}] = Messaging.thread(scope(), contact.id)
    assert [%{last: "You are unsubscribed" <> _}] = Messaging.conversations(scope())
    assert Audience.get_contact(scope(), contact.id).status == "opted_out"
  end

  test "an opted-out contact is skipped by later campaigns and START brings them back" do
    {list, [a, _b]} = list_with(2)
    Messaging.receive_inbound(scope(), a.phone, "unsubscribe")
    assert_receive {:sms, %{kind: "auto"}, _}

    {:ok, c} = Campaigns.launch(campaign(list))
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    assert_receive {:sms, %{to: "+14155550102"}, _}
    refute_receive {:sms, %{to: "+14155550101"}, _}, 100
    assert %{skipped: 1} = Campaigns.stats(scope(), c.id)

    Messaging.receive_inbound(scope(), a.phone, "START")
    assert_receive {:sms, %{body: "You are subscribed again" <> _}, _}
    assert Audience.get_contact(scope(), a.id).status == "subscribed"
  end

  test "YES or START from someone who never opted out is an ordinary reply, not answered automatically" do
    {c, [contact]} = sent_campaign()
    assert_receive {:sms, %{kind: "campaign"}, _}

    {:ok, inbound} = Messaging.receive_inbound(scope(), contact.phone, "Yes")
    assert inbound.campaign_id == c.id
    {:ok, _} = Messaging.receive_inbound(scope(), contact.phone, "START")
    refute_receive {:sms, _, _}, 100
    assert %{status: "subscribed", unread: 2} = Audience.get_contact(scope(), contact.id)
    assert %{replied: 1} = Campaigns.stats(scope(), c.id)
  end

  test "HELP gets the help text and changes nothing; ordinary words do nothing automatic" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    Messaging.receive_inbound(scope(), c.phone, "help")
    assert_receive {:sms, %{body: "Reply STOP to unsubscribe" <> _}, _}
    Messaging.receive_inbound(scope(), c.phone, "please stop by on Friday")
    refute_receive {:sms, _, _}, 100
    assert %{status: "subscribed", unread: 2} = Audience.get_contact(scope(), c.id)
  end

  test "a text from an unknown number creates a contact and a conversation" do
    assert {:ok, _} = Messaging.receive_inbound(scope(), "2125550199", "Is this Northwind?")
    assert [%{contact: %{phone: "+12125550199", unread: 1}, last: "Is this Northwind?", last_direction: "inbound"}] = Messaging.conversations(scope())
    assert Messaging.unread_count(scope()) == 1
    contact = Audience.get_contact_by_phone(scope(), "+12125550199")
    Messaging.mark_read(scope(), contact.id)
    assert Messaging.unread_count(scope()) == 0
    assert {:error, "sender" <> _} = Messaging.receive_inbound(scope(), "not-a-number", "hi")
  end

  test "someone who opted out and was deleted is still opted out when they write again, until they text START" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    Audience.opt_out(c, "manual")
    Audience.delete_contact(scope(), c.id)

    {:ok, _} = Messaging.receive_inbound(scope(), "+14155550150", "hello again")
    contact = Audience.get_contact_by_phone(scope(), "+14155550150")
    assert contact.status == "opted_out"
    assert {:error, "This person has opted out" <> _} = Messaging.send_reply(contact, "welcome back")

    {:ok, _} = Messaging.receive_inbound(scope(), "+14155550150", "START")
    assert_receive {:sms, %{body: "You are subscribed again" <> _}, _}
    assert Audience.get_contact(scope(), contact.id).status == "subscribed"
    assert Audience.suppressed_count(scope()) == 0
  end

  test "a reply from the inbox is sent, priced and shown in the thread" do
    Settings.put(scope(), "price_micros", "10000")
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    Messaging.receive_inbound(scope(), c.phone, "Do you ship to Canada?")
    {:ok, m} = Messaging.send_reply(c, "  Yes, we do!  ")
    assert_receive {:sms, %{to: "+14155550150", body: "Yes, we do!", kind: "reply"}, _}
    eventually(fn -> Repo.get(Message, m.id).status == "sent" end)
    assert :ok = Messaging.record_status(m.id, "delivered", nil)
    assert [%{direction: "inbound"}, %{direction: "outbound", status: "delivered", cost_micros: 10000}] = Messaging.thread(scope(), c.id)
    assert {:error, "Write a message first."} = Messaging.send_reply(c, "   ")
  end

  test "receipts: delivered and failed are final, and a late or repeated receipt changes nothing" do
    {c, _} = sent_campaign(2)
    [m1, m2] = Repo.all(from m in Message, where: m.campaign_id == ^c.id, order_by: m.id)
    assert :ok = Messaging.record_status(m1.id, "delivered", nil)
    assert :ignored = Messaging.record_status(m1.id, "failed", "late")
    assert :ok = Messaging.record_status(m2.id, "failed", "Landline")
    assert :ignored = Messaging.record_status(m2.id, "delivered", nil)
    assert :ignored = Messaging.record_status(999_999, "delivered", nil)
    assert %{delivered: 1, failed: 1} = Campaigns.stats(scope(), c.id)
    assert [{"Landline", 1}] = Campaigns.failure_reasons(scope(), c.id)
  end

  test "a direct reply is retried when the carrier is busy, then gives up with the reason" do
    Fake.setup(self(), fn _ -> {:error, :transient, "503"} end)
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    {:ok, m} = Messaging.send_reply(c, "hello")
    m = eventually(fn -> x = Repo.get(Message, m.id); x.status == "failed" && x end)
    assert m.attempts == 4
    assert m.error == "Gave up after 4 tries. Last answer: 503"
    for _ <- 1..4, do: assert_receive({:sms, _, _})
    refute_receive {:sms, _, _}, 50
  end

  test "a reply waiting for a busy carrier is dropped when the person opts out or is deleted meanwhile" do
    {:ok, out} = Audience.create_contact(scope(), %{phone: "4155550150"})
    {:ok, gone} = Audience.create_contact(scope(), %{phone: "4155550151"})

    # The carrier is busy the first time, and by the time it is asked again things have changed.
    Fake.setup(self(), fn %{to: to} ->
      if to == out.phone, do: Audience.opt_out(out, "manual"), else: Audience.delete_contact(scope(), gone.id)
      {:error, :transient, "503"}
    end)

    {:ok, m} = Messaging.send_reply(out, "still there?")
    m = eventually(fn -> x = Repo.get(Message, m.id); x.status == "failed" && x end)
    assert %{attempts: 1, error: "Not sent: they opted out while this was waiting to go"} = m
    {:ok, _} = Messaging.send_reply(gone, "still there?")

    for _ <- 1..2, do: assert_receive({:sms, _, _})
    refute_receive {:sms, _, _}, 100
  end

  test "a reply waiting for a busy carrier stays in the conversation, and a restart says it was not sent" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    {:ok, _} = Messaging.receive_inbound(scope(), c.phone, "Are you open?")
    # what a restart finds: tried once, waiting for its second try
    m = Repo.insert!(%Message{account_id: c.account_id, contact_id: c.id, direction: "outbound", kind: "reply", body: "Until six", status: "queued", attempts: 1, error: "503"})
    assert [%{kind: "inbound"}, %{body: "Until six", status: "queued"}] = Messaging.thread(scope(), c.id)
    assert [%{last: "Until six", last_direction: "outbound"}] = Messaging.conversations(scope())

    assert %{unsent: 1, interrupted: 0} = Volley.Campaigns.Scheduler.recover()
    assert %{status: "failed", error: "Not sent: Volley restarted while the carrier was busy"} = Repo.get(Message, m.id)
  end

  test "a receipt settles a message that was marked failed because nobody knew whether it had gone" do
    {c, _} = sent_campaign(1)
    m = Repo.one(from m in Message, where: m.campaign_id == ^c.id)
    Repo.update_all(from(x in Message, where: x.id == ^m.id), set: [status: "failed", error: "Interrupted by a restart: it may or may not have been sent", sent_at: nil, cost_micros: 0])

    assert :ignored = Messaging.record_status(m.id, "failed", "late")
    assert :ok = Messaging.record_status(m.id, "delivered", nil)
    assert %{status: "delivered", error: nil, cost_micros: 8300, sent_at: %DateTime{}} = Repo.get(Message, m.id)
    assert %{delivered: 1, failed: 0} = Campaigns.stats(scope(), c.id)
  end

  test "someone the carrier refuses because they opted out there is opted out here, and skipped from then on" do
    Fake.setup(self(), fn _ -> {:error, :opted_out, "Attempt to send to unsubscribed recipient"} end)
    {c, [contact]} = sent_campaign(1)
    assert [{"Attempt to send to unsubscribed recipient", 1}] = Campaigns.failure_reasons(scope(), c.id)
    assert %{status: "opted_out", opt_out_source: "carrier"} = Audience.get_contact(scope(), contact.id)
    assert {:error, "This person has opted out" <> _} = Messaging.send_reply(contact, "hello")
  end

  test "the same reply twice in a row is sent once, unless the first one failed" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    {:ok, m} = Messaging.send_reply(c, "On our way")
    assert {:error, "You sent them exactly that a moment ago" <> _} = Messaging.send_reply(c, "On our way ")
    assert {:ok, _} = Messaging.send_reply(c, "On our way!")
    eventually(fn -> Repo.get(Message, m.id).status == "sent" end)

    :ok = Messaging.record_status(m.id, "failed", "Unreachable")
    assert {:ok, _} = Messaging.send_reply(c, "On our way")
  end

  test "a STOP that could not be recorded is not half taken in: delivered again, it still opts them out" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550150"})
    Repo.query!("CREATE TRIGGER trouble BEFORE UPDATE OF status ON contacts BEGIN SELECT RAISE(ABORT, 'disk trouble'); END")
    assert_raise Exqlite.Error, fn -> Messaging.receive_inbound(scope(), c.phone, "STOP", id: "SM1") end
    assert Messaging.thread(scope(), c.id) == []

    Repo.query!("DROP TRIGGER trouble")
    {:ok, _} = Messaging.receive_inbound(scope(), c.phone, "STOP", id: "SM1")
    assert Audience.get_contact(scope(), c.id).status == "opted_out"
    assert_receive {:sms, %{kind: "auto"}, _}
  end

  test "a receipt that overtakes the carrier's own answer keeps its reason" do
    Fake.setup(self(), fn %{ref: ref} ->
      :ok = Messaging.record_status(ref, "failed", "Landline")
      {:ok, "QUICK"}
    end)

    {c, _} = sent_campaign(1)
    assert [{"Landline", 1}] = eventually(fn -> case Repo.one(from m in Message, where: m.campaign_id == ^c.id) do %{carrier_id: "QUICK"} -> Campaigns.failure_reasons(scope(), c.id); _ -> nil end end)
    assert %{failed: 1, cost_micros: 8300} = Campaigns.stats(scope(), c.id)
  end

  test "the carrier's answer is recorded whole or not at all" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550151"})
    m = Repo.insert!(%Message{account_id: c.account_id, contact_id: c.id, direction: "outbound", kind: "reply", body: "Hi", status: "sending", attempts: 1})
    Repo.query!("CREATE TRIGGER trouble BEFORE UPDATE OF status ON messages WHEN NEW.status = 'sent' BEGIN SELECT RAISE(ABORT, 'disk trouble'); END")
    assert_raise Exqlite.Error, fn -> Messaging.dispatch(m, c.phone, 8300) end
    assert %{status: "sending", sent_at: nil, carrier_id: nil, cost_micros: 0} = Repo.get(Message, m.id)
  end
end
