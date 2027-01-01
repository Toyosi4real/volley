defmodule VolleyWeb.Router do
  use VolleyWeb, :router
  import VolleyWeb.AccountAuth

  pipeline :browser do
    plug :gate
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {VolleyWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope
  end

  pipeline :signed_in do
    plug :require_account
  end

  pipeline :signed_out do
    plug :redirect_if_signed_in
  end

  pipeline :webhook do
    plug :accepts, ["html", "xml", "json"]
  end

  scope "/", VolleyWeb do
    pipe_through [:browser, :signed_out]

    get "/sign-up", SignUpController, :new
    post "/sign-up", SignUpController, :create
    get "/sign-in", SignInController, :new
    post "/sign-in", SignInController, :create
    post "/demo", SignInController, :demo
  end

  scope "/", VolleyWeb do
    pipe_through :browser
    delete "/sign-out", SignInController, :delete
  end

  scope "/", VolleyWeb do
    pipe_through [:browser, :signed_in]

    delete "/sign-out/everywhere", SignInController, :delete_all

    live_session :app, on_mount: [{VolleyWeb.AccountAuth, :require_account}, VolleyWeb.Nav] do
      live "/", OverviewLive
      live "/campaigns", CampaignLive.Index
      live "/campaigns/new", CampaignLive.New
      live "/campaigns/:id", CampaignLive.Show
      live "/campaigns/:id/edit", CampaignLive.New
      live "/contacts", ContactLive
      live "/inbox", InboxLive
      live "/inbox/:id", InboxLive
      live "/settings", SettingsLive
      live "/account", AccountLive
    end
  end

  scope "/export", VolleyWeb do
    pipe_through [:browser, :signed_in]
    get "/contacts.csv", ExportController, :contacts
    get "/campaigns/:id", ExportController, :campaign
  end

  scope "/webhooks/twilio", VolleyWeb do
    pipe_through :webhook
    post "/status", TwilioController, :status
    post "/inbound", TwilioController, :inbound
  end

  # One password in front of everything, accounts included, asked for only when VOLLEY_USER is set.
  defp gate(conn, _opts) do
    case Application.get_env(:volley, :basic_auth) do
      nil -> conn
      creds -> Plug.BasicAuth.basic_auth(conn, creds)
    end
  end
end
