defmodule Volley.AccountsMigrationTest do
  # Takes a database file from the version before accounts to this one, as an upgrade does.
  use ExUnit.Case, async: false
  alias Volley.{Accounts, Audience, Campaigns, Messaging, Repo, Settings}
  alias Volley.Accounts.Scope

  @before 20_270_101_999_999
  @now "2026-12-01T10:00:00"

  # Compiled once, as a server does it. Compiling them again for every test only fills the screen with warnings.
  setup_all do
    Code.put_compiler_option(:ignore_module_conflict, true)

    migrations =
      for file <- Path.wildcard("priv/repo/migrations/*.exs") do
        [{module, _} | _] = Code.compile_file(file)
        {version, _} = file |> Path.basename() |> Integer.parse()
        {version, module}
      end

    Code.put_compiler_option(:ignore_module_conflict, false)
    %{migrations: migrations}
  end

  setup %{migrations: migrations} do
    Process.put(:migrations, migrations)
    file = Path.join(System.tmp_dir!(), "volley-upgrade-#{System.unique_integer([:positive])}.db")
    options = :volley |> Application.fetch_env!(Repo) |> Keyword.merge(name: nil, database: file, pool: DBConnection.ConnectionPool, pool_size: 1)
    {:ok, pid} = Repo.start_link(options)
    before = Repo.put_dynamic_repo(pid)

    on_exit(fn ->
      Repo.put_dynamic_repo(before)
      for f <- [file, file <> "-wal", file <> "-shm"], do: File.rm(f)
    end)

    migrate(to: @before)
    %{pid: pid}
  end

  defp migrate(opts), do: Ecto.Migrator.run(Repo, Process.get(:migrations), :up, Keyword.merge([dynamic_repo: Repo.get_dynamic_repo(), log: false], if(opts == [], do: [all: true], else: opts)))
  defp sql(q, params \\ []), do: Repo.query!(q, params).rows

  defp old_contact(id, phone, status \\ "subscribed") do
    sql("INSERT INTO contacts (id, phone, first_name, status, tags, fields, unread, last_inbound_at, inserted_at, updated_at) VALUES (?, ?, 'Amara', ?, '[]', '{}', 1, ?, ?, ?)", [id, phone, status, @now, @now, @now])
  end

  defp old_data do
    old_contact(1, "+14155550101")
    old_contact(2, "+442079460000", "opted_out")
    sql("INSERT INTO lists (id, name, inserted_at, updated_at) VALUES (1, 'Regulars', ?, ?)", [@now, @now])
    sql("INSERT INTO list_members (list_id, contact_id) VALUES (1, 1), (1, 2)")
    sql("INSERT INTO campaigns (id, name, body, list_id, status, inserted_at, updated_at) VALUES (1, 'Sale', 'Hi', 1, 'running', ?, ?)", [@now, @now])
    sql("INSERT INTO messages (id, contact_id, campaign_id, direction, kind, body, status, inserted_at, updated_at) VALUES (1, 1, 1, 'outbound', 'campaign', 'Hi', 'queued', ?, ?), (2, 1, 1, 'inbound', 'inbound', 'Hello', 'received', ?, ?)", [@now, @now, @now, @now])
    sql("INSERT INTO settings (key, value) VALUES ('workspace', 'Harbor Coffee'), ('default_country', 'GB')")
    sql("INSERT INTO suppressions (phone, opted_out_at, source) VALUES ('+14155550199', ?, 'keyword')", [@now])
  end

  test "everything stored is kept, and belongs to the first person to sign up" do
    old_data()
    migrate([])

    assert Accounts.unclaimed?()
    assert [%{name: "Harbor Coffee", kind: "unclaimed", carrier: "server", email: nil}] = Accounts.list()
    # Replies go on being taken in, and campaigns on sending, before anybody has signed up.
    assert %{account_id: id} = Accounts.carrier_scope()
    assert [[1, ^id]] = sql("SELECT id, account_id FROM campaigns WHERE status = 'running'")

    {:ok, account} = Accounts.sign_up(%{"name" => "Harbor Coffee Co", "email" => "a@example.com", "password" => "a long enough password"})
    scope = Scope.for_account(account)
    assert Audience.count_contacts(scope) == 2
    assert Audience.get_contact(scope, 2).status == "opted_out"
    assert [%{name: "Regulars", total: 2}] = Audience.lists(scope)
    assert %{name: "Sale", status: "running", list: %{name: "Regulars"}} = Campaigns.get(scope, 1)
    assert [%{body: "Hello"}] = Messaging.thread(scope, 1)
    assert Messaging.unread_count(scope) == 2
    assert %{"workspace" => "Harbor Coffee Co", "default_country" => "GB"} = Settings.all(scope)
    # A number that opted out before it was deleted is still remembered.
    assert {:ok, %{status: "opted_out"}} = Audience.create_contact(scope, %{phone: "+14155550199"})

    {:ok, second} = Accounts.sign_up(%{"name" => "Next door", "email" => "b@example.com", "password" => "a long enough password"})
    assert Audience.count_contacts(Scope.for_account(second)) == 0
    assert Settings.get(Scope.for_account(second), "default_country") == "US"
    assert sql("PRAGMA foreign_key_check") == []
    assert sql("PRAGMA integrity_check") == [["ok"]]
  end

  test "a database with only the sample data becomes the demo, and waits for nobody" do
    for i <- 1..3, do: old_contact(i, "+1212555010#{i}")
    sql("INSERT INTO settings (key, value) VALUES ('workspace', 'Northwind Outfitters')")
    migrate([])
    assert [%{kind: "demo", carrier: "simulator"} = demo] = Accounts.list()
    refute Accounts.unclaimed?()
    assert Accounts.demo_account().id == demo.id
    assert Audience.count_contacts(Scope.for_account(demo)) == 3
  end

  test "one real number among the sample data keeps all of it out of the shared demo" do
    old_contact(1, "+12125550101")
    old_contact(2, "+14155551234")
    sql("INSERT INTO settings (key, value) VALUES ('workspace', 'Northwind Outfitters')")
    migrate([])
    assert [%{kind: "unclaimed"}] = Accounts.list()
  end

  test "an empty database gets no account at all" do
    migrate([])
    assert Accounts.list() == []
    {:ok, first} = Accounts.sign_up(%{"name" => "A", "email" => "a@example.com", "password" => "a long enough password"})
    assert first.carrier == "server"
  end

  test "searches within one account go through an index" do
    migrate([])
    plan = fn q -> sql("EXPLAIN QUERY PLAN " <> q) |> Enum.map_join("\n", &List.last/1) end
    assert plan.("SELECT * FROM contacts WHERE phone = 'x' AND account_id = 1") =~ "contacts_account_id_phone_index"
    assert plan.("SELECT count(*) FROM contacts WHERE unread > 0 AND account_id = 1") =~ "contacts_account_id_unread_index"
    # The account is not what a campaign's own messages are looked up by.
    assert plan.("SELECT * FROM messages WHERE campaign_id = 1 AND status = 'queued' AND +account_id = 1 ORDER BY id") =~ "campaign_id"
    assert plan.("SELECT * FROM messages WHERE contact_id = 1 AND +account_id = 1 ORDER BY id") =~ "contact_id"
  end
end
