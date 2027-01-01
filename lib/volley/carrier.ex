defmodule Volley.Carrier do
  @moduledoc """
  The connection to whoever actually delivers the texts.

  An adapter hands one message to its carrier and says whether it was
  accepted. Delivery receipts and replies come back later, through
  `Volley.Messaging.record_status/3` and `Volley.Messaging.receive_inbound/2`.
  """

  # `:opted_out` is a refusal because the person told the carrier itself to stop,
  # `:account` one that is about the account and not the message, such as a wrong password: every other message would get it too.
  @type outcome :: {:ok, carrier_id :: String.t()} | {:error, :transient | :permanent | :opted_out | :account, reason :: String.t()}

  @doc "`ref` is Volley's own message id, echoed back with the delivery receipt."
  @callback send_sms(%{to: String.t(), body: String.t(), ref: integer}) :: outcome
  @callback label() :: String.t()

  def impl, do: Application.get_env(:volley, :carrier, Volley.Carrier.Simulator)
  def send_sms(message), do: impl().send_sms(message)
  def label, do: impl().label()
  def simulated?, do: impl() == Volley.Carrier.Simulator
end
