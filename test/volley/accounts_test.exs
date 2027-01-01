defmodule Volley.AccountsTest do
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  import ExUnit.CaptureLog
  alias Volley.{Accounts, Audience, Campaigns, Contact, Message, Settings}
  alias Volley.Accounts.{Account, Limiter, Password, Scope, Session}

  setup do
    Limiter.reset()
    Volley.Carrier.Fake.setup(self())
    on_exit(&quiesce/0)
  end

  defp sign_up(attrs \\ %{}), do: Accounts.sign_up(Map.merge(%{"name" => "Harbor Coffee", "email" => "amara@example.com", "password" => password()}, attrs))
  defp errors({:error, changeset}), do: Map.new(changeset.errors, fn {field, {message, _}} -> {field, message} end)

  describe "signing up" do
    test "stores the name, a tidied email and only a salted hash of the password" do
      {:ok, account} = sign_up(%{"email" => "  Amara@Example.COM ", "name" => " Harbor Coffee "})
      assert %{name: "Harbor Coffee", email: "amara@example.com", kind: "owner"} = account
      assert "$pbkdf2-sha256$" <> _ = account.password_hash
      refute account.password_hash =~ password()
      {:ok, twin} = sign_up(%{"email" => "twin@example.com"})
      assert twin.password_hash != account.password_hash
      refute inspect(account) =~ "pbkdf2"
    end

    test "says what is wrong with each field" do
      assert errors(sign_up(%{"name" => " ", "email" => "nope", "password" => "123456789"})) == %{name: "Enter the name of your business.", email: "That is not an email address.", password: "Use at least 10 characters."}
      assert errors(Accounts.sign_up(%{})) == %{name: "Enter the name of your business.", email: "Enter your email address.", password: "Choose a password."}
      # Ten is enough, and there are no other rules. Spaces count, and are kept.
      assert {:ok, _} = sign_up(%{"password" => "aaaaaaaa  "})
      assert {:error, :no_match} = Accounts.authenticate("amara@example.com", "aaaaaaaa", "1")
      assert {:ok, _} = Accounts.authenticate("amara@example.com", "aaaaaaaa  ", "1")
    end

    test "an email can be used once, however it is written" do
      {:ok, _} = sign_up()
      assert errors(sign_up(%{"email" => "AMARA@example.com"})) == %{email: "There is already an account with this email."}
    end

    test "the first account takes over what was there before accounts, and the second gets an empty one" do
      waiting = Repo.insert!(%Account{name: "My workspace", kind: "unclaimed", carrier: "server"})
      {:ok, contact} = Audience.create_contact(Scope.for_account(waiting), %{phone: "+14155550101"})
      assert Accounts.unclaimed?()

      {:ok, first} = sign_up()
      assert first.id == waiting.id
      assert %{kind: "owner", carrier: "server", name: "Harbor Coffee"} = first
      assert Audience.get_contact(Scope.for_account(first), contact.id)
      refute Accounts.unclaimed?()

      {:ok, second} = sign_up(%{"email" => "second@example.com"})
      assert second.carrier == "simulator"
      assert Audience.count_contacts(Scope.for_account(second)) == 0
    end

    test "on a new server the first account holds the carrier and no later one does" do
      {:ok, first} = sign_up()
      {:ok, second} = sign_up(%{"email" => "second@example.com"})
      assert {first.carrier, second.carrier} == {"server", "simulator"}
      assert Accounts.carrier_scope().account_id == first.id

      # Not even once the first has gone: a stranger who signs up must not inherit someone's phone number.
      {:ok, _} = Accounts.delete(Scope.for_account(first), password())
      {:ok, third} = sign_up(%{"email" => "third@example.com"})
      assert third.carrier == "simulator"
      assert Accounts.carrier_scope() == nil
    end
  end

  describe "signing in" do
    test "matches the email in any case and only the right password" do
      {:ok, %{id: id}} = sign_up()
      assert {:ok, %{id: ^id}} = Accounts.authenticate(" AMARA@example.com", password(), "1")
      assert {:error, :no_match} = Accounts.authenticate("amara@example.com", password() <> "x", "1")
      assert {:error, :no_match} = Accounts.authenticate("nobody@example.com", password(), "1")
    end

    test "the demo and data nobody has claimed cannot be signed in to" do
      Accounts.demo_account()
      Repo.insert!(%Account{name: "Old", kind: "unclaimed"})
      assert {:error, :no_match} = Accounts.authenticate("", "", "1")
    end

    test "an unknown email takes as long as a wrong password" do
      rounds = Application.get_env(:volley, :password_rounds)
      Application.put_env(:volley, :password_rounds, 300_000)
      on_exit(fn -> Application.put_env(:volley, :password_rounds, rounds) end)
      {:ok, _} = sign_up()

      quickest = fn email -> Enum.min(for _ <- 1..4, do: elem(:timer.tc(fn -> Limiter.reset(); {:error, :no_match} = Accounts.authenticate(email, "wrong password", "1") end), 0)) end
      {known, unknown} = {quickest.("amara@example.com"), quickest.("nobody@example.com")}
      # Without the same work an unknown email would be answered hundreds of times quicker.
      assert unknown > known / 2 and unknown < known * 2
    end

    test "repeated failures have to wait, and signing in clears the count" do
      {:ok, _} = sign_up()
      for _ <- 1..4, do: assert({:error, :no_match} = Accounts.authenticate("amara@example.com", "wrong password", "1.2.3.4"))
      assert {:ok, _} = Accounts.authenticate("amara@example.com", password(), "1.2.3.4")
      for _ <- 1..5, do: assert({:error, :no_match} = Accounts.authenticate("amara@example.com", "wrong password", "1.2.3.4"))
      # Even with the right password, or guesses would go on being checked.
      assert {:wait, seconds} = Accounts.authenticate("amara@example.com", password(), "1.2.3.4")
      assert seconds in 1..5
      # The person themselves, elsewhere, is not shut out by someone else's guessing.
      assert {:ok, _} = Accounts.authenticate("amara@example.com", password(), "5.6.7.8")
    end

    test "a hash made with fewer rounds is replaced when its owner signs in" do
      {:ok, account} = sign_up()
      rounds = Application.get_env(:volley, :password_rounds)
      Application.put_env(:volley, :password_rounds, rounds + 1)
      on_exit(fn -> Application.put_env(:volley, :password_rounds, rounds) end)
      assert Password.outdated?(account.password_hash)
      {:ok, fresh} = Accounts.authenticate("amara@example.com", password(), "1")
      refute Password.outdated?(fresh.password_hash)
      assert {:ok, _} = Accounts.authenticate("amara@example.com", password(), "1")
    end
  end

  describe "sessions" do
    test "the database holds a hash of the token, and the token is 256 random bits" do
      {:ok, account} = sign_up()
      token = Accounts.create_session(account)
      assert byte_size(token) == 32
      assert [%{token_hash: hash}] = Repo.all(Session)
      assert hash == :crypto.hash(:sha256, token)
      assert Accounts.account_by_token(token).id == account.id
      # What a thief of the database would have is not a way in.
      assert Accounts.account_by_token(hash) == nil
      assert Accounts.account_by_token(nil) == nil
    end

    test "one left alone for 30 days ends, and one in use goes on" do
      {:ok, account} = sign_up()
      age = fn days -> Repo.update_all(Session, set: [renewed_at: DateTime.add(DateTime.utc_now(:second), -days * 86_400 + 60)]) end

      token = Accounts.create_session(account)
      refute Accounts.renew_session(token)
      age.(30)
      assert Accounts.account_by_token(token)
      assert Accounts.renew_session(token)
      age.(30)
      assert Accounts.account_by_token(token)

      Repo.update_all(Session, set: [renewed_at: DateTime.add(DateTime.utc_now(:second), -30 * 86_400)])
      assert Accounts.account_by_token(token) == nil
      # Ended ones are cleared away when somebody signs in.
      Accounts.create_session(account)
      assert length(Repo.all(Session)) == 1
    end

    test "a demo session lasts only while the demo is on" do
      Application.put_env(:volley, :demo, true)
      on_exit(fn -> Application.delete_env(:volley, :demo) end)
      token = Accounts.create_session(Accounts.demo_account())
      assert Accounts.account_by_token(token)
      Application.put_env(:volley, :demo, false)
      assert Accounts.account_by_token(token) == nil
    end
  end

  describe "the account" do
    setup do
      {:ok, account} = sign_up()
      {:ok, account: account, scope: Scope.for_account(account)}
    end

    test "a new password needs the current one and ends the other sessions", %{account: account, scope: scope} do
      here = Accounts.create_session(account)
      there = Accounts.create_session(account)
      somebody_else = Accounts.create_session(other_scope().account)
      new = "another long password"

      assert {:error, :no_match} = Accounts.change_password(scope, "wrong password", new, Accounts.token_hash(here))
      assert {:error, %Ecto.Changeset{}} = Accounts.change_password(scope, password(), "short", Accounts.token_hash(here))
      assert Accounts.account_by_token(there)

      assert {:ok, [ended]} = Accounts.change_password(scope, password(), new, Accounts.token_hash(here))
      assert ended == Accounts.token_hash(there)
      assert Accounts.account_by_token(here)
      refute Accounts.account_by_token(there)
      assert Accounts.account_by_token(somebody_else)
      assert {:error, :no_match} = Accounts.authenticate(account.email, password(), "1")
      assert {:ok, _} = Accounts.authenticate(account.email, new, "1")
    end

    test "guessing the current password is slowed as well", %{scope: scope} do
      for _ <- 1..5, do: assert({:error, :no_match} = Accounts.delete(scope, "wrong password"))
      assert {:wait, _} = Accounts.delete(scope, password())
      assert {:wait, _} = Accounts.change_password(scope, password(), "another long password", "")
    end

    test "deleting it takes everything it had, stops what is sending, and leaves others alone", %{account: account, scope: scope} do
      kept = other_scope()

      c =
        for s <- [scope, kept] do
          as(s, fn ->
            {list, [first | _]} = list_with(3)
            {:ok, c} = Campaigns.launch(campaign(list, %{rate_per_second: 1}))
            Audience.opt_out(first, "manual")
            Audience.delete_contact(s, first.id)
            Settings.put(s, "sender_name", "X")
            Accounts.create_session(s.account)
            c
          end)
        end
        |> hd()

      assert {:error, :no_match} = Accounts.delete(scope, "wrong password")
      assert {:ok, [_]} = Accounts.delete(scope, password())
      refute Volley.Campaigns.Runner.running?(c.id)

      for table <- ~w(contacts lists campaigns messages settings suppressions account_sessions) do
        assert %{rows: [[0]]} = Repo.query!("SELECT count(*) FROM #{table} WHERE account_id = ?", [account.id]), table
        assert %{rows: [[n]]} = Repo.query!("SELECT count(*) FROM #{table} WHERE account_id = ?", [kept.account_id])
        assert n > 0, table
      end

      assert %{rows: [[2]]} = Repo.query!("SELECT count(*) FROM list_members")
      assert Accounts.get(account.id) == nil
    end

    test "a message in the carrier's hands when its account is deleted goes nowhere and breaks nothing", %{scope: scope} do
      as(scope, fn ->
        {list, _} = list_with(1)
        test = self()
        Volley.Carrier.Fake.setup(test, fn _ -> send(test, {:held, self()}); receive do: (:go -> {:ok, "X"}) end)
        {:ok, _} = Campaigns.launch(campaign(list))
        assert_receive {:held, task}, 5000
        {:ok, _} = Accounts.delete(scope, password())
        assert capture_log(fn -> send(task, :go); eventually(fn -> not Process.alive?(task) end) end) == ""
        assert Repo.all(Message) == []
      end)
    end

    test "the demo's shared account has no password, so none can be changed and it cannot be deleted" do
      scope = Scope.for_account(Accounts.demo_account())
      assert {:error, :no_password} = Accounts.delete(scope, "")
      assert {:error, :no_password} = Accounts.change_password(scope, "", "another long password", "")
    end
  end

  test "passwords, tokens and their hashes stay out of the logs" do
    level = Logger.level()
    on_exit(fn -> Logger.configure(level: level) end)
    Logger.configure(level: :debug)

    {secrets, log} =
      with_log(fn ->
        {:ok, account} = sign_up()
        token = Accounts.create_session(account)
        Accounts.account_by_token(token)
        {:ok, _} = Accounts.authenticate(account.email, password(), "1")
        {:ok, _} = Accounts.change_password(Scope.for_account(account), password(), "another long password", Accounts.token_hash(token))
        Accounts.delete_session(token)
        [password(), "another long password", account.password_hash, Accounts.get(account.id).password_hash, inspect(token), inspect(Accounts.token_hash(token))]
      end)

    assert log =~ "accounts"
    for secret <- secrets, do: refute(log =~ secret)
    assert Phoenix.Logger.filter_values(%{"current_password" => "x", "value" => "password=x", "q" => "x"}) == %{"current_password" => "[FILTERED]", "value" => "[FILTERED]", "q" => "x"}
  end

  describe "the operator's command" do
    import ExUnit.CaptureIO

    defp command(args, input \\ ""), do: capture_io(input, fn -> Mix.Tasks.Volley.Account.run(args) end)

    test "lists accounts without their secrets" do
      assert command(["list"]) =~ "No accounts yet"
      {:ok, account} = sign_up()
      output = command(["list"])
      assert output =~ "Harbor Coffee  amara@example.com  holds the carrier"
      refute output =~ account.password_hash
    end

    test "sets a new password and ends every session" do
      {:ok, account} = sign_up()
      token = Accounts.create_session(account)
      assert_raise Mix.Error, ~r/at least 10/, fn -> command(["password", account.email], "short\n") end
      assert Accounts.account_by_token(token)

      output = command(["password", "Amara@example.com"], "a fresh password\n")
      assert output =~ "New password set for amara@example.com"
      refute output =~ "a fresh password"
      refute Accounts.account_by_token(token)
      assert {:ok, _} = Accounts.authenticate(account.email, "a fresh password", "1")
    end

    test "moves the carrier" do
      {:ok, first} = sign_up()
      {:ok, second} = sign_up(%{"email" => "second@example.com"})
      command(["carrier", "second@example.com"])
      assert Accounts.carrier_scope().account_id == second.id
      refute Accounts.holds_carrier?(Scope.for_account(first))
      # Giving it to the one that has it changes nothing.
      command(["carrier", "second@example.com"])
      assert Accounts.carrier_scope().account_id == second.id
    end

    test "says what it did not understand" do
      assert_raise Mix.Error, ~r/no account with the email/, fn -> command(["password", "nobody@example.com"]) end
      assert_raise Mix.Error, ~r/^Use:/, fn -> command(["delete"]) end
    end
  end

  test "filling in the demo touches only the demo account" do
    {:ok, account} = sign_up()
    {:ok, _} = Audience.create_contact(Scope.for_account(account), %{phone: "+14155550101"})
    assert Volley.Demo.seed_if_empty() == :seeded
    assert Volley.Demo.seed_if_empty() == :already
    demo = Scope.for_account(Accounts.demo_account())
    assert Audience.count_contacts(demo) == 1480
    assert Accounts.name(demo) == "Northwind Outfitters"
    refute Accounts.holds_carrier?(demo)
    assert Audience.count_contacts(Scope.for_account(account)) == 1
    assert Repo.aggregate(Contact, :count) == 1481
  end
end
