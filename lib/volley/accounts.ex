defmodule Volley.Accounts do
  @moduledoc """
  Signing up, signing in, and what can be done to an account.

  An account is one business: one email, one password, and everything that
  is stored for it. See `Volley.Accounts.Scope` for how that is kept apart.
  """
  import Ecto.Query
  alias Volley.{Repo, Campaign, Events}
  alias Volley.Accounts.{Account, Session, Scope, Password, Limiter}

  @session_days 30

  # For every statement that carries a password's or a token's hash: in
  # development Ecto logs statements with their values.
  @unlogged [log: false]

  def session_days, do: @session_days

  # ---- who there is ----

  def get(id), do: Repo.get(Account, id)
  def get_by_email(email), do: Repo.get_by(Account, email: Account.normalize_email(email))
  def list, do: Repo.all(from a in Account, order_by: a.id)

  @doc "Whether anybody has signed up yet."
  def anyone?, do: Repo.exists?(from a in Account, where: a.kind == "owner")

  @doc "Whether there is data from before accounts, which the next person to sign up takes over."
  def unclaimed?, do: Repo.exists?(from a in Account, where: a.kind == "unclaimed")

  def name(%{account_id: id}), do: Repo.one(from a in Account, where: a.id == ^id, select: a.name)

  @doc "The shared account of the sample data, made if there is none."
  def demo_account do
    Repo.insert!(%Account{kind: "demo", name: "Demo"}, on_conflict: :nothing)
    Repo.get_by!(Account, kind: "demo")
  end

  # ---- signing up ----

  @doc """
  Makes an account. The first one takes over whatever was in the database
  before there were accounts, and holds the server's carrier connection if
  nobody does.
  """
  def sign_up(attrs) do
    changeset = Account.sign_up_changeset(%Account{}, attrs)

    with %{valid?: true} <- changeset,
         email = Ecto.Changeset.get_field(changeset, :email),
         nil <- get_by_email(email) do
      # Hashing is slow on purpose, and is done before the database is locked for writing.
      hash = Password.hash(Ecto.Changeset.get_field(changeset, :password))
      fields = %{name: Ecto.Changeset.get_field(changeset, :name), email: email, password_hash: hash}

      Repo.transaction(fn ->
        waiting = Repo.get_by(Account, kind: "unclaimed")

        result =
          if waiting do
            waiting |> Ecto.Changeset.change(Map.put(fields, :kind, "owner")) |> Account.unique_email() |> Repo.update(@unlogged)
          else
            first? = not anyone?() and not Repo.exists?(from a in Account, where: a.carrier == "server")
            %Account{carrier: if(first?, do: "server", else: "simulator")} |> Ecto.Changeset.change(fields) |> Account.unique_email() |> Repo.insert(@unlogged)
          end

        case result do
          {:ok, account} -> account
          {:error, failed} -> Repo.rollback(%{changeset | errors: failed.errors, valid?: false, action: :insert})
        end
      end)
    else
      %Account{} -> {:error, changeset |> Ecto.Changeset.add_error(:email, "There is already an account with this email.", constraint: :unique) |> Map.put(:action, :insert)}
      %Ecto.Changeset{} -> {:error, %{changeset | action: :insert}}
    end
  end

  # ---- signing in ----

  @doc """
  The account with this email and password. An unknown email and a wrong
  password get the same answer after the same work. `address` is where the
  try comes from; see `Volley.Accounts.Limiter` for what slows repeated ones.
  """
  def authenticate(email, password, address) when is_binary(email) and is_binary(password) do
    email = Account.normalize_email(email)
    {pair, wide} = {{:pair, email, address}, [{:email, email}, {:address, address}]}

    with :ok <- Limiter.take([pair | wide]) do
      account = Repo.get_by(Account, email: email)

      if Password.valid?(password, account && account.password_hash) do
        Limiter.succeeded([pair], wide)
        {:ok, freshen_hash(account, password)}
      else
        {:error, :no_match}
      end
    end
  end

  # The one moment the password is at hand, so a hash made when fewer rounds were the rule is replaced.
  defp freshen_hash(account, password) do
    if Password.outdated?(account.password_hash), do: account |> Ecto.Changeset.change(password_hash: Password.hash(password)) |> Repo.update!(@unlogged), else: account
  end

  # ---- sessions ----

  @doc "Starts a session and returns its token, which is stored nowhere but in the browser."
  def create_session(%Account{} = account) do
    now = now()
    Repo.delete_all(from s in Session, where: s.renewed_at <= ^oldest(now))
    token = :crypto.strong_rand_bytes(32)
    Repo.insert!(%Session{account_id: account.id, token_hash: token_hash(token), renewed_at: now}, @unlogged)
    token
  end

  @doc "The account a token signs in, or nil if the session has ended or run out."
  def account_by_token(token) when is_binary(token), do: token |> token_hash() |> account_by_token_hash()
  def account_by_token(_), do: nil

  def account_by_token_hash(hash) do
    account = Repo.one(from(s in Session, join: a in assoc(s, :account), where: s.token_hash == ^hash and s.renewed_at > ^oldest(now()), select: a), @unlogged)
    # Turning the demo off closes it to those already inside as well.
    if account && (account.kind != "demo" or Volley.Demo.enabled?()), do: account
  end

  @doc "Lets a session in use run on for another #{@session_days} days. At most once a day; true when it did."
  def renew_session(token) do
    now = now()
    {n, _} = Repo.update_all(from(s in Session, where: s.token_hash == ^token_hash(token) and s.renewed_at < ^DateTime.add(now, -1, :day)), [set: [renewed_at: now]], @unlogged)
    n > 0
  end

  @doc "Ends one session. Like the other functions that end sessions, returns the hashes of their tokens, so their open pages can be closed."
  def delete_session(token), do: end_sessions(from s in Session, where: s.token_hash == ^token_hash(token))

  def delete_all_sessions(%{account_id: id}), do: end_sessions(from s in Session, where: s.account_id == ^id)

  defp end_sessions(query) do
    {_, hashes} = Repo.delete_all(select(query, [s], s.token_hash), @unlogged)
    hashes
  end

  def token_hash(token), do: :crypto.hash(:sha256, token)

  defp oldest(now), do: DateTime.add(now, -@session_days, :day)

  # ---- the account page ----

  def rename(scope, name) do
    with {:ok, account} <- Account |> Repo.get!(scope.account_id) |> Account.name_changeset(%{"name" => name}) |> Repo.update() do
      Events.broadcast(scope, "nav", :renamed)
      {:ok, account}
    end
  end

  @doc """
  Changes the password, given the current one, and ends every session but
  the one whose token has the hash `keep`. Returns `{:ok, ended}`, the hashes of the ended
  sessions' tokens.
  """
  def change_password(scope, current, new, keep) do
    with {:ok, account} <- confirm(scope, current),
         %{valid?: true} <- Account.password_changeset(account, %{"password" => new}) do
      set_password(account, new, from(s in Session, where: s.token_hash != ^keep))
    else
      %Ecto.Changeset{} = changeset -> {:error, %{changeset | action: :update}}
      refused -> refused
    end
  end

  @doc "Sets a new password without the old one and ends every session. Only for whoever runs the server; see `mix volley.account`."
  def reset_password(%Account{kind: "owner"} = account, new) do
    case Account.password_changeset(account, %{"password" => new}) do
      %{valid?: true} -> set_password(account, new, Session)
      changeset -> {:error, %{changeset | action: :update}}
    end
  end

  defp set_password(account, new, sessions) do
    hash = Password.hash(new)

    Repo.transaction(fn ->
      account |> Ecto.Changeset.change(password_hash: hash) |> Repo.update!(@unlogged)
      end_sessions(from s in sessions, where: s.account_id == ^account.id)
    end)
  end

  @doc """
  Deletes the account, given its password, and everything stored for it:
  contacts, lists, campaigns, messages, settings, opt-outs and sessions.
  Campaigns that are sending stop. Returns the ended sessions like `change_password/4`.
  """
  def delete(scope, password) do
    with {:ok, account} <- confirm(scope, password) do
      running = Repo.all(from(c in Campaign, where: c.status == "running", select: c.id), Scope.mine(scope))

      {:ok, ended} =
        Repo.transaction(fn ->
          ended = end_sessions(from s in Session, where: s.account_id == ^account.id)
          # The database takes the rest with it.
          Repo.delete!(account)
          ended
        end)

      # From here on a campaign's process finds no message left to claim; this only ends it sooner.
      Enum.each(running, &Volley.Campaigns.Runner.stop/1)
      {:ok, ended}
    end
  end

  # The password again, for what an unattended browser should not be able to do.
  defp confirm(scope, password) do
    case get(scope.account_id) do
      %Account{kind: "owner"} = account ->
        key = {:account, account.id}

        with :ok <- Limiter.take([key]) do
          if Password.valid?(password, account.password_hash) do
            Limiter.succeeded([key])
            {:ok, account}
          else
            {:error, :no_match}
          end
        end

      _ ->
        {:error, :no_password}
    end
  end

  # ---- the carrier ----

  @doc "Whether this account is the one whose messages go through the server's carrier."
  def holds_carrier?(%{account_id: id}), do: Repo.exists?(from a in Account, where: a.id == ^id and a.carrier == "server")

  @doc "The scope of the account that holds the server's carrier, and so its phone number, or nil."
  def carrier_scope, do: Account |> Repo.get_by(carrier: "server") |> Scope.for_account()

  @doc "Moves the server's carrier to this account. Whoever had it goes back to the simulator."
  def give_carrier(%Account{kind: "owner"} = account) do
    Repo.transaction(fn ->
      Repo.update_all(from(a in Account, where: a.carrier == "server"), set: [carrier: "simulator"])
      {1, _} = Repo.update_all(from(a in Account, where: a.id == ^account.id), set: [carrier: "server"])
    end)
  end

  defp now, do: DateTime.utc_now(:second)
end
