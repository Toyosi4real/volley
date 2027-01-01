import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/volley start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
# A variable that is there but empty, as `NAME=` in an env file or a compose file leaves it, counts as not set.
env = fn name ->
  case String.trim(System.get_env(name) || "") do
    "" -> nil
    value -> value
  end
end

if env.("PHX_SERVER") do
  config :volley, VolleyWeb.Endpoint, server: true
end

config :volley, VolleyWeb.Endpoint,
  http: [port: String.to_integer(env.("PORT") || "4000")]

# Twilio is used when all three are set, and the built-in simulator when none is.
twilio = Map.new(["TWILIO_ACCOUNT_SID", "TWILIO_AUTH_TOKEN", "TWILIO_FROM"], &{&1, env.(&1)})
missing = for {name, nil} <- twilio, do: name

cond do
  config_env() == :test or length(missing) == 3 ->
    :ok

  # Some of them is a mistake. The simulator would take over and report every message delivered, with nobody texted.
  missing != [] ->
    raise "#{Enum.join(missing, " and ")} must be set as well to send through Twilio. To use the simulator, unset the other TWILIO_ variables"

  true ->
    public_url = env.("PUBLIC_URL")

    if public_url && not (public_url =~ ~r{^https?://[^/\s]+}i) do
      raise "PUBLIC_URL must be a full address, such as https://sms.example.com, and is #{inspect(public_url)}"
    end

    config :volley, carrier: Volley.Carrier.Twilio

    config :volley, Volley.Carrier.Twilio,
      account_sid: twilio["TWILIO_ACCOUNT_SID"],
      auth_token: twilio["TWILIO_AUTH_TOKEN"],
      from: twilio["TWILIO_FROM"],
      public_url: public_url
end

case {env.("VOLLEY_USER"), env.("VOLLEY_PASSWORD")} do
  {nil, nil} -> :ok
  # Half a login is a mistake. Starting anyway would leave the console open to anyone.
  {nil, _} -> raise "VOLLEY_USER is needed with VOLLEY_PASSWORD"
  {_, nil} -> raise "VOLLEY_PASSWORD is needed with VOLLEY_USER"
  {user, password} -> config :volley, :basic_auth, username: user, password: password
end

# Sample data, and a button on the sign-in page that opens it.
config :volley, demo: env.("VOLLEY_DEMO") in ["1", "true"]

if path = env.("VOLLEY_DB") do
  config :volley, Volley.Repo, database: path
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :volley, VolleyWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/volley_web/router\.ex$"E,
        ~r"lib/volley_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_path =
    env.("DATABASE_PATH") ||
      raise """
      environment variable DATABASE_PATH is missing.
      For example: /etc/volley/volley.db
      """

  config :volley, Volley.Repo,
    database: database_path,
    pool_size: String.to_integer(env.("POOL_SIZE") || "5")

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    env.("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = env.("PHX_HOST") || "example.com"

  config :volley, :dns_cluster_query, env.("DNS_CLUSTER_QUERY")

  config :volley, VolleyWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :volley, VolleyWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :volley, VolleyWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
