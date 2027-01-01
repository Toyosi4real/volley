defmodule Volley.Accounts.Account do
  @moduledoc """
  A business that uses this Volley. Its name is the workspace's name.

  `kind` is `owner` for an account somebody signed up for, `demo` for the
  shared sample workspace, and `unclaimed` for the one that holds what was in
  the database before there were accounts, until the first person signs up.

  `carrier` is `server` for the one account whose messages go through the
  carrier the server is connected to, and `simulator` for the others.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "accounts" do
    field :name, :string
    field :email, :string
    field :password_hash, :string, redact: true
    field :password, :string, virtual: true, redact: true
    field :kind, :string, default: "owner"
    field :carrier, :string, default: "simulator"
    timestamps(type: :utc_datetime)
  end

  def sign_up_changeset(account, attrs) do
    account
    |> cast(attrs, [:email])
    |> name_changeset(attrs)
    |> update_change(:email, &normalize_email/1)
    |> validate_required([:email], message: "Enter your email address.")
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/, message: "That is not an email address.")
    |> validate_length(:email, max: 160, message: "That email address is too long.")
    |> password_changeset(attrs)
    |> unique_email()
  end

  def unique_email(changeset), do: unique_constraint(changeset, :email, message: "There is already an account with this email.")

  def name_changeset(account, attrs) do
    account
    |> cast(attrs, [:name])
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name], message: "Enter the name of your business.")
    |> validate_length(:name, max: 60, message: "Keep the name to 60 characters.")
  end

  # The upper limit only keeps somebody from making the server hash a book.
  def password_changeset(account, attrs) do
    account
    |> cast(attrs, [:password], empty_values: [nil, ""])
    |> validate_required([:password], message: "Choose a password.")
    |> validate_length(:password, min: 10, message: "Use at least 10 characters.")
    |> validate_length(:password, max: 200, message: "Use at most 200 characters.")
  end

  def normalize_email(nil), do: nil
  def normalize_email(email), do: email |> String.trim() |> String.downcase()
end
