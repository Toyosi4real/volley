# How long to wait before calling something a failure. Generous, so a busy machine does not look like a bug.
ExUnit.start(assert_receive_timeout: 20_000, timeout: 180_000)
Ecto.Adapters.SQL.Sandbox.mode(Volley.Repo, :manual)
