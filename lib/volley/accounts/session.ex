defmodule Volley.Accounts.Session do
  @moduledoc """
  One signed-in browser. Only a SHA-256 of its token is stored, so a copy of
  the database signs nobody in.
  """
  use Ecto.Schema

  schema "account_sessions" do
    field :token_hash, :binary, redact: true
    field :renewed_at, :utc_datetime
    belongs_to :account, Volley.Accounts.Account
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
