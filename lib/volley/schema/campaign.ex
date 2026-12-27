defmodule Volley.Campaign do
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draft scheduled running paused completed cancelled)

  schema "campaigns" do
    field :name, :string
    field :body, :string
    field :status, :string, default: "draft"
    field :scheduled_at, :utc_datetime
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    field :rate_per_second, :integer, default: 10
    field :quiet_hours, :boolean, default: true
    belongs_to :list, Volley.List
    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def changeset(campaign, attrs) do
    campaign
    |> cast(attrs, [:name, :body, :list_id, :scheduled_at, :rate_per_second, :quiet_hours])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name], message: "is needed")
    |> validate_required([:body], message: "is empty")
    |> validate_required([:list_id], message: "has not been chosen")
    |> validate_length(:name, max: 120)
    |> validate_number(:rate_per_second, greater_than: 0, less_than_or_equal_to: 100, message: "must be from 1 to 100 a second")
    |> validate_body()
    |> foreign_key_constraint(:list_id)
  end

  defp validate_body(changeset) do
    validate_change(changeset, :body, fn :body, body ->
      count = Volley.Segments.count(body)
      bad = Volley.Template.malformed(body)

      cond do
        String.trim(body) == "" -> [body: "is empty"]
        bad != [] -> [body: "has a merge field that is not written correctly: #{Enum.join(bad, ", ")}"]
        count.segments > 10 -> [body: "is too long: carriers accept at most 10 parts, and this is #{count.segments}"]
        true -> []
      end
    end)
  end
end
