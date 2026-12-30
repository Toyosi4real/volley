defmodule Volley.Repo.Migrations.CreateSuppressions do
  use Ecto.Migration

  def change do
    # Numbers that opted out and whose contact was later deleted. The opt-out
    # has to outlive the contact, or importing the same file again would
    # quietly resubscribe them.
    create table(:suppressions, primary_key: false) do
      add :phone, :string, primary_key: true
      add :opted_out_at, :utc_datetime
      add :source, :string
    end
  end
end
