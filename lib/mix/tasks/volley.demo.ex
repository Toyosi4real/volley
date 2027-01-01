defmodule Mix.Tasks.Volley.Demo do
  @shortdoc "Adds a demo account with sample contacts and campaigns"
  @moduledoc "Adds the demo account and its sample data, and leaves every other account alone. Does nothing if it is already there. `VOLLEY_DEMO=1 mix phx.server` does the same on start."
  use Mix.Task

  @impl true
  def run(_) do
    Application.put_env(:volley, :background, false)
    Mix.Task.run("app.start")

    case Volley.Demo.seed_if_empty() do
      # the live campaign is left running in the database; the server picks it up
      :seeded -> Mix.shell().info("Sample data added. Open it with: VOLLEY_DEMO=1 mix phx.server")
      :already -> Mix.shell().info("The demo account already has contacts; nothing was added.")
    end
  end
end
