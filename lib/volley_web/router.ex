defmodule VolleyWeb.Router do
  use VolleyWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {VolleyWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :sign_in
  end

  pipeline :webhook do
    plug :accepts, ["html", "xml", "json"]
  end

  scope "/", VolleyWeb do
    pipe_through :browser

    live_session :app, on_mount: VolleyWeb.Nav do
      live "/", OverviewLive
      live "/campaigns", CampaignLive.Index
      live "/campaigns/new", CampaignLive.New
      live "/campaigns/:id", CampaignLive.Show
      live "/campaigns/:id/edit", CampaignLive.New
      live "/contacts", ContactLive
      live "/inbox", InboxLive
      live "/inbox/:id", InboxLive
      live "/settings", SettingsLive
    end
  end

  scope "/export", VolleyWeb do
    pipe_through :browser
    get "/contacts.csv", ExportController, :contacts
    get "/campaigns/:id", ExportController, :campaign
  end

  scope "/webhooks/twilio", VolleyWeb do
    pipe_through :webhook
    post "/status", TwilioController, :status
    post "/inbound", TwilioController, :inbound
  end

  # One shared sign-in, asked for only when VOLLEY_USER is set.
  defp sign_in(conn, _opts) do
    case Application.get_env(:volley, :basic_auth) do
      nil -> conn
      creds -> Plug.BasicAuth.basic_auth(conn, creds)
    end
  end
end
