defmodule Volley.Repo.Migrations.AddAccounts do
  @moduledoc """
  Everything stored gets an account it belongs to.

  What is already in the database goes to one placeholder account, which the
  first person to sign up takes over, so nothing is lost and nobody else
  sees it. A database that holds nothing but the sample data becomes the demo
  account instead.
  """
  use Ecto.Migration

  @owned ~w(contacts lists campaigns messages)

  def up do
    create table(:accounts) do
      add :name, :string, null: false
      add :email, :string
      add :password_hash, :string
      add :kind, :string, null: false, default: "owner"
      add :carrier, :string, null: false, default: "simulator"
      timestamps(type: :utc_datetime)
    end

    create unique_index(:accounts, [:email])
    # One of each at most: the data waiting for an owner, the demo, and the account that holds the carrier.
    create unique_index(:accounts, [:kind], where: "kind <> 'owner'", name: :accounts_one_of_a_kind)
    create unique_index(:accounts, [:carrier], where: "carrier = 'server'", name: :accounts_one_carrier)

    create table(:account_sessions) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :renewed_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:account_sessions, [:token_hash])
    create index(:account_sessions, [:account_id])
    create index(:account_sessions, [:renewed_at])

    # The sample shop is told from a real one by its name and by every number being in the range reserved for fiction.
    execute """
    INSERT INTO accounts (name, kind, carrier, inserted_at, updated_at)
    SELECT name, kind, CASE kind WHEN 'demo' THEN 'simulator' ELSE 'server' END, strftime('%Y-%m-%dT%H:%M:%S', 'now'), strftime('%Y-%m-%dT%H:%M:%S', 'now')
    FROM (
      SELECT
        COALESCE((SELECT value FROM settings WHERE key = 'workspace'), 'My workspace') AS name,
        CASE WHEN (SELECT value FROM settings WHERE key = 'workspace') = 'Northwind Outfitters'
              AND EXISTS (SELECT 1 FROM contacts)
              AND NOT EXISTS (SELECT 1 FROM contacts WHERE phone NOT LIKE '+1___55501__')
             THEN 'demo' ELSE 'unclaimed' END AS kind
    )
    WHERE EXISTS (SELECT 1 FROM contacts) OR EXISTS (SELECT 1 FROM lists) OR EXISTS (SELECT 1 FROM campaigns)
       OR EXISTS (SELECT 1 FROM settings) OR EXISTS (SELECT 1 FROM suppressions)
    """

    # SQLite cannot add a required column to a table with rows in it, and rebuilding these
    # tables would take every message with it, so the triggers below do what NOT NULL would.
    for table <- @owned do
      alter table(table) do
        add :account_id, references(:accounts, on_delete: :delete_all)
      end

      execute "UPDATE #{table} SET account_id = (SELECT id FROM accounts)"
    end

    drop index(:contacts, [:phone])
    drop index(:contacts, [:status])
    drop index(:contacts, [:last_inbound_at])
    drop index(:contacts, [:unread])
    drop index(:contacts, [:opt_out_source])
    drop index(:lists, [:name])
    drop index(:messages, [:sent_at])

    create unique_index(:contacts, [:account_id, :phone])
    create index(:contacts, [:account_id])
    create index(:contacts, [:account_id, :status])
    create index(:contacts, [:account_id, :last_inbound_at])
    create index(:contacts, [:account_id, :unread], where: "unread > 0")
    create index(:contacts, [:account_id, :opt_out_source], where: "opt_out_source IS NOT NULL")
    create unique_index(:lists, [:account_id, :name])
    create index(:campaigns, [:account_id])
    create index(:messages, [:account_id, :sent_at])

    # Both had a key of their own that is now only unique within an account.
    create table(:settings_by_account, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :key, :string, null: false
      add :value, :text
    end

    # The workspace's name has become the account's.
    execute "INSERT INTO settings_by_account (account_id, key, value) SELECT (SELECT id FROM accounts), key, value FROM settings WHERE key <> 'workspace'"
    drop table(:settings)
    rename table(:settings_by_account), to: table(:settings)
    create unique_index(:settings, [:account_id, :key])

    create table(:suppressions_by_account, primary_key: false) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :phone, :string, null: false
      add :opted_out_at, :utc_datetime
      add :source, :string
    end

    execute "INSERT INTO suppressions_by_account (account_id, phone, opted_out_at, source) SELECT (SELECT id FROM accounts), phone, opted_out_at, source FROM suppressions"
    drop table(:suppressions)
    rename table(:suppressions_by_account), to: table(:suppressions)
    create unique_index(:suppressions, [:account_id, :phone])

    for table <- @owned do
      guard "#{table}_need_account", "INSERT ON #{table}", "NEW.account_id IS NULL", "#{table}.account_id is missing"
      guard "#{table}_keep_account", "UPDATE OF account_id ON #{table}", "NEW.account_id IS NOT OLD.account_id", "#{table}.account_id cannot change"
    end

    # Whatever the code does, a row of one account never points at a row of another.
    of = fn table, id -> "(SELECT account_id FROM #{table} WHERE id = NEW.#{id})" end

    for event <- ["INSERT", "UPDATE"] do
      name = String.downcase(event)
      guard "list_members_one_account_#{name}", "#{event} ON list_members", "#{of.("lists", "list_id")} <> #{of.("contacts", "contact_id")}", "the list and the contact belong to different accounts"
    end

    for {event, name} <- [{"INSERT", "insert"}, {"UPDATE OF list_id", "update"}] do
      guard "campaigns_one_account_#{name}", "#{event} ON campaigns", "NEW.account_id <> #{of.("lists", "list_id")}", "the campaign and its list belong to different accounts"
    end

    for {event, name} <- [{"INSERT", "insert"}, {"UPDATE OF campaign_id, contact_id", "update"}] do
      guard "messages_one_account_#{name}", "#{event} ON messages", "NEW.account_id <> #{of.("contacts", "contact_id")} OR NEW.account_id <> #{of.("campaigns", "campaign_id")}", "the message belongs to a different account from its contact or campaign"
    end
  end

  def down, do: raise(Ecto.MigrationError, "the data of several accounts cannot be put back into one")

  defp guard(name, event, condition, message) do
    execute "CREATE TRIGGER #{name} BEFORE #{event} WHEN #{condition} BEGIN SELECT RAISE(ABORT, '#{message}'); END"
  end
end
