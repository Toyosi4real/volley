defmodule Volley.Suppression do
  @moduledoc "A number that opted out and no longer has a contact: kept so the opt-out survives the deletion."
  use Ecto.Schema

  @primary_key false
  schema "suppressions" do
    field :account_id, :integer, primary_key: true
    field :phone, :string, primary_key: true
    field :opted_out_at, :utc_datetime
    field :source, :string
  end
end
