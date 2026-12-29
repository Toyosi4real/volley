defmodule Volley.Repo.Migrations.AddAbTests do
  use Ecto.Migration

  def change do
    alter table(:campaigns) do
      add :ab_test, :boolean, null: false, default: false
      add :body_b, :text
      # Share of the list that takes part in the test, split evenly between A and B.
      add :ab_sample_percent, :integer, null: false, default: 20
      add :ab_wait_minutes, :integer, null: false, default: 60
      # What to do when the test has no clear winner: send "a", or "ask".
      add :ab_fallback, :string, null: false, default: "a"
      # testing -> waiting -> decided, or -> undecided -> decided when a person is asked.
      add :ab_phase, :string
      add :ab_decide_at, :utc_datetime
      add :ab_decided_at, :utc_datetime
      add :ab_winner, :string
      # The figures the decision was made on, kept so the report can say why.
      add :ab_result, :map
    end

    alter table(:messages) do
      add :variant, :string
      add :ab_sample, :boolean, null: false, default: false
    end
  end
end
