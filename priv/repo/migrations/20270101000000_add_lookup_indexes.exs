defmodule Volley.Repo.Migrations.AddLookupIndexes do
  use Ecto.Migration

  def change do
    # Both are looked up on every page and after every reply, and were a pass
    # over every contact. Each holds only the few rows that matter.
    create index(:contacts, [:unread], where: "unread > 0")
    create index(:contacts, [:opt_out_source], where: "opt_out_source IS NOT NULL")
  end
end
