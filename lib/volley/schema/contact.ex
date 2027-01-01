defmodule Volley.Contact do
  use Ecto.Schema
  import Ecto.Changeset

  schema "contacts" do
    field :account_id, :integer
    field :phone, :string
    field :first_name, :string
    field :last_name, :string
    field :email, :string
    field :company, :string
    field :timezone, :string
    field :tags, {:array, :string}, default: []
    field :fields, :map, default: %{}
    field :status, :string, default: "subscribed"
    field :opted_out_at, :utc_datetime
    field :opt_out_source, :string
    field :last_inbound_at, :utc_datetime
    field :unread, :integer, default: 0
    timestamps(type: :utc_datetime)
  end

  def changeset(contact, attrs, country \\ "US") do
    contact
    |> cast(attrs, [:phone, :first_name, :last_name, :email, :company, :timezone, :tags])
    |> validate_required([:phone], message: "is needed")
    |> normalize_phone(country)
    |> validate_length(:first_name, max: 80)
    |> validate_length(:last_name, max: 80)
    |> name_zone()
    |> unique_constraint(:phone, name: :contacts_account_id_phone_index, message: "is already one of your contacts")
  end

  defp name_zone(changeset) do
    with zone when is_binary(zone) <- get_change(changeset, :timezone) do
      case Volley.QuietHours.parse_zone(zone) do
        {:ok, name} -> put_change(changeset, :timezone, name)
        :error -> add_error(changeset, :timezone, "is not a known time zone")
      end
    else
      _ -> changeset
    end
  end

  defp normalize_phone(changeset, country) do
    case get_change(changeset, :phone) do
      nil ->
        changeset

      raw ->
        case Volley.Phone.normalize(raw, country) do
          {:ok, phone} -> put_change(changeset, :phone, phone)
          {:error, why} -> add_error(changeset, :phone, "is not a phone number we can text (#{why})")
        end
    end
  end

  def name(%{first_name: f, last_name: l}) do
    case [f, l] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ") do
      "" -> nil
      name -> name
    end
  end
end
