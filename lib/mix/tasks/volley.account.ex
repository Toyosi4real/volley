defmodule Mix.Tasks.Volley.Account do
  @shortdoc "Lists accounts, resets a password, or moves the carrier connection"
  @moduledoc """
  For whoever runs the server. Works on the same database as the server, which can stay running.

      mix volley.account list
      mix volley.account password someone@example.com
      mix volley.account carrier someone@example.com

  `password` asks for a new password and signs the account out everywhere;
  a page that is open notices within a minute. The password is typed at a
  prompt, or piped in, and never given on the command line, where the shell
  would keep it in its history.

  `carrier` makes this the account whose messages go out through the carrier
  the server is connected to, and which its replies come to. One account
  holds it at a time; the rest use the simulator.
  """
  use Mix.Task
  alias Volley.Accounts
  alias Volley.Accounts.Account

  @impl true
  def run(args) do
    # The answer, and not every statement behind it.
    Logger.put_process_level(self(), :warning)
    Mix.Task.run("app.config")
    Mix.Task.run("ecto.migrate", ["--quiet"])

    # Only the database is started, so no campaign starts sending from here.
    case Ecto.Migrator.with_repo(Volley.Repo, fn _ -> command(args) end) do
      {:ok, :ok, _} -> :ok
      {:ok, {:error, why}, _} -> Mix.raise(why)
      {:error, why} -> Mix.raise("The database could not be opened: #{inspect(why)}")
    end
  end

  defp command(["list"]) do
    case Accounts.list() do
      [] -> Mix.shell().info("No accounts yet.")
      accounts -> Enum.each(accounts, &Mix.shell().info(describe(&1)))
    end

    :ok
  end

  defp command(["password", email]) do
    with {:ok, account} <- find(email),
         {:ok, password} <- ask(),
         {:ok, _} <- Accounts.reset_password(account, password) do
      Mix.shell().info("New password set for #{account.email}. Every browser that was signed in will have to sign in again.")
      :ok
    else
      {:error, %Ecto.Changeset{errors: [{_, {why, _}} | _]}} -> {:error, why}
      {:error, why} -> {:error, why}
    end
  end

  defp command(["carrier", email]) do
    with {:ok, account} <- find(email), {:ok, _} <- Accounts.give_carrier(account) do
      Mix.shell().info("#{account.email} now sends through the server's carrier. Every other account uses the simulator.")
      :ok
    end
  end

  defp command(_), do: {:error, "Use: mix volley.account list, password EMAIL, or carrier EMAIL"}

  defp find(email) do
    case Accounts.get_by_email(email) do
      %Account{} = account -> {:ok, account}
      nil -> {:error, "There is no account with the email #{email}."}
    end
  end

  defp describe(account) do
    who = %{"owner" => account.email, "demo" => "(the demo)", "unclaimed" => "(data from before accounts; the next to sign up takes it over)"}[account.kind]
    "#{account.name}  #{who}#{if account.carrier == "server", do: "  holds the carrier"}"
  end

  # Typed twice where the typing cannot be seen, and read once from a pipe.
  defp ask do
    if echo("-echo") do
      try do
        first = read("New password: ")
        again = read("\nThe same again: ")
        Mix.shell().info("")
        if first == again, do: {:ok, first}, else: {:error, "The two did not match. Nothing was changed."}
      after
        echo("echo")
      end
    else
      {:ok, read("New password: ")}
    end
  end

  defp read(prompt) do
    case IO.gets(prompt) do
      text when is_binary(text) -> String.trim_trailing(text, "\n") |> String.trim_trailing("\r")
      _ -> ""
    end
  end

  # Erlang can hide typing only in a shell of its own, so the terminal is told to. True if there is one and it did.
  defp echo(mode) do
    script = ~S{t=$(ps -o tty= -p "$1" | tr -d ' '); [ -n "$t" ] && [ -c "/dev/$t" ] && stty "$2" < "/dev/$t"}
    sh = System.find_executable("sh")
    sh != nil and match?({_, 0}, System.cmd(sh, ["-c", script, "sh", System.pid(), mode], stderr_to_stdout: true))
  end
end
