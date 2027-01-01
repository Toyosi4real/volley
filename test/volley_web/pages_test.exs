defmodule VolleyWeb.PagesTest do
  use VolleyWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Volley.TestHelpers
  import Ecto.Query
  alias Volley.EveryRepo, as: Repo
  alias Volley.{Audience, Campaigns, Messaging, Settings}
  alias Volley.Carrier.Fake

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    :ok
  end

  defp finished(n \\ 3) do
    {list, contacts} = list_with(n, "Spring list")
    c = campaign(list, %{name: "Spring sale"})
    {:ok, c} = Campaigns.launch(c)
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    {c, list, contacts}
  end

  test "every page renders with no data at all", %{conn: conn} do
    for path <- ~w(/ /campaigns /campaigns/new /contacts /inbox /settings) do
      assert {:ok, _view, html} = live(conn, path)
      assert html =~ "Volley"
    end
  end

  test "every page renders with data", %{conn: conn} do
    {c, _list, [first | _]} = finished()
    Messaging.receive_inbound(scope(), first.phone, "Is this still on?")

    {:ok, _, html} = live(conn, "/")
    assert html =~ "Spring sale"
    assert html =~ "Is this still on?"

    {:ok, view, html} = live(conn, "/campaigns")
    assert html =~ "Spring sale"
    assert html =~ "Completed"
    # The current page and the chosen filter are marked for screen readers, not only by colour.
    assert view |> element(~s(nav[aria-label="Main"] a[aria-current="page"])) |> render() =~ "Campaigns"
    assert view |> element(~s(nav.tabs a[aria-current="true"])) |> render() =~ "All"

    {:ok, _, html} = live(conn, "/campaigns/#{c.id}")
    assert html =~ "Hi {{first_name|there}}"
    assert html =~ "Person1"

    {:ok, view, html} = live(conn, "/contacts")
    assert html =~ "Spring list"
    assert html =~ "(415) 555-0101"
    assert view |> element(~s(.seg button[aria-pressed="true"])) |> render() =~ "All"
    # Each row can be reached and opened from the keyboard through the button on its name.
    assert view |> element("#c-#{first.id} button.row-open") |> render() =~ "Person1"
    assert view |> element("#c-#{first.id}") |> render_click() =~ ~s(role="dialog")
    # The dialog takes the focus and keeps Tab inside it.
    assert has_element?(view, ~s(#contact-dialog[role="dialog"][phx-hook="Phoenix.FocusWrap"]))
    render_click(view, "close")
    view |> element(~s(.seg button), "Opted out") |> render_click()
    assert view |> element(~s(.seg button[aria-pressed="true"])) |> render() =~ "Opted out"

    {:ok, _, html} = live(conn, "/inbox/#{first.id}")
    assert html =~ "Is this still on?"
    assert html =~ "Hi Person1"
  end

  test "a campaign that does not exist sends you back to the list", %{conn: conn} do
    assert {:error, {kind, %{to: "/campaigns"}}} = live(conn, "/campaigns/987654")
    assert kind in [:redirect, :live_redirect]
  end

  test "the composer counts parts, warns, and sends after a confirmation", %{conn: conn} do
    {list, _} = list_with(2)
    {:ok, view, _} = live(conn, "/campaigns/new")

    html = render_change(view, "change", %{"c" => %{"name" => "", "list_id" => to_string(list.id), "body" => "Hi {{first_name}} — sale", "when" => "now", "rate_per_second" => "50"}})
    assert html =~ "Unicode"
    assert html =~ "note-fallback"
    assert html =~ "Hi Person1"

    # Nothing is sent without a name.
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "A name is needed"
    assert Campaigns.list(scope()) == []

    render_change(view, "change", %{"c" => %{"name" => "Flash", "list_id" => to_string(list.id), "body" => "Hi {{first_name|there}}, sale on. Reply STOP to opt out.", "when" => "now", "rate_per_second" => "50"}})
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "Send this campaign now?"
    assert Campaigns.list(scope()) == []
    refute_receive {:sms, _, _}, 50

    render_click(view, "confirm")
    [%{campaign: c}] = Campaigns.list(scope())
    assert_redirect(view, "/campaigns/#{c.id}")
    assert_receive {:sms, %{to: "+14155550101", body: "Hi Person1, sale on. Reply STOP to opt out."}, _}
    assert_receive {:sms, %{to: "+14155550102"}, _}
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
  end

  test "a draft is saved without sending", %{conn: conn} do
    {list, _} = list_with(1)
    {:ok, view, _} = live(conn, "/campaigns/new")
    render_change(view, "change", %{"c" => %{"name" => "Later", "list_id" => to_string(list.id), "body" => "Hello", "when" => "now", "rate_per_second" => "10"}})
    # One person at ten a second: nothing on the page says "1 people" or "1 seconds".
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "1 person on Test list"
    assert html =~ "about 1 second"
    assert html =~ "Send to 1 person"
    refute html =~ ~r/\b1 (people|seconds)\b/
    render_click(view, "cancel-confirm")

    view |> element("#composer") |> render_submit(%{"go" => "draft"})
    assert [%{campaign: %{status: "draft", name: "Later"}}] = Campaigns.list(scope())
    refute_receive {:sms, _, _}, 100
  end

  test "the composer sets up an A/B test, and the campaign page follows it to its winner", %{conn: conn} do
    {list, _} = list_with(60)
    {:ok, view, html} = live(conn, "/campaigns/new")
    refute html =~ "Variant B"

    form = %{"name" => "Sale test", "list_id" => to_string(list.id), "body" => "Hi {{first_name|there}}, the sale is on. Reply STOP to opt out.", "when" => "now", "rate_per_second" => "100", "ab" => "true", "body_b" => "", "ab_sample_percent" => "40", "ab_wait_minutes" => "60", "ab_fallback" => "a"}
    html = render_change(view, "change", %{"c" => form})
    assert html =~ "Variant B"
    assert html =~ "12 people get A, 12 get B, chosen at random. 36 people wait for the winner."
    assert html =~ "only a large difference will show"

    # A test with nothing to compare is not sent.
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "Variant B is empty."
    html = render_change(view, "change", %{"c" => %{form | "body_b" => form["body"]}})
    assert html =~ "Variant B is the same as variant A."

    html = render_change(view, "change", %{"c" => %{form | "body_b" => "Hi {{first_name}} — want first pick of the sale?"}})
    assert html =~ "note-b-encoding"
    assert html =~ "note-b-fallback"
    refute html =~ ~s(id="note-encoding")
    # a suggestion under variant B changes variant B, not A
    html = render_click(view, "simplify", %{"v" => "b"})
    refute html =~ "note-b-encoding"
    assert html =~ "Hi Person1 - want first pick of the sale?"
    assert html =~ "Hi Person1, the sale is on."

    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "Start the test"
    assert html =~ "Waits 1 hour, sends the winner to the other 36"
    assert html =~ "Sends variant A"
    render_click(view, "confirm")
    [%{campaign: c}] = Campaigns.list(scope())
    assert_redirect(view, "/campaigns/#{c.id}")
    assert %{ab_test: true, body_b: "Hi {{first_name}} - want first pick of the sale?", ab_sample_percent: 40, ab_wait_minutes: 60, ab_fallback: "a"} = c

    eventually(fn -> Campaigns.get(scope(), c.id).ab_phase == "waiting" end)
    {:ok, view, html} = live(conn, "/campaigns/#{c.id}")
    assert html =~ "A/B test"
    assert html =~ "Waiting for replies"
    assert html =~ "36 people are held back until then"
    assert html =~ "Held until the test is decided"
    assert view |> element("#variant-a") |> render() =~ "the sale is on"
    assert view |> element("#variant-b .ab-nums") |> render() =~ ~r/Sent.*12.*of 12/s
    assert has_element?(view, "#variant-b button", "Send B to everyone else")
    refute has_element?(view, "#ab-verdict")

    winners = Repo.all(from m in Volley.Message, where: m.campaign_id == ^c.id and m.variant == "b" and m.ab_sample, preload: [:contact])
    for m <- Enum.take(winners, 7), do: Messaging.receive_inbound(scope(), m.contact.phone, "Yes please")
    html = eventually(fn -> html = render(view); html =~ "7 replies from 12 messages" && html end)
    assert html =~ "58.3%"

    Repo.update_all(from(x in Volley.Campaign, where: x.id == ^c.id), set: [ab_decide_at: DateTime.add(DateTime.utc_now(:second), -1)])
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    html = eventually(fn -> html = render(view); html =~ "Variant B won." && html end)
    assert html =~ "B drew replies from 58.3% (7 of 12) against 0.0% (0 of 12) for A."
    assert html =~ "Variant B goes to everyone else."
    assert view |> element("#variant-b .won-tag") |> render() =~ "Winner"
    refute has_element?(view, "#variant-a .won-tag")
    refute has_element?(view, "#variant-b button")
    refute html =~ "Held until the test is decided"

    {:ok, _, html} = live(conn, "/campaigns")
    assert html =~ "A/B · B"
  end

  test "with no clear winner and the campaign set to ask, the page asks and sends what is chosen", %{conn: conn} do
    {list, _} = list_with(40)
    {:ok, c} = Campaigns.launch(campaign(list, %{name: "Ask me", ab_test: true, body_b: "Hello again {{first_name}}", ab_sample_percent: 50, ab_fallback: "ask"}))
    eventually(fn -> Campaigns.get(scope(), c.id).ab_phase == "waiting" end)
    Repo.update_all(from(x in Volley.Campaign, where: x.id == ^c.id), set: [ab_decide_at: DateTime.add(DateTime.utc_now(:second), -1)])
    eventually(fn -> Campaigns.get(scope(), c.id).ab_phase == "undecided" end)

    {:ok, view, html} = live(conn, "/campaigns/#{c.id}")
    assert html =~ "Needs your choice"
    assert html =~ "Too little data to pick a winner."
    assert html =~ "Nobody replied to either variant, so there is nothing to compare."
    assert html =~ "Nothing more is sent until you choose"
    assert Campaigns.stats(scope(), c.id).queued == 20

    html = view |> element("#variant-b button") |> render_click()
    assert html =~ "Send variant B to everyone else?"
    assert html =~ "20 people are waiting"
    assert Campaigns.get(scope(), c.id).ab_phase == "undecided"
    html = render_click(view, "choose", %{"v" => "b"})
    assert html =~ "You chose variant B for everyone else."
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    assert %{sent: 40} = Campaigns.stats(scope(), c.id)
    # A forged second choice changes nothing.
    render_click(view, "choose", %{"v" => "a"})
    assert Campaigns.get(scope(), c.id).ab_winner == "b"
  end

  test "a draft A/B campaign shows both variants and the plan before it starts", %{conn: conn} do
    {list, _} = list_with(8)
    c = campaign(list, %{name: "Draft test", ab_test: true, body_b: "Second wording", ab_wait_minutes: 120})
    {:ok, view, html} = live(conn, "/campaigns/#{c.id}")
    assert html =~ "Not started"
    assert html =~ "Second wording"
    assert html =~ "2 hours after the last test message"
    assert view |> element("button", "Send now") |> render_click() =~ "Start this test now?"
  end

  test "the inbox sends a reply, and offers no reply box for someone who opted out", %{conn: conn} do
    {_c, _list, [a, b | _]} = finished()
    Messaging.receive_inbound(scope(), a.phone, "What time do you open?")
    Messaging.receive_inbound(scope(), b.phone, "STOP")
    assert_receive {:sms, %{kind: "auto"}, _}

    {:ok, view, html} = live(conn, "/inbox/#{a.id}")
    assert html =~ ~s(id="reply")
    assert Audience.get_contact(scope(), a.id).unread == 0
    view |> element("#reply") |> render_submit(%{"body" => "9am tomorrow"})
    assert_receive {:sms, %{to: "+14155550101", body: "9am tomorrow", kind: "reply"}, _}
    assert render(view) =~ "9am tomorrow"

    {:ok, view, html} = live(conn, "/inbox/#{b.id}")
    refute html =~ ~s(id="reply")
    assert html =~ "opted out"
    # Even a forged event is refused.
    render_hook(view, "send", %{"body" => "please come back"})
    refute_receive {:sms, %{body: "please come back"}, _}, 100
  end

  test "settings are checked before they are saved", %{conn: conn} do
    {:ok, view, _} = live(conn, "/settings")
    base = %{"workspace" => "Acme", "sender_name" => "Acme", "default_country" => "US", "price" => "0.75", "quiet_start_t" => "10:00", "quiet_end_t" => "18:30", "stop_reply" => "Bye", "start_reply" => "Hi again", "help_reply" => "Help"}

    view |> element("#settings") |> render_submit(%{"s" => Map.put(base, "default_timezone", "Mars/Olympus")})
    assert Settings.get(scope(), "workspace") != "Acme"

    # A time left empty, or a window that closes before it opens, is explained next to the field.
    html = view |> element("#settings") |> render_submit(%{"s" => Map.merge(base, %{"default_timezone" => "Europe/Paris", "quiet_start_t" => "", "quiet_end_t" => ""})})
    assert html =~ "Choose a start time."
    assert html =~ "Choose an end time."
    refute html =~ "whole number"
    html = view |> element("#settings") |> render_submit(%{"s" => Map.merge(base, %{"default_timezone" => "Europe/Paris", "quiet_start_t" => "19:00"})})
    assert html =~ "The end must be later than the start."
    assert Settings.get(scope(), "workspace") != "Acme"

    view |> element("#settings") |> render_submit(%{"s" => Map.put(base, "default_timezone", "Europe/Paris")})
    assert Settings.get(scope(), "workspace") == "Acme"
    assert Settings.get(scope(), "default_timezone") == "Europe/Paris"
    assert Settings.quiet_window(scope()) == {600, 1110}
    assert Settings.price_micros(scope()) == 7500

    # Midnight closes the day, and is still midnight when the page is opened and saved again.
    view |> element("#settings") |> render_submit(%{"s" => Map.merge(base, %{"default_timezone" => "Europe/Paris", "quiet_end_t" => "00:00"})})
    assert Settings.quiet_window(scope()) == {600, 1440}
    {:ok, view, html} = live(conn, "/settings")
    assert html =~ "10am to midnight"
    view |> element("#settings") |> render_submit()
    assert Settings.quiet_window(scope()) == {600, 1440}
  end

  test "a contact is edited, and deleted only after asking", %{conn: conn} do
    {_list, [c]} = list_with(1, "Newsletter")
    {:ok, vip} = Audience.create_list(scope(), %{name: "VIP"})
    {:ok, view, _} = live(conn, "/contacts")
    view |> element("#c-#{c.id}") |> render_click()
    html = view |> element("#contact button", "Edit") |> render_click()
    assert html =~ "+1 (415) 555-0101"

    html = view |> form("#edit-form", %{"contact" => %{"first_name" => "Zora", "timezone" => "Mars"}}) |> render_submit()
    assert html =~ "That is not a known time zone"
    # what was typed is still there to correct
    assert html =~ ~s(value="Zora")

    html = render_submit(view, "save-contact", %{"contact" => %{"first_name" => "Zora", "timezone" => "Pacific", "tags" => "vip, , new"}, "lists" => %{"#{vip.id}" => "true"}})
    assert html =~ "America/Los_Angeles"
    assert %{first_name: "Zora", tags: ["vip", "new"]} = Audience.get_contact(scope(), c.id)
    assert [%{name: "VIP"}] = Audience.contact_lists(scope(), c.id)

    html = view |> element("#contact button", "Delete") |> render_click()
    assert html =~ "Delete Zora?"
    assert Audience.get_contact(scope(), c.id)
    view |> element("#ask-delete button", "Delete contact") |> render_click()
    assert Audience.get_contact(scope(), c.id) == nil
  end

  test "a scheduled campaign is edited and unscheduled, one that has started is not, and any can be duplicated", %{conn: conn} do
    {list, _} = list_with(4)
    at = DateTime.utc_now(:second) |> DateTime.add(3, :day) |> Map.merge(%{second: 0})
    {:ok, c} = Campaigns.create(scope(), %{name: "Sale", body: "Sale on. STOP to opt out", list_id: list.id, scheduled_at: at, rate_per_second: 7, ab_test: true, body_b: "Sale is on!"})

    {:ok, view, html} = live(conn, "/campaigns/#{c.id}/edit")
    assert html =~ "Edit campaign"
    for kept <- [~s(value="Sale"), "Sale on. STOP to opt out", "Sale is on!", "Pace: 7 a second"], do: assert(html =~ kept)

    # Saved as it stands, it keeps its time.
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "Schedule this"
    render_click(view, "confirm")
    assert %{status: "scheduled", scheduled_at: ^at, body_b: "Sale is on!"} = Campaigns.get(scope(), c.id)

    {:ok, view, _} = live(conn, "/campaigns/#{c.id}/edit")
    render_change(view, "change", %{"c" => %{"name" => "Big sale", "ab" => "false"}})
    view |> element("#composer") |> render_submit(%{"go" => "draft"})
    assert %{name: "Big sale", status: "draft", scheduled_at: nil, ab_test: false, body_b: nil} = Campaigns.get(scope(), c.id)
    assert length(Campaigns.list(scope())) == 1

    # Opened for editing in one window, started from another.
    {:ok, stale, _} = live(conn, "/campaigns/#{c.id}/edit")
    {:ok, _} = Campaigns.launch(Campaigns.get(scope(), c.id))
    render_change(stale, "change", %{"c" => %{"name" => "Too late"}})
    stale |> element("#composer") |> render_submit(%{"go" => "draft"})
    assert_redirect(stale, "/campaigns/#{c.id}")
    assert Campaigns.get(scope(), c.id).name == "Big sale"
    assert {:error, {:live_redirect, %{to: to}}} = live(conn, "/campaigns/#{c.id}/edit")
    assert to == "/campaigns/#{c.id}"

    {:ok, view, html} = live(conn, "/campaigns/new?from=#{c.id}")
    assert html =~ ~s|value="Big sale (copy)"|
    view |> element("#composer") |> render_submit(%{"go" => "draft"})
    assert [%{campaign: %{name: "Big sale (copy)", status: "draft"}}, %{campaign: %{name: "Big sale"}}] = Campaigns.list(scope())
  end

  test "before it goes out, a campaign says who gets it and exactly what it costs", %{conn: conn} do
    {list, _} = list_with(3)
    {:ok, _} = Audience.create_contact(scope(), %{phone: "4155550201", first_name: "Łukasz"}, list.id)
    {:ok, blank} = Audience.create_contact(scope(), %{phone: "4155550202"}, list.id)
    Audience.opt_out(blank, "manual")
    body = "Hi {{first_name|there}}, " <> String.duplicate("a", 100)
    c = campaign(list, %{body: body})

    {:ok, view, _} = live(conn, "/campaigns/#{c.id}")
    ahead = view |> element("#ahead") |> render()
    assert ahead =~ "1 for 3 people, 2 for 1"
    # five parts at $0.0083
    assert ahead =~ "$0.04"
    assert has_element?(view, "#forecast-unicode", "1 person has a letter")

    {:ok, view, _} = live(conn, "/campaigns/#{c.id}/edit")
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "1 for 3 people, 2 for 1"

    {:ok, _} = Campaigns.launch(c)
    {:ok, view, _} = live(conn, "/campaigns/#{c.id}")
    refute has_element?(view, "#ahead")
  end

  test "a scheduled campaign that could not start says why", %{conn: conn} do
    {list, contacts} = list_with(2)
    at = DateTime.add(DateTime.utc_now(:second), 60)
    {:ok, c} = Campaigns.create(scope(), %{name: "Later", body: "Hi", list_id: list.id, scheduled_at: at})
    for x <- contacts, do: Audience.opt_out(x, "manual")
    ExUnit.CaptureLog.capture_log(fn -> Volley.Campaigns.Scheduler.run_due(DateTime.add(at, 1)) end)

    {:ok, view, _} = live(conn, "/campaigns/#{c.id}")
    assert has_element?(view, "#stop-reason", "Nobody on this list can be texted")
    assert has_element?(view, "a", "Duplicate")

    # Cancelled by a person, there is nothing to explain.
    {:ok, mine} = Campaigns.create(scope(), %{name: "Mine", body: "Hi", list_id: list.id})
    {:ok, _} = Campaigns.cancel(mine)
    {:ok, view, _} = live(conn, "/campaigns/#{mine.id}")
    refute has_element?(view, "#stop-reason")
  end

  test "the inbox reaches back past its first page, and finds a conversation by person or by what was said", %{conn: conn} do
    {_, contacts} = list_with(45)
    for {c, i} <- Enum.with_index(contacts), do: {:ok, _} = Messaging.receive_inbound(scope(), c.phone, if(i == 0, do: "Is the blue kayak back?", else: "Thanks #{i}"))
    # the first one is the oldest: same second or not, order it so
    Repo.update_all(Ecto.Query.from(c in Volley.Contact, where: c.id == ^hd(contacts).id), set: [last_inbound_at: ~U[2026-01-01 10:00:00Z]])

    {:ok, view, html} = live(conn, "/inbox")
    refute html =~ "blue kayak"
    html = view |> element("button", "Show older") |> render_click()
    assert html =~ "blue kayak"
    refute has_element?(view, "button", "Show older")

    search = fn q -> view |> element("#inbox-search") |> render_change(%{"q" => q}) end
    assert search.("KAYAK") =~ "Person1<"
    refute search.("kayak") =~ "Person2<"
    assert search.("person44") =~ "Thanks 43"
    assert search.("zebra") =~ "Nothing found"
  end

  test "someone who asks to be left alone in their own words is opted out from the conversation", %{conn: conn} do
    {_, [c]} = list_with(1)
    {:ok, _} = Messaging.receive_inbound(scope(), c.phone, "Please take my number out of your system")
    {:ok, view, _} = live(conn, "/inbox/#{c.id}")
    view |> element("button", "Opt out") |> render_click()
    assert Audience.get_contact(scope(), c.id).status == "subscribed"
    html = view |> element("#ask button", "Opt them out") |> render_click()
    assert html =~ "has opted out."
    refute has_element?(view, "#reply")
    assert %{status: "opted_out", opt_out_source: "manual"} = Audience.get_contact(scope(), c.id)
  end

  test "a conversation can be followed without seeing it: who said what, what is unread, and why a reply was refused", %{conn: conn} do
    {_, [c, other]} = list_with(2)
    {:ok, _} = Messaging.receive_inbound(scope(), c.phone, "Hello?")
    {:ok, _} = Messaging.receive_inbound(scope(), other.phone, "Hi")
    {:ok, view, _} = live(conn, "/inbox/#{c.id}")
    assert has_element?(view, "#thread-body[role=log] .msg.inbound .sr", "Person1:")
    assert has_element?(view, "#reply-box[aria-label='Reply to Person1']")
    assert has_element?(view, ".convo-list a[aria-current=true]", "Person1")
    assert has_element?(view, ".convo-list a:not([aria-current]) .sr", "unread")
    view |> element("#reply") |> render_submit(%{"body" => "Yes?"})
    view |> element("#reply") |> render_submit(%{"body" => "Yes?"})
    assert has_element?(view, "#reply-note[role=alert]", "exactly that a moment ago")
  end

  test "settings show what each automatic reply costs in parts, and what is wrong with one", %{conn: conn} do
    {:ok, view, _} = live(conn, "/settings")
    assert has_element?(view, "#stop_reply-parts", "1 part each time.")
    view |> element("#settings") |> render_change(%{"s" => %{"stop_reply" => "Désolé — " <> String.duplicate("a", 70)}})
    assert has_element?(view, "#stop_reply-parts", "2 parts each time, because")
    html = view |> element("#settings") |> render_submit(%{"s" => %{"stop_reply" => " "}})
    assert html =~ "Write a reply."
    assert has_element?(view, "textarea[aria-invalid=true]")
  end

  test "typing in someone who is already a contact puts them on the open list", %{conn: conn} do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550101", first_name: "Ada"})
    {:ok, _} = Audience.create_list(scope(), %{name: "Trade show"})
    {:ok, view, _} = live(conn, "/contacts")
    view |> element(".list-item", "Trade show") |> render_click()
    add = fn -> view |> element(".page-head button", "Add contact") |> render_click(); view |> element("#add-form") |> render_submit(%{"contact" => %{"phone" => "(415) 555-0101", "first_name" => "A."}}) end

    assert add.() =~ "Ada was already a contact with that number, and is on Trade show now."
    assert [%{name: "Trade show"}] = Audience.contact_lists(scope(), c.id)
    assert Audience.get_contact(scope(), c.id).first_name == "Ada"

    # With no list open there is nothing to add them to.
    view |> element(".list-item", "All contacts") |> render_click()
    assert add.() =~ "already"
    assert has_element?(view, "#add-form em")
  end

  test "a list deleted in another window is noticed when adding or importing into it", %{conn: conn} do
    {:ok, list} = Audience.create_list(scope(), %{name: "Gone soon"})
    [adding, importing] = for _ <- 1..2 do
      {:ok, view, _} = live(conn, "/contacts")
      view |> element(".list-item", "Gone soon") |> render_click()
      view
    end

    adding |> element(".page-head button", "Add contact") |> render_click()
    importing |> element(".page-head button", "Import CSV") |> render_click()
    importing |> element("#import-upload") |> render_submit(%{"pasted" => "phone\n4155550109\n"})
    importing |> element("#import-map") |> render_submit(%{})
    Audience.delete_list(scope(), list.id)

    assert adding |> element("#add-form") |> render_submit(%{"contact" => %{"phone" => "4155550108"}}) =~ "That list has been deleted"
    assert importing |> element("button", "Import 1 contact") |> render_click() =~ "deleted in the meantime"
    assert Audience.count_contacts(scope()) == 0
  end

  test "a list can be renamed and described, but not take another list's name", %{conn: conn} do
    {:ok, list} = Audience.create_list(scope(), %{name: "Leeds"})
    {:ok, _} = Audience.create_list(scope(), %{name: "VIP"})
    {:ok, view, _} = live(conn, "/contacts")
    view |> element(".list-item", "Leeds") |> render_click()
    view |> element("button[phx-click=edit-list]") |> render_click()
    assert has_element?(view, "#list-form input[value=Leeds]")
    save = fn p -> view |> element("#list-form") |> render_submit(%{"list" => p}) end
    assert save.(%{"name" => "VIP"}) =~ "already used by another list"
    save.(%{"name" => "Leads", "description" => "Asked for offers at the March show"})
    assert has_element?(view, ".list-note", "March show")
    assert %{name: "Leads"} = Audience.get_list(scope(), list.id)
  end

  test "an open inbox notices a contact opted out, renamed or deleted in another window", %{conn: conn} do
    {_, [a, b]} = list_with(2)
    for c <- [a, b], do: {:ok, _} = Messaging.receive_inbound(scope(), c.phone, "Hi")
    {:ok, view, _} = live(conn, "/inbox/#{a.id}")
    assert has_element?(view, ".badge", "1")

    {:ok, _} = Audience.update_contact(a, %{"first_name" => "Zora"})
    Audience.opt_out(a, "manual")
    eventually(fn -> has_element?(view, ".thread-blocked", "Zora has opted out.") end)
    refute has_element?(view, "#reply")

    # Gone with their unread reply, which the count in the navigation no longer includes.
    Audience.delete_contact(scope(), b.id)
    eventually(fn -> not has_element?(view, ".badge") and not has_element?(view, ".convo-list", "Person2") end)
  end

  test "the overview's chart can be read as a table", %{conn: conn} do
    finished(2)
    {:ok, view, _} = live(conn, "/")
    assert view |> element("#daily-figures tbody tr:last-child") |> render() =~ ~r/<td[^>]*>0<.*<td[^>]*>2<.*<td[^>]*>0</s
  end

  test "the overview lists what finished last, whenever it was written", %{conn: conn} do
    {list, _} = list_with(1)
    for {i, ago} <- [{1, 1}, {2, 10}, {3, 20}, {4, 30}, {5, 40}, {6, 50}] do
      c = campaign(list, %{name: "Campaign #{i}"})
      Repo.update_all(from(x in Volley.Campaign, where: x.id == ^c.id), set: [status: "completed", finished_at: DateTime.add(DateTime.utc_now(:second), -ago, :minute)])
    end

    {:ok, _, html} = live(conn, "/")
    assert Regex.scan(~r/>Campaign (\d)</, html, capture: :all_but_first) |> List.flatten() == ~w(1 2 3 4 5)
  end

  test "a cancelled campaign shows who was left out, and cancelling says what it does", %{conn: conn} do
    {list, _} = list_with(5)
    {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 1}))
    {:ok, view, _} = live(conn, "/campaigns/#{c.id}")
    refute has_element?(view, ".tabs button", "Cancelled")
    assert view |> element("button", "Cancel campaign") |> render_click() =~ "will never be sent"
    view |> element("#ask button", "Cancel campaign") |> render_click()
    left = Campaigns.stats(scope(), c.id).cancelled
    assert left > 0
    assert has_element?(view, ".funnel", "#{left} cancelled")
    view |> element(".tabs button", "Cancelled") |> render_click()
    assert view |> render() |> then(&Regex.scan(~r/id="m-\d+"/, &1)) |> length() == left

    {:ok, later} = Campaigns.create(scope(), %{name: "Later", body: "Hi", list_id: list.id, scheduled_at: DateTime.add(DateTime.utc_now(:second), 3600)})
    {:ok, view, _} = live(conn, "/campaigns/#{later.id}")
    html = view |> element("button", "Cancel campaign") |> render_click()
    assert html =~ "It will not start"
    refute html =~ "0 queued"
  end

  test "a start time that passes while the confirmation is open is pointed out", %{conn: conn} do
    Settings.put(scope(), "default_timezone", "Etc/UTC")
    {list, _} = list_with(1)
    {:ok, view, _} = live(conn, "/campaigns/new")
    form = %{"name" => "Late", "list_id" => to_string(list.id), "body" => "Hi", "when" => "later", "rate_per_second" => "10", "at" => DateTime.utc_now() |> DateTime.add(2, :day) |> Calendar.strftime("%Y-%m-%dT%H:%M")}
    render_change(view, "change", %{"c" => form})
    assert view |> element("#composer") |> render_submit(%{"go" => "send"}) =~ "Schedule this campaign?"
    # as time would
    render_change(view, "change", %{"c" => %{form | "at" => "2026-01-01T10:00"}})
    html = render_click(view, "confirm")
    assert html =~ "That time has already passed."
    refute html =~ "Schedule this campaign?"
    assert Campaigns.list(scope()) == []
  end

  test "a price finer than a hundredth of a cent is shown as it is, not rounded by the next save", %{conn: conn} do
    Settings.put(scope(), "price_micros", "7950")
    {:ok, view, _} = live(conn, "/settings")
    assert has_element?(view, ~s(input[name="s[price]"][value="0.795"]))
    view |> element("#settings") |> render_submit()
    assert Settings.price_micros(scope()) == 7950
    Settings.put(scope(), "price_micros", "8000")
    {:ok, view, _} = live(conn, "/settings")
    assert has_element?(view, ~s(input[name="s[price]"][value="0.80"]))
  end

  test "marking a contact as opted out, which only they can undo, is asked about first", %{conn: conn} do
    {_, [c]} = list_with(1)
    {:ok, view, _} = live(conn, "/contacts")
    view |> element("#c-#{c.id}") |> render_click()
    assert view |> element("#contact button", "Mark as opted out") |> render_click() =~ "Only they can undo it"
    assert Audience.get_contact(scope(), c.id).status == "subscribed"
    view |> element("#ask-opt-out button", "Opt them out") |> render_click()
    assert Audience.get_contact(scope(), c.id).status == "opted_out"
  end

  test "deleting a list says which scheduled campaigns it would stop", %{conn: conn} do
    {list, _} = list_with(1)
    {:ok, _} = Campaigns.create(scope(), %{name: "Spring sale", body: "Hi", list_id: list.id, scheduled_at: DateTime.add(DateTime.utc_now(:second), 3600)})
    campaign(list, %{name: "A draft"})
    {:ok, view, _} = live(conn, "/contacts")
    view |> element(".list-item", "Test list") |> render_click()
    html = view |> element("button[phx-click=ask-delete-list]") |> render_click()
    assert html =~ "Its one contact stays"
    assert has_element?(view, "#ask-scheduled", "“Spring sale” is scheduled to go to this list and will not start")
    refute has_element?(view, "#ask-scheduled", "A draft")
  end

  test "a half-written reply waits while another conversation is looked at, and never lands in it", %{conn: conn} do
    {_, [a, b]} = list_with(2)
    for c <- [a, b], do: {:ok, _} = Messaging.receive_inbound(scope(), c.phone, "Hi")
    {:ok, view, _} = live(conn, "/inbox/#{a.id}")
    view |> element("#reply") |> render_change(%{"body" => "Let me check"})
    view |> element(".convo-list a", "Person2") |> render_click()
    refute view |> element("#reply-box") |> render() =~ "Let me check"
    assert has_element?(view, ".convo-list a", "Draft:")

    view |> element(".convo-list a", "Person1") |> render_click()
    assert view |> element("#reply-box") |> render() =~ "Let me check"
    view |> element("#reply") |> render_submit(%{"body" => "Let me check"})
    refute view |> element("#reply-box") |> render() =~ "Let me check"
    view |> element(".convo-list a", "Person2") |> render_click()
    refute has_element?(view, ".convo-list a", "Draft:")
  end

  test "every page starts with a way past the navigation", %{conn: conn} do
    for path <- ~w(/ /campaigns /campaigns/new /contacts /inbox /settings) do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, ~s(a.skip[href="#main"]))
      assert has_element?(view, "main#main")
    end
  end

  test "the contacts being looked at are in the address, so they can be returned to", %{conn: conn} do
    {list, [a, _]} = list_with(2)
    Audience.opt_out(a, "manual")
    {:ok, view, _} = live(conn, "/contacts")
    view |> element(".list-item", "Test list") |> render_click()
    assert_patch(view, "/contacts?list=#{list.id}")
    view |> element(".toolbar button", "Opted out") |> render_click()
    assert_patch(view, "/contacts?list=#{list.id}&status=opted_out")
    view |> element("#contact-search") |> render_change(%{"q" => "person1"})
    assert_patch(view, "/contacts?list=#{list.id}&q=person1&status=opted_out")

    {:ok, view, _} = live(conn, "/contacts?q=person&status=opted_out&list=#{list.id}")
    assert has_element?(view, "#c-#{a.id}")
    assert has_element?(view, "tbody tr:only-child")
    assert has_element?(view, ~s(#contact-search input[value="person"]))

    # Nonsense, or a list deleted since the bookmark was made, shows everyone.
    {:ok, view, _} = live(conn, "/contacts?list=999999&status=maybe&q[]=x")
    assert has_element?(view, "tbody tr:nth-child(2)")
  end

  test "a cancelled campaign is not listed as completed", %{conn: conn} do
    {list, _} = list_with(1)
    for {name, status} <- [{"Went out", "completed"}, {"Called off", "cancelled"}] do
      c = campaign(list, %{name: name})
      Repo.update_all(from(x in Volley.Campaign, where: x.id == ^c.id), set: [status: status])
    end

    {:ok, _, html} = live(conn, "/campaigns?status=completed")
    assert html =~ "Went out"
    refute html =~ "Called off"
    {:ok, _, html} = live(conn, "/campaigns?status=cancelled")
    assert html =~ "Called off"
  end

  test "a field with a problem is marked as such for a screen reader, and only then", %{conn: conn} do
    {:ok, view, html} = live(conn, "/campaigns/new")
    refute html =~ "aria-invalid"
    view |> element("#composer") |> render_submit(%{"go" => "send"})
    for field <- ~w(name list_id body), do: assert(has_element?(view, ~s([name="c[#{field}]"][aria-invalid="true"])))
  end

  test "a list deleted while a campaign for it is written is pointed out, and nothing written is lost", %{conn: conn} do
    {list, _} = list_with(1)
    {:ok, view, _} = live(conn, "/campaigns/new?list=#{list.id}")
    render_change(view, "change", %{"c" => %{"name" => "Sale", "body" => "Hi all", "when" => "now"}})
    Audience.delete_list(scope(), list.id)
    html = view |> element("#composer") |> render_submit(%{"go" => "draft"})
    assert html =~ "That list has been deleted. Choose another."
    assert html =~ "Hi all"
    refute has_element?(view, "option", "Test list")
    assert Campaigns.list(scope()) == []
  end

  test "lists and contacts added, renamed or deleted in another window appear without a reload", %{conn: conn} do
    {:ok, view, _} = live(conn, "/contacts")
    {:ok, list} = Audience.create_list(scope(), %{name: "Walk-ins"})
    eventually(fn -> has_element?(view, ".list-item", "Walk-ins") end)
    {:ok, _} = Audience.create_contact(scope(), %{phone: "4155550177", first_name: "Zora"}, list.id)
    eventually(fn -> has_element?(view, "tbody tr", "Zora") end)
    {:ok, _} = Audience.update_list(scope(), list.id, %{name: "Regulars"})
    eventually(fn -> has_element?(view, ".list-item", "Regulars") end)
    Audience.delete_list(scope(), list.id)
    eventually(fn -> not has_element?(view, ".list-item", "Regulars") end)
  end
end
