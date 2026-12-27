defmodule Volley.Repo.Migrations.CreateTables do
  use Ecto.Migration

  def change do
    create table(:settings, primary_key: false) do
      add :key, :string, primary_key: true
      add :value, :text
    end

    create table(:contacts) do
      add :phone, :string, null: false
      add :first_name, :string
      add :last_name, :string
      add :email, :string
      add :company, :string
      add :timezone, :string
      add :tags, {:array, :string}, null: false, default: []
      add :fields, :map, null: false, default: %{}
      add :status, :string, null: false, default: "subscribed"
      add :opted_out_at, :utc_datetime
      add :opt_out_source, :string
      add :last_inbound_at, :utc_datetime
      add :unread, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create unique_index(:contacts, [:phone])
    create index(:contacts, [:status])
    create index(:contacts, [:last_inbound_at])

    create table(:lists) do
      add :name, :string, null: false
      add :description, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:lists, [:name])

    create table(:list_members, primary_key: false) do
      add :list_id, references(:lists, on_delete: :delete_all), null: false
      add :contact_id, references(:contacts, on_delete: :delete_all), null: false
    end

    create unique_index(:list_members, [:list_id, :contact_id])
    create index(:list_members, [:contact_id])

    create table(:campaigns) do
      add :name, :string, null: false
      add :body, :text, null: false
      add :list_id, references(:lists, on_delete: :nilify_all)
      add :status, :string, null: false, default: "draft"
      add :scheduled_at, :utc_datetime
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime
      add :rate_per_second, :integer, null: false, default: 10
      add :quiet_hours, :boolean, null: false, default: true
      timestamps(type: :utc_datetime)
    end

    create index(:campaigns, [:status])

    create table(:messages) do
      add :campaign_id, references(:campaigns, on_delete: :delete_all)
      add :contact_id, references(:contacts, on_delete: :delete_all), null: false
      add :direction, :string, null: false
      add :kind, :string, null: false
      add :body, :text, null: false
      add :segments, :integer, null: false, default: 1
      add :status, :string, null: false
      add :error, :string
      add :carrier_id, :string
      add :attempts, :integer, null: false, default: 0
      add :not_before, :utc_datetime
      add :cost_micros, :integer, null: false, default: 0
      add :sent_at, :utc_datetime
      add :delivered_at, :utc_datetime
      add :replied_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    # One message per contact per campaign: launching twice cannot text anyone twice.
    create unique_index(:messages, [:campaign_id, :contact_id],
             where: "kind = 'campaign'",
             name: :messages_one_per_campaign_contact
           )

    create index(:messages, [:campaign_id, :status])
    create index(:messages, [:contact_id, :id])
    create index(:messages, [:carrier_id])
    create index(:messages, [:sent_at])
  end
end
