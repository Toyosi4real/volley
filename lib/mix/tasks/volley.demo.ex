defmodule Mix.Tasks.Volley.Demo do
  @shortdoc "Fills an empty database with sample contacts and campaigns"
  @moduledoc "Adds the sample workspace. Does nothing if there are already contacts. `VOLLEY_DEMO=1 mix phx.server` does the same on start."
  use Mix.Task

  @impl true
  def run(_) do
    Application.put_env(:volley, :background, false)
    Mix.Task.run("app.start")

    if Volley.Repo.aggregate(Volley.Contact, :count) == 0 do
      Volley.Demo.seed()
      # the live campaign is left running in the database; the server picks it up
      Mix.shell().info("Sample data added. Start the server with: mix phx.server")
    else
      Mix.shell().info("The database already has contacts; nothing was added.")
    end
  end
end
