defmodule Volley.List do
  use Ecto.Schema
  import Ecto.Changeset

  schema "lists" do
    field :account_id, :integer
    field :name, :string
    field :description, :string
    timestamps(type: :utc_datetime)
  end

  def changeset(list, attrs) do
    list
    |> cast(attrs, [:name, :description])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name], message: "is needed")
    |> validate_length(:name, max: 80)
    |> unique_constraint(:name, name: :lists_account_id_name_index, message: "is already used by another list")
  end
end
