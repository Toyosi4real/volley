defmodule Volley.PasswordTest do
  use ExUnit.Case, async: true
  alias Volley.Accounts.Password

  test "a hash is salted, names its parameters, and verifies only the password it was made from" do
    hash = Password.hash("correct horse")
    assert ["", "pbkdf2-sha256", rounds, salt, key] = String.split(hash, "$")
    assert String.to_integer(rounds) == Password.rounds()
    assert byte_size(Base.decode64!(salt, padding: false)) == 16
    assert byte_size(Base.decode64!(key, padding: false)) == 32
    refute hash =~ "correct horse"
    refute hash == Password.hash("correct horse")

    assert Password.valid?("correct horse", hash)
    refute Password.valid?("correct horsf", hash)
    refute Password.valid?("", hash)
  end

  test "the key is PBKDF2-HMAC-SHA256, by a published vector" do
    # RFC 7914, section 11: P = "passwd", S = "salt", c = 1, first 32 of 64 bytes.
    key = Base.decode16!("55AC046E56E3089FEC1691C22544B605F94185216DDE0465E68B9D57C20DACBC")
    stored = "$pbkdf2-sha256$1$#{Base.encode64("salt", padding: false)}$#{Base.encode64(key, padding: false)}"
    assert Password.valid?("passwd", stored)
  end

  test "a real server uses at least 600,000 rounds, and only the tests use fewer" do
    for env <- [:dev, :prod], do: assert(Config.Reader.read!("config/config.exs", env: env)[:volley][:password_rounds] >= 600_000)
  end

  test "hashes made with fewer rounds still verify, and are marked for replacing" do
    salt = :crypto.strong_rand_bytes(16)
    old = "$pbkdf2-sha256$7$#{Base.encode64(salt, padding: false)}$#{:crypto.pbkdf2_hmac(:sha256, "correct horse", salt, 7, 32) |> Base.encode64(padding: false)}"
    assert Password.valid?("correct horse", old)
    assert Password.outdated?(old)
    refute Password.outdated?(Password.hash("correct horse"))
  end

  test "without an account the same work is done, so the time does not tell" do
    refute Password.valid?("anything at all", nil)
    hash = Password.hash("x")
    median = fn fun -> for(_ <- 1..25, do: fun |> :timer.tc() |> elem(0)) |> Enum.sort() |> Enum.at(12) end
    {known, unknown} = {median.(fn -> Password.valid?("anything at all", hash) end), median.(fn -> Password.valid?("anything at all", nil) end)}
    assert unknown > known / 3 and unknown < known * 3
  end
end
