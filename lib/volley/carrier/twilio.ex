defmodule Volley.Carrier.Twilio do
  @moduledoc """
  Sends through Twilio's Messages API. Used only when `TWILIO_ACCOUNT_SID`,
  `TWILIO_AUTH_TOKEN` and `TWILIO_FROM` are set.

  Receipts and replies come back to `/webhooks/twilio/status` and
  `/webhooks/twilio/inbound`, so `PUBLIC_URL` must be an address Twilio can
  reach. Each request is checked against Twilio's signature before it is
  believed.
  """
  @behaviour Volley.Carrier

  @impl true
  def label, do: "Twilio"

  def config, do: Application.get_env(:volley, __MODULE__, [])

  @impl true
  def send_sms(%{to: to, body: body, ref: ref}) do
    cfg = config()
    from = cfg[:from]
    sender = if String.starts_with?(from, "MG"), do: [MessagingServiceSid: from], else: [From: from]
    callback = if cfg[:public_url], do: [StatusCallback: "#{cfg[:public_url]}/webhooks/twilio/status?ref=#{ref}"], else: []

    request =
      [
        url: "#{cfg[:base_url] || "https://api.twilio.com"}/2010-04-01/Accounts/#{cfg[:account_sid]}/Messages.json",
        auth: {:basic, "#{cfg[:account_sid]}:#{cfg[:auth_token]}"},
        form: [To: to, Body: body] ++ sender ++ callback,
        retry: false,
        receive_timeout: 15_000
      ] ++ (cfg[:req_options] || [])

    case Req.post(request) do
      {:ok, %{status: status, body: %{"sid" => sid}}} when status in 200..299 -> {:ok, sid}
      {:ok, %{status: status}} when status == 429 or status >= 500 -> {:error, :transient, "Twilio answered #{status}"}
      {:ok, %{status: status, body: body}} -> {:error, :permanent, explain(status, body)}
      {:error, error} -> {:error, :transient, "Could not reach Twilio: #{Exception.message(error)}"}
    end
  end

  defp explain(_status, %{"message" => message, "code" => code}), do: "#{message} (Twilio #{code})" |> String.slice(0, 240)
  defp explain(status, _), do: "Twilio refused the message (#{status})"

  @doc """
  Twilio signs each webhook: the full URL, then every form field as name and
  value in order of name, HMAC-SHA1 with the auth token, Base64.
  """
  def signature(url, params, auth_token) do
    data = params |> Enum.sort_by(&elem(&1, 0)) |> Enum.reduce(url, fn {k, v}, acc -> acc <> k <> v end)
    :crypto.mac(:hmac, :sha, auth_token, data) |> Base.encode64()
  end

  def valid_signature?(url, params, auth_token, given) when is_binary(given) and is_binary(auth_token) do
    Plug.Crypto.secure_compare(signature(url, params, auth_token), given)
  end

  def valid_signature?(_, _, _, _), do: false

  @doc "Twilio's message states, in Volley's words."
  def status("delivered"), do: {"delivered", nil}
  def status("undelivered"), do: {"failed", "The carrier could not deliver it"}
  def status("failed"), do: {"failed", "Twilio could not send it"}
  def status(_), do: nil
end
