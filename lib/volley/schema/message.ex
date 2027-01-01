defmodule Volley.Message do
  use Ecto.Schema

  schema "messages" do
    field :account_id, :integer
    field :direction, :string
    # campaign | reply (typed by a person) | auto (keyword response) | inbound
    field :kind, :string
    field :body, :string
    field :segments, :integer, default: 1
    # outbound: queued, sending, sent, delivered, failed, skipped, cancelled; inbound: received
    field :status, :string
    field :error, :string
    field :carrier_id, :string
    field :attempts, :integer, default: 0
    field :not_before, :utc_datetime
    field :cost_micros, :integer, default: 0
    field :sent_at, :utc_datetime
    field :delivered_at, :utc_datetime
    field :replied_at, :utc_datetime
    # In an A/B test: which variant this person gets ("a" or "b"), and whether they are in the test group.
    field :variant, :string
    field :ab_sample, :boolean, default: false
    belongs_to :campaign, Volley.Campaign
    belongs_to :contact, Volley.Contact
    timestamps(type: :utc_datetime)
  end
end
