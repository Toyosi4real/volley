defmodule VolleyWeb.AccountTest do
  use VolleyWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Volley.TestHelpers
  alias Volley.EveryRepo, as: Repo
  alias Volley.{Accounts, Audience, Campaigns, Messaging}
  alias Volley.Accounts.{Scope, Session}
  alias Volley.Carrier.Fake

  @moduletag :signed_out

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    :ok
  end

  defp form(attrs \\ %{}), do: %{"account" => Map.merge(%{"name" => "Harbor Coffee", "email" => "amara@example.com", "password" => password()}, attrs)}
  defp sign_up(conn, attrs \\ %{}), do: post(conn, "/sign-up", form(attrs))
  defp sign_in(conn, password \\ password(), email \\ "amara@example.com"), do: post(conn, "/sign-in", %{"email" => email, "password" => password})
  defp token(conn), do: conn |> recycle() |> get("/sign-in") |> get_session(:account_token)

  # Checked as in a real browser. The tests otherwise skip it.
  defp with_csrf(conn), do: put_private(conn, :plug_skip_csrf_protection, false)

  test "sign up, land signed in, sign out, sign in again", %{conn: conn} do
    html = conn |> get("/sign-up") |> html_response(200)
    assert html =~ "Create your account"

    conn = sign_up(conn)
    assert redirected_to(conn) == "/"
    {:ok, _, html} = live(conn, "/")
    assert html =~ "Harbor Coffee"
    assert html =~ "amara@example.com"

    conn = delete(conn, "/sign-out")
    assert redirected_to(conn) == "/sign-in"
    assert conn |> get("/") |> redirected_to() == "/sign-in"
    assert Repo.all(Session) == []

    wrong = sign_in(conn, "not the password")
    assert html_response(wrong, 401) =~ "That email and password do not match an account."
    conn = sign_in(conn, password(), " AMARA@example.com ")
    assert redirected_to(conn) == "/"
    assert {:ok, _, _} = live(conn, "/")
  end

  test "signing in goes on to the page that was asked for, and only ever to one of ours", %{conn: conn} do
    conn |> sign_up() |> delete("/sign-out")
    asked = get(conn, "/campaigns/new?list=3")
    assert redirected_to(asked) == "/sign-in"
    assert asked |> sign_in() |> redirected_to() == "/campaigns/new?list=3"
    assert conn |> get("//evil.example/") |> sign_in() |> redirected_to() == "/"
  end

  test "every page and download needs an account, and the webhooks do not ask for one", %{conn: conn} do
    # Nobody has an account yet, so there is nothing to sign in to.
    assert conn |> get("/") |> redirected_to() == "/sign-up"
    other_scope()

    for %{path: path, verb: :get} <- VolleyWeb.Router.__routes__(), path not in ["/sign-in", "/sign-up"] do
      conn = get(conn, String.replace(path, ":id", "1"))
      assert redirected_to(conn) == "/sign-in", path
      assert conn.halted
    end

    assert conn |> delete("/sign-out/everywhere") |> redirected_to() == "/sign-in"
    # Refused for the lack of a carrier, not of a session.
    assert post(conn, "/webhooks/twilio/inbound", %{}).status == 404
    assert [_, _] = for(%{path: "/webhooks" <> _} = r <- VolleyWeb.Router.__routes__(), do: r)
  end

  test "a live page cannot be joined without a session, even by skipping the router's check", %{conn: conn} do
    conn = sign_up(conn)
    page = get(conn, "/contacts")
    Repo.delete_all(Session)
    assert {:error, {:redirect, %{to: "/sign-in"}}} = live(page)
  end

  test "someone signed in is taken from the sign-in pages to their own", %{conn: conn} do
    conn = sign_up(conn)
    assert conn |> get("/sign-in") |> redirected_to() == "/"
    assert conn |> get("/sign-up") |> redirected_to() == "/"
    assert conn |> sign_up(%{"email" => "b@example.com"}) |> redirected_to() == "/"
    assert Accounts.get_by_email("b@example.com") == nil
  end

  describe "the forms" do
    test "say what is wrong beside the field, tied to it, and keep what was typed but never the password", %{conn: conn} do
      html = conn |> sign_up(%{"name" => "", "email" => "nope", "password" => "tooshort!"}) |> html_response(422)
      doc = LazyHTML.from_document(html)

      for {id, message} <- [{"name", "Enter the name of your business."}, {"email", "That is not an email address."}, {"password", "Use at least 10 characters."}] do
        assert doc |> LazyHTML.query("##{id}") |> LazyHTML.attribute("aria-invalid") == ["true"]
        [ids] = doc |> LazyHTML.query("##{id}") |> LazyHTML.attribute("aria-describedby")
        assert "#{id}-error" in String.split(ids)
        assert doc |> LazyHTML.query("##{id}-error") |> LazyHTML.text() == message
        assert doc |> LazyHTML.query("label[for=#{id}]") |> LazyHTML.text() != ""
      end

      # The first field to put right has the keyboard, so its error is read out.
      assert doc |> LazyHTML.query("[autofocus]") |> LazyHTML.attribute("id") == ["name"]
      assert doc |> LazyHTML.query("#email") |> LazyHTML.attribute("value") == ["nope"]
      refute html =~ "tooshort!"
      assert doc |> LazyHTML.query("title") |> LazyHTML.text() =~ "Error"
      assert conn |> sign_up() |> delete("/sign-out") |> recycle() |> sign_up() |> html_response(422) =~ "There is already an account with this email."
    end

    test "are ones a password manager understands, with a button that shows the password", %{conn: conn} do
      for {path, want} <- [{"/sign-up", ~w(organization username new-password)}, {"/sign-in", ~w(username current-password)}] do
        doc = conn |> get(path) |> html_response(200) |> LazyHTML.from_document()
        assert doc |> LazyHTML.query("main form input[autocomplete]") |> LazyHTML.attribute("autocomplete") == want
        assert doc |> LazyHTML.query("#password") |> LazyHTML.attribute("type") == ["password"]
        assert doc |> LazyHTML.query("button.reveal[aria-controls=password]") |> LazyHTML.attribute("aria-label") == ["Show password"]
      end
    end

    test "survive input no browser sends", %{conn: conn} do
      for params <- [%{}, %{"account" => "x"}, %{"account" => %{"name" => ["a"], "email" => %{"a" => "b"}, "password" => ["c"]}}], do: assert(post(conn, "/sign-up", params).status == 422)
      for params <- [%{}, %{"email" => ["a"], "password" => %{}}, %{"email" => "a\0", "password" => <<0>>}], do: assert(post(conn, "/sign-in", params).status == 401)
    end

    test "an unknown email and a wrong password get the same page", %{conn: conn} do
      sign_up(conn)
      tidy = fn conn, email -> conn |> html_response(401) |> String.replace(email, "EMAIL") |> String.replace(~r/(csrf-token" content|_csrf_token"[^>]*value)="[^"]*"/, "") end
      known = conn |> sign_in("not the password") |> tidy.("amara@example.com")
      unknown = conn |> sign_in("not the password", "nobody@example.com") |> tidy.("nobody@example.com")
      assert known == unknown
    end

    test "a request without the token of our own page is refused", %{conn: conn} do
      for path <- ~w(/sign-up /sign-in /demo) do
        assert_error_sent 403, fn -> conn |> with_csrf() |> post(path, form()) end
      end

      assert Repo.all(Accounts.Account) == []
      conn = sign_up(conn)
      for path <- ~w(/sign-out /sign-out/everywhere), do: assert_error_sent(403, fn -> conn |> recycle() |> with_csrf() |> delete(path) end)
      assert [_] = Repo.all(Session)

      # With it, the same request goes through.
      page = conn |> recycle() |> with_csrf() |> get("/account")
      [csrf | _] = page |> html_response(200) |> LazyHTML.from_document() |> LazyHTML.query("#sign-out input[name=_csrf_token]") |> LazyHTML.attribute("value")
      assert page |> recycle() |> with_csrf() |> delete("/sign-out", %{"_csrf_token" => csrf}) |> redirected_to() == "/sign-in"
      assert Repo.all(Session) == []
    end
  end

  describe "the session" do
    test "is a cookie scripts cannot read, that stays on our site, for 30 days, and only over HTTPS where that is used", %{conn: conn} do
      cookie = fn conn -> conn |> get_resp_header("set-cookie") |> Enum.find(&String.starts_with?(&1, "_volley_key=")) end
      plain = conn |> sign_up() |> cookie.()
      assert plain =~ "HttpOnly"
      assert plain =~ "SameSite=Lax"
      assert plain =~ "max-age=#{30 * 86_400}"
      refute plain =~ ~r/; secure/i
      assert conn |> post("https://www.example.com/sign-in", %{"email" => "amara@example.com", "password" => password()}) |> cookie.() =~ ~r/; secure/i
    end

    test "is a new one at every sign-in, and the old one stops working", %{conn: conn} do
      Application.put_env(:volley, :demo, true)
      on_exit(fn -> Application.delete_env(:volley, :demo) end)
      visitor = post(conn, "/demo")
      demo = token(visitor)
      assert byte_size(demo) == 32

      # From the demo to an account of one's own.
      conn = visitor |> sign_up()
      mine = get_session(conn, :account_token)
      assert mine != demo
      assert Accounts.account_by_token(demo) == nil
      assert Accounts.account_by_token(mine).email == "amara@example.com"

      # A copy of the cookie is worth nothing after signing out.
      copy = conn
      delete(conn, "/sign-out")
      assert copy |> recycle() |> get("/") |> redirected_to() == "/sign-in"
    end

    test "moves on while it is in use, at most once a day", %{conn: conn} do
      conn = sign_up(conn)
      cookie? = fn conn -> conn |> recycle() |> get("/") |> get_resp_header("set-cookie") |> Enum.any?(&(&1 =~ "_volley_key=" and &1 =~ "max-age")) end
      Repo.update_all(Session, set: [renewed_at: DateTime.add(DateTime.utc_now(:second), -2 * 86_400)])
      assert cookie?.(conn)
      assert [%{renewed_at: at}] = Repo.all(Session)
      assert DateTime.diff(DateTime.utc_now(), at) < 60
      Repo.update_all(Session, set: [renewed_at: DateTime.add(DateTime.utc_now(:second), -31 * 86_400)])
      assert conn |> recycle() |> get("/") |> redirected_to() == "/sign-in"
    end

    test "signing out closes the pages open elsewhere on the same session, and a page notices a session that ended by itself", %{conn: conn} do
      conn = sign_up(conn)
      "account_session:" <> _ = topic = get_session(conn, :live_socket_id)
      VolleyWeb.Endpoint.subscribe(topic)
      {:ok, view, _} = live(conn, "/contacts")
      delete(conn, "/sign-out")
      assert_receive %{event: "disconnect", topic: ^topic}

      send(view.pid, :recheck_session)
      assert_redirect(view, "/sign-in")
    end
  end

  test "repeated wrong passwords are told how long to wait, and the right one elsewhere still works", %{conn: conn} do
    sign_up(conn)
    for _ <- 1..5, do: assert(sign_in(conn, "not the password").status == 401)
    blocked = sign_in(conn)
    assert html_response(blocked, 429) =~ ~r/Too many tries. Try again in \d seconds?\./
    assert [seconds] = get_resp_header(blocked, "retry-after")
    assert String.to_integer(seconds) in 1..5
    assert %{conn | remote_ip: {203, 0, 113, 9}} |> sign_in() |> redirected_to() == "/"
  end

  test "a great many sign-ups from one address have to wait as well", %{conn: conn} do
    for i <- 1..10, do: assert(sign_up(conn, %{"email" => "nope#{i}"}).status == 422)
    assert conn |> sign_up() |> html_response(429) =~ "Try again in"
  end

  test "the address tries are counted against is the proxy's word only when a proxy could be speaking", %{conn: conn} do
    at = fn ip, forwarded -> VolleyWeb.AccountAuth.address(conn |> Map.put(:remote_ip, ip) |> put_req_header("x-forwarded-for", forwarded)) end
    assert at.({127, 0, 0, 1}, "1.1.1.1, 203.0.113.9") == "203.0.113.9"
    assert at.({10, 0, 0, 2}, "203.0.113.9") == "203.0.113.9"
    # Straight from the internet, the header is whatever the caller made up.
    assert at.({198, 51, 100, 7}, "203.0.113.9") == "198.51.100.7"
    assert at.({127, 0, 0, 1}, "nonsense") == "127.0.0.1"
    assert at.({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}, "203.0.113.9") == "203.0.113.9"
    # One IPv6 customer has more addresses than could ever be counted one by one.
    assert at.({0x2001, 0xDB8, 1, 2, 3, 4, 5, 6}, "") == at.({0x2001, 0xDB8, 1, 2, 9, 9, 9, 9}, "")
  end

  describe "two businesses" do
    setup %{conn: conn} do
      rival = other_scope()

      found =
        as(rival, fn ->
          {list, [contact | _]} = list_with(2, "Rival list", %{company: "Rival Ltd"})
          c = campaign(list, %{name: "Rival sale"})
          {:ok, _} = Campaigns.launch(c)
          eventually(fn -> Campaigns.get(rival, c.id).status == "completed" end)
          {:ok, _} = Messaging.receive_inbound(rival, contact.phone, "rival secret words")
          %{contact: contact, list: list, campaign: c, draft: campaign(list, %{name: "Rival draft"})}
        end)

      {:ok, Map.merge(found, %{rival: rival, conn: sign_up(conn), theirs: signed_in(build_conn(), rival)})}
    end

    test "no page shows anything of the other's", %{conn: conn, theirs: theirs} = r do
      for path <- ["/", "/campaigns", "/campaigns/new", "/contacts", "/contacts?q=Rival", "/contacts?list=#{r.list.id}", "/inbox", "/inbox/#{r.contact.id}", "/settings", "/account", "/campaigns/new?from=#{r.campaign.id}&list=#{r.list.id}"] do
        {:ok, _, html} = live(conn, path)
        # The word searched for is still in the search box.
        refute html |> String.replace(~s(value="Rival"), "") |> then(&(&1 =~ ~r/rival (ltd|list|sale|draft)|secret words/i)), path
        refute html =~ "555-0101", path
      end

      assert {:ok, _, html} = live(theirs, "/inbox/#{r.contact.id}")
      assert html =~ "rival secret words"
    end

    test "an id of theirs in an address is answered exactly like one that does not exist", %{conn: conn} = r do
      for page <- ["/campaigns/ID", "/campaigns/ID/edit", "/inbox/ID"], id = if(page =~ "inbox", do: r.contact.id, else: r.campaign.id) do
        strip = fn result -> result |> inspect(limit: :infinity, printable_limit: :infinity) |> String.replace(~r/\bphx-[\w-]+|csrf[^>]*|#PID<[^>]*>|data-phx[^ >]*/, "") |> String.slice(0, 200) end
        assert strip.(live(conn, String.replace(page, "ID", "#{id}"))) == strip.(live(conn, String.replace(page, "ID", "987654")))
      end

      theirs = conn |> recycle() |> get("/export/campaigns/#{r.campaign.id}")
      assert redirected_to(theirs) == "/campaigns"
      contacts = conn |> recycle() |> get("/export/contacts.csv") |> response(200)
      refute contacts =~ "Rival"
      assert conn |> recycle() |> get("/export/contacts.csv?list=#{r.list.id}") |> response(200) == contacts
    end

    test "an id of theirs sent by hand to a live page changes nothing", %{conn: conn} = r do
      {:ok, view, _} = live(conn, "/contacts")
      # Whatever the page makes of a made-up event, a crash included, theirs must stay as it was.
      Process.flag(:trap_exit, true)

      ExUnit.CaptureLog.capture_log(fn ->
        for {event, value} <- [{"select", %{"id" => "#{r.contact.id}"}}, {"opt-out", %{}}, {"delete-contact", %{}}, {"pick-list", %{"id" => "#{r.list.id}"}}, {"ask-delete-list", %{}}, {"delete-list", %{}}] do
          try do
            refute render_click(view, event, value) =~ "Rival"
          catch
            :exit, _ -> :ok
          end
        end
      end)

      assert Audience.get_contact(r.rival, r.contact.id)
      assert Audience.get_list(r.rival, r.list.id).name == "Rival list"
    end

    test "a live page is not updated by the other's changes", %{conn: conn, theirs: theirs} = r do
      {:ok, mine, _} = live(conn, "/")
      {:ok, other, _} = live(theirs, "/contacts")
      :erlang.trace(mine.pid, true, [:receive])
      {:ok, _} = Messaging.receive_inbound(r.rival, r.contact.phone, "one more")
      {:ok, _} = Audience.create_contact(r.rival, %{phone: "+14155558888", first_name: "Newcomer"})
      eventually(fn -> render(other) =~ "Newcomer" end)
      refute_received {:trace, _, :receive, {:inbound, _}}
      refute_received {:trace, _, :receive, :audience_changed}
      refute_received {:trace, _, :receive, :unread_changed}
      refute render(mine) =~ "one more"
    end
  end

  describe "the account page" do
    setup %{conn: conn} do
      conn = sign_up(conn)
      {:ok, view, html} = live(conn, "/account")
      {:ok, conn: conn, view: view, html: html, scope: Scope.for_account(Accounts.get_by_email("amara@example.com"))}
    end

    test "changes the name everywhere it shows", %{conn: conn, view: view} do
      {:ok, elsewhere, _} = live(conn, "/campaigns")
      assert view |> form("#name-form", %{name: " "}) |> render_submit() =~ "Enter the name of your business."
      assert view |> form("#name-form", %{name: "Harbor & Co"}) |> render_submit() =~ "Name saved."
      assert elsewhere |> element(".workspace") |> render() =~ "Harbor &amp; Co"
    end

    test "changes the password and closes the other browsers", %{conn: conn, view: view} do
      there = sign_in(build_conn())
      VolleyWeb.Endpoint.subscribe(get_session(there, :live_socket_id))
      fill = fn current, new -> view |> form("form[phx-submit=password]", %{current_password: current, new_password: new}) |> render_submit() end

      assert fill.("not the password", "another long password") =~ "That is not your current password."
      assert view |> element("#current-password") |> render() =~ "current-password-error"
      assert_push_event(view, "focus", %{id: "current-password"})
      assert fill.(password(), "short") =~ "Use at least 10 characters."
      html = fill.(password(), "another long password")
      assert html =~ "Password changed"
      refute html =~ "another long password"

      assert_receive %{event: "disconnect"}
      assert there |> recycle() |> get("/") |> redirected_to() == "/sign-in"
      assert {:ok, _, _} = live(conn, "/")
      assert sign_in(build_conn(), "another long password") |> redirected_to() == "/"
    end

    test "signs out everywhere", %{conn: conn} do
      there = sign_in(build_conn())
      VolleyWeb.Endpoint.subscribe(get_session(there, :live_socket_id))
      assert conn |> delete("/sign-out/everywhere") |> redirected_to() == "/sign-in"
      assert_receive %{event: "disconnect"}
      assert there |> recycle() |> get("/") |> redirected_to() == "/sign-in"
      assert Repo.all(Session) == []
    end

    test "deletes the account after the password is typed", %{conn: conn, view: view, scope: scope} do
      {:ok, _} = Audience.create_contact(scope, %{phone: "+14155550101"})
      other = other_scope()
      refute has_element?(view, "#delete-form")
      view |> element("button", "Delete account") |> render_click()
      assert view |> form("#delete-form", %{password: "not the password"}) |> render_submit() =~ "That is not your current password."
      assert Accounts.get(scope.account_id)

      view |> form("#delete-form", %{password: password()}) |> render_submit()
      flash = assert_redirect(view, "/sign-in")
      assert flash["info"] =~ "has been deleted"
      assert Accounts.get(scope.account_id) == nil
      assert Repo.aggregate(Volley.Contact, :count) == 0
      assert Accounts.get(other.account_id)
      assert conn |> recycle() |> get("/") |> redirected_to() == "/sign-in"
      assert sign_in(build_conn()).status == 401
    end
  end

  describe "the demo" do
    test "has no way in unless the server was started with it", %{conn: conn} do
      refute conn |> get("/sign-in") |> html_response(200) =~ "Try the demo"
      assert conn |> post("/demo") |> redirected_to() == "/sign-in"
      assert Repo.all(Accounts.Account) == []
    end

    test "is one click, says what it is, and cannot be taken over", %{conn: conn} do
      Application.put_env(:volley, :demo, true)
      on_exit(fn -> Application.delete_env(:volley, :demo) end)
      assert conn |> get("/") |> redirected_to() == "/sign-in"
      assert conn |> get("/sign-in") |> html_response(200) =~ "Try the demo"

      conn = post(conn, "/demo")
      another = post(build_conn(), "/demo")
      assert redirected_to(conn) == "/"
      {:ok, _, html} = live(conn, "/")
      assert html =~ "Demo account"

      {:ok, view, html} = live(conn, "/account")
      assert html =~ "Everyone who opens the demo on this server shares it"
      refute html =~ "Change password"
      refute html =~ "Delete account"
      render_click(view, "name", %{"name" => "Mine"})
      assert render_click(view, "password", %{"current_password" => "", "new_password" => "another long password"})
      assert render_click(view, "delete", %{"password" => ""})
      assert Accounts.demo_account().name == "Demo"
      assert Accounts.demo_account().password_hash == nil

      # Leaving "everywhere" signs out only the one who asked.
      delete(conn, "/sign-out/everywhere")
      assert {:ok, _, _} = live(another, "/")
      # And the way to an account of one's own is open from inside.
      assert another |> recycle() |> get("/sign-up") |> html_response(200) =~ "Create your account"
    end
  end

  test "data from before accounts is announced to whoever signs up first", %{conn: conn} do
    Repo.insert!(%Accounts.Account{name: "Old", kind: "unclaimed"})
    assert conn |> get("/sign-up") |> html_response(200) =~ "takes them over"
    conn = sign_up(conn)
    refute conn |> delete("/sign-out") |> get("/sign-up") |> html_response(200) =~ "takes them over"
  end

  test "an account without the carrier is told so and is not shown whose number it is", %{conn: conn} do
    Application.put_env(:volley, :carrier, Volley.Carrier.Twilio)
    Application.put_env(:volley, Volley.Carrier.Twilio, account_sid: "ACtest", auth_token: "t", from: "+15005550006", public_url: "https://sms.example.test")
    on_exit(fn -> Application.put_env(:volley, :carrier, Fake); Application.delete_env(:volley, Volley.Carrier.Twilio) end)

    holder = signed_in(build_conn(), scope())
    {:ok, _, html} = live(holder, "/settings")
    assert html =~ "sms.example.test"

    {:ok, _, html} = live(signed_in(conn, other_scope()), "/settings")
    assert html =~ "serves one account, and it is not this one"
    refute html =~ "sms.example.test"
    refute html =~ "5005550006"
  end

  test "the server's own password, where one is set, is still asked for in front of everything", %{conn: conn} do
    Application.put_env(:volley, :basic_auth, username: "u", password: "p")
    on_exit(fn -> Application.delete_env(:volley, :basic_auth) end)
    assert get(conn, "/sign-up").status == 401
    assert post(conn, "/sign-up", form()).status == 401
    conn = put_req_header(conn, "authorization", Plug.BasicAuth.encode_basic_auth("u", "p"))
    assert get(conn, "/sign-up").status == 200
  end
end
