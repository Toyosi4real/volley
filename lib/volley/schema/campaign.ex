defmodule Volley.Campaign do
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(draft scheduled running paused completed cancelled)

  schema "campaigns" do
    field :account_id, :integer
    field :name, :string
    field :body, :string
    field :status, :string, default: "draft"
    field :scheduled_at, :utc_datetime
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    field :stop_reason, :string
    field :rate_per_second, :integer, default: 10
    field :quiet_hours, :boolean, default: true
    field :ab_test, :boolean, default: false
    field :body_b, :string
    field :ab_sample_percent, :integer, default: 20
    field :ab_wait_minutes, :integer, default: 60
    field :ab_fallback, :string, default: "a"
    field :ab_phase, :string
    field :ab_decide_at, :utc_datetime
    field :ab_decided_at, :utc_datetime
    field :ab_winner, :string
    field :ab_result, :map
    belongs_to :list, Volley.List
    timestamps(type: :utc_datetime)
  end

  def statuses, do: @statuses

  def changeset(campaign, attrs) do
    campaign
    |> cast(attrs, [:name, :body, :list_id, :scheduled_at, :rate_per_second, :quiet_hours, :ab_test, :body_b, :ab_sample_percent, :ab_wait_minutes, :ab_fallback])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name], message: "is needed")
    |> validate_required([:body], message: "is empty")
    |> validate_required([:list_id], message: "has not been chosen")
    |> validate_length(:name, max: 120)
    |> validate_number(:rate_per_second, greater_than: 0, less_than_or_equal_to: 100, message: "must be from 1 to 100 a second")
    |> validate_body(:body)
    |> validate_ab()
    |> foreign_key_constraint(:list_id)
  end

  @doc "The text of a variant: `\"a\"` is the campaign's own message, `\"b\"` the second one of an A/B test."
  def variant_body(%__MODULE__{} = c, "b"), do: c.body_b
  def variant_body(%__MODULE__{} = c, _), do: c.body

  # Without a test the second message is dropped, so a draft never carries one it will not send.
  defp validate_ab(changeset) do
    if get_field(changeset, :ab_test) do
      changeset
      |> validate_required([:body_b], message: "is empty")
      |> validate_body(:body_b)
      |> validate_change(:body_b, fn :body_b, b -> if String.trim(b) == String.trim(get_field(changeset, :body) || ""), do: [body_b: "is the same as variant A"], else: [] end)
      |> validate_number(:ab_sample_percent, greater_than_or_equal_to: 5, less_than_or_equal_to: 50, message: "must be from 5 to 50 percent of the list")
      |> validate_number(:ab_wait_minutes, greater_than_or_equal_to: 1, less_than_or_equal_to: 4320, message: "must be from 1 minute to 3 days")
      |> validate_inclusion(:ab_fallback, ["a", "ask"])
    else
      put_change(changeset, :body_b, nil)
    end
  end

  defp validate_body(changeset, field) do
    validate_change(changeset, field, fn ^field, body ->
      count = Volley.Segments.count(body)
      bad = Volley.Template.malformed(body)

      cond do
        String.trim(body) == "" -> [{field, "is empty"}]
        bad != [] -> [{field, "has a merge field that is not written correctly: #{Enum.join(bad, ", ")}"}]
        count.segments > 10 -> [{field, "is too long: carriers accept at most 10 parts, and this is #{count.segments}"}]
        true -> []
      end
    end)
  end
end
