defmodule Volley.Suppression do
  @moduledoc "A number that opted out and no longer has a contact: kept so the opt-out survives the deletion."
  use Ecto.Schema

  @primary_key {:phone, :string, autogenerate: false}
  schema "suppressions" do
    field :opted_out_at, :utc_datetime
    field :source, :string
  end
end
