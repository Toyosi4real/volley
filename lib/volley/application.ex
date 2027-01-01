defmodule Volley.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        VolleyWeb.Telemetry,
        Volley.Repo,
        {Ecto.Migrator, repos: Application.fetch_env!(:volley, :ecto_repos), skip: Application.get_env(:volley, :skip_migrations, false)},
        {DNSCluster, query: Application.get_env(:volley, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Volley.PubSub},
        {Task.Supervisor, name: Volley.TaskSupervisor},
        Volley.Accounts.Limiter,
        {Registry, keys: :unique, name: Volley.Campaigns.Registry},
        {DynamicSupervisor, name: Volley.Campaigns.Supervisor, strategy: :one_for_one}
      ] ++ background() ++ [VolleyWeb.Endpoint]

    Supervisor.start_link(children, strategy: :one_for_one, name: Volley.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    VolleyWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # The scheduler and sample data are left out of the test environment, where tests drive them by hand.
  defp background do
    if Application.get_env(:volley, :background, true) do
      demo = if System.get_env("VOLLEY_DEMO") in ["1", "true"], do: [Volley.Demo], else: []
      demo ++ [Volley.Campaigns.Scheduler]
    else
      []
    end
  end
end
