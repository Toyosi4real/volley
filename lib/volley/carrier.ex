defmodule Volley.Carrier do
  @moduledoc """
  The connection to whoever actually delivers the texts.

  An adapter hands one message to its carrier and says whether it was
  accepted. Delivery receipts and replies come back later, through
  `Volley.Messaging.record_status/3` and `Volley.Messaging.receive_inbound/4`.
  """

  # `:opted_out` is a refusal because the person told the carrier itself to stop,
  # `:account` one that is about the account and not the message, such as a wrong password: every other message would get it too.
  @type outcome :: {:ok, carrier_id :: String.t()} | {:error, :transient | :permanent | :opted_out | :account, reason :: String.t()}

  @doc "`ref` is Volley's own message id, echoed back with the delivery receipt."
  @callback send_sms(%{to: String.t(), body: String.t(), ref: integer}) :: outcome
  @callback label() :: String.t()
  @doc "Whether it reaches real phones and costs real money."
  @callback live?() :: boolean

  alias Volley.Accounts
  alias Volley.Carrier.Simulator

  @doc "What the server is connected to."
  def impl, do: Application.get_env(:volley, :carrier, Simulator)

  @doc """
  What an account sends through. A live connection is one phone number paid
  for by whoever runs the server, so it serves one account, the one that
  holds it; everyone else gets the simulator. Asked again for every message.
  """
  def for_account(owner), do: if(not impl().live?() or Accounts.holds_carrier?(owner), do: impl(), else: Simulator)

  def send_sms(owner, message), do: for_account(owner).send_sms(message)
  def label(owner), do: for_account(owner).label()
  def simulated?(owner), do: for_account(owner) == Simulator
end
