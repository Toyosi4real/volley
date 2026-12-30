defmodule Volley.Repo.Migrations.AddCampaignStopReason do
  use Ecto.Migration

  def change do
    alter table(:campaigns) do
      # Why Volley cancelled a campaign by itself; empty when a person did.
      add :stop_reason, :string
    end
  end
end
