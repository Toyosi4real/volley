defmodule VolleyWeb.PagesTest do
  use VolleyWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Volley.TestHelpers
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
    eventually(fn -> Campaigns.get(c.id).status == "completed" end)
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
    Messaging.receive_inbound(first.phone, "Is this still on?")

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
    assert Campaigns.list() == []

    render_change(view, "change", %{"c" => %{"name" => "Flash", "list_id" => to_string(list.id), "body" => "Hi {{first_name|there}}, sale on. Reply STOP to opt out.", "when" => "now", "rate_per_second" => "50"}})
    html = view |> element("#composer") |> render_submit(%{"go" => "send"})
    assert html =~ "Send this campaign now?"
    assert Campaigns.list() == []
    refute_receive {:sms, _, _}, 50

    render_click(view, "confirm")
    [%{campaign: c}] = Campaigns.list()
    assert_redirect(view, "/campaigns/#{c.id}")
    assert_receive {:sms, %{to: "+14155550101", body: "Hi Person1, sale on. Reply STOP to opt out."}, _}, 2000
    assert_receive {:sms, %{to: "+14155550102"}, _}, 2000
    eventually(fn -> Campaigns.get(c.id).status == "completed" end)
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
    assert [%{campaign: %{status: "draft", name: "Later"}}] = Campaigns.list()
    refute_receive {:sms, _, _}, 100
  end

  test "the inbox sends a reply, and offers no reply box for someone who opted out", %{conn: conn} do
    {_c, _list, [a, b | _]} = finished()
    Messaging.receive_inbound(a.phone, "What time do you open?")
    Messaging.receive_inbound(b.phone, "STOP")
    assert_receive {:sms, %{kind: "auto"}, _}

    {:ok, view, html} = live(conn, "/inbox/#{a.id}")
    assert html =~ ~s(id="reply")
    assert Audience.get_contact(a.id).unread == 0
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
    assert Settings.get("workspace") != "Acme"

    # A time left empty, or a window that closes before it opens, is explained next to the field.
    html = view |> element("#settings") |> render_submit(%{"s" => Map.merge(base, %{"default_timezone" => "Europe/Paris", "quiet_start_t" => "", "quiet_end_t" => ""})})
    assert html =~ "Choose a start time."
    assert html =~ "Choose an end time."
    refute html =~ "whole number"
    html = view |> element("#settings") |> render_submit(%{"s" => Map.merge(base, %{"default_timezone" => "Europe/Paris", "quiet_start_t" => "19:00"})})
    assert html =~ "The end must be later than the start."
    assert Settings.get("workspace") != "Acme"

    view |> element("#settings") |> render_submit(%{"s" => Map.put(base, "default_timezone", "Europe/Paris")})
    assert Settings.get("workspace") == "Acme"
    assert Settings.get("default_timezone") == "Europe/Paris"
    assert Settings.quiet_window() == {600, 1110}
    assert Settings.price_micros() == 7500
  end
end
