defmodule Volley.Carrier.Fake do
  @moduledoc """
  A carrier for tests. Every message is reported to the test process, and
  the answer comes from a function the test sets, so each test decides what
  the carrier says.
  """
  @behaviour Volley.Carrier

  def label, do: "Fake"
  def live?, do: false

  def setup(test_pid, answer \\ fn _ -> {:ok, "FAKE" <> Integer.to_string(System.unique_integer([:positive]))} end) do
    :persistent_term.put(__MODULE__, {test_pid, answer})
  end

  def send_sms(message) do
    {pid, answer} = :persistent_term.get(__MODULE__)
    result = answer.(message)
    send(pid, {:sms, message, result})
    result
  end
end
