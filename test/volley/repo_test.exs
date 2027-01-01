defmodule Volley.RepoTest do
  # The other tests share one connection. This one opens a pool on a file of its own, as a real server has.
  use ExUnit.Case, async: false
  alias Volley.Repo

  setup do
    file = Path.join(System.tmp_dir!(), "volley-pool-#{System.unique_integer([:positive])}.db")
    options = :volley |> Application.fetch_env!(Repo) |> Keyword.merge(name: nil, database: file, pool: DBConnection.ConnectionPool, pool_size: 5)
    {:ok, pid} = Repo.start_link(options)
    before = Repo.put_dynamic_repo(pid)
    Repo.query!("CREATE TABLE things (id INTEGER PRIMARY KEY, n INTEGER)")
    Repo.query!("INSERT INTO things (n) VALUES (0)")

    on_exit(fn ->
      Repo.put_dynamic_repo(before)
      for f <- [file, file <> "-wal", file <> "-shm"], do: File.rm(f)
    end)

    {:ok, pool: pid}
  end

  test "writers wait for a long transaction, such as the launch of a long list, instead of failing", %{pool: pool} do
    test = self()

    long =
      Task.async(fn ->
        Repo.put_dynamic_repo(pool)

        Repo.transaction(fn ->
          Repo.query!("UPDATE things SET n = n + 1")
          send(test, :locked)
          Process.sleep(2500)
        end)
      end)

    assert_receive :locked, 1000

    others =
      for _ <- 1..20 do
        Task.async(fn ->
          Repo.put_dynamic_repo(pool)
          # Reads first and writes after, as deleting a contact does.
          Repo.transaction(fn ->
            %{rows: [[n]]} = Repo.query!("SELECT n FROM things")
            Repo.query!("UPDATE things SET n = ?", [n + 1])
          end)
        end)
      end

    assert Enum.all?(Task.await_many([long | others], 20_000), &match?({:ok, _}, &1))
    assert %{rows: [[21]]} = Repo.query!("SELECT n FROM things")
  end
end
