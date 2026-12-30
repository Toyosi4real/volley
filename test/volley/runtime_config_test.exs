defmodule Volley.RuntimeConfigTest do
  # Reads config/runtime.exs as a release would, with the environment changed around it. Nothing is applied.
  use ExUnit.Case, async: false

  @names ~w(TWILIO_ACCOUNT_SID TWILIO_AUTH_TOKEN TWILIO_FROM PUBLIC_URL VOLLEY_USER VOLLEY_PASSWORD VOLLEY_DB PORT POOL_SIZE PHX_HOST DATABASE_PATH SECRET_KEY_BASE)

  setup do
    before = Map.new(@names, &{&1, System.get_env(&1)})
    on_exit(fn -> System.put_env(before) end)
    System.put_env(Map.new(@names, &{&1, nil}))
  end

  defp read(vars) do
    System.put_env(vars)
    Config.Reader.read!("config/runtime.exs", env: :prod)[:volley]
  end

  @needed %{"DATABASE_PATH" => "/tmp/x.db", "SECRET_KEY_BASE" => "s"}

  test "variables left empty count as not set" do
    config = @names |> Map.new(&{&1, " "}) |> Map.merge(@needed) |> read()
    refute config[:carrier]
    refute config[:basic_auth]
    assert config[VolleyWeb.Endpoint][:http][:port] == 4000
    assert config[VolleyWeb.Endpoint][:url][:host] == "example.com"
    assert config[Volley.Repo] == [database: "/tmp/x.db", pool_size: 5]
    assert_raise RuntimeError, ~r/SECRET_KEY_BASE is missing/, fn -> read(%{"SECRET_KEY_BASE" => ""}) end
  end

  test "half a login stops the start instead of leaving the console open" do
    assert read(Map.merge(@needed, %{"VOLLEY_USER" => "u", "VOLLEY_PASSWORD" => "p"}))[:basic_auth] == [username: "u", password: "p"]
    assert_raise RuntimeError, ~r/VOLLEY_PASSWORD is needed/, fn -> read(%{"VOLLEY_PASSWORD" => ""}) end
    assert_raise RuntimeError, ~r/VOLLEY_USER is needed/, fn -> read(%{"VOLLEY_USER" => "", "VOLLEY_PASSWORD" => "p"}) end
  end
end
