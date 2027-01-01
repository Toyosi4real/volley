defmodule Volley.Accounts.Password do
  @moduledoc """
  Turning passwords into something safe to store, and checking them.

  PBKDF2-HMAC-SHA256 from Erlang's own `:crypto`, with a random salt for
  each password. A stored hash names its algorithm, rounds and salt
  (`$pbkdf2-sha256$600000$salt$hash`), so the rounds can be raised later: old
  hashes still verify, and `outdated?/1` says which to replace at the next
  sign-in.
  """

  @salt_bytes 16
  @hash_bytes 32

  # The tests lower this; a real server never should.
  def rounds, do: Application.fetch_env!(:volley, :password_rounds)

  def hash(password) when is_binary(password) do
    salt = :crypto.strong_rand_bytes(@salt_bytes)
    rounds = rounds()
    "$pbkdf2-sha256$#{rounds}$#{encode(salt)}$#{password |> derive(salt, rounds) |> encode()}"
  end

  @doc """
  Whether `password` is the one behind `stored`. Without a stored hash the
  answer is no, after the same work, so the time taken does not tell whether
  there is an account.
  """
  def valid?(password, stored) when is_binary(password) and is_binary(stored) do
    {rounds, salt, hash} = parse(stored)
    password |> derive(salt, rounds) |> Plug.Crypto.secure_compare(hash)
  end

  def valid?(password, nil) when is_binary(password) do
    derive(password, <<0::size(@salt_bytes)-unit(8)>>, rounds())
    false
  end

  @doc "Whether a hash was made with fewer rounds than are used now."
  def outdated?(stored), do: stored |> parse() |> elem(0) < rounds()

  defp parse("$pbkdf2-sha256$" <> rest) do
    [rounds, salt, hash] = String.split(rest, "$")
    {String.to_integer(rounds), decode(salt), decode(hash)}
  end

  defp derive(password, salt, rounds), do: :crypto.pbkdf2_hmac(:sha256, password, salt, rounds, @hash_bytes)
  defp encode(bytes), do: Base.encode64(bytes, padding: false)
  defp decode(text), do: Base.decode64!(text, padding: false)
end
