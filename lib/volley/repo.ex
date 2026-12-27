defmodule Volley.Repo do
  use Ecto.Repo,
    otp_app: :volley,
    adapter: Ecto.Adapters.SQLite3
end
