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

  # Twilio keeps its own list of people who texted STOP and refuses to text them with this code.
  @unsubscribed 21610

  # The login was refused, or the account is suspended.
  @account_codes [20003, 20005]

  @doc "Whether an error code in a receipt means the person has opted out at Twilio."
  def opted_out_code?(code), do: to_string(code) == to_string(@unsubscribed)

  @impl true
  def label, do: "Twilio"

  @impl true
  def live?, do: true

  @doc """
  The adapter's settings. `PUBLIC_URL` is read without a trailing slash, so
  `https://example.com/` gives the same webhook addresses, and the same
  signatures, as `https://example.com`. A blank one counts as not set.
  """
  def config do
    cfg = Application.get_env(:volley, __MODULE__, [])

    case cfg[:public_url] do
      url when is_binary(url) ->
        trimmed = url |> String.trim() |> String.trim_trailing("/")
        Keyword.put(cfg, :public_url, if(trimmed == "", do: nil, else: trimmed))

      _ ->
        cfg
    end
  end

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
      {:ok, %{status: status, body: %{"code" => @unsubscribed} = body}} -> {:error, :opted_out, explain(status, body)}
      {:ok, %{status: status, body: %{"code" => code} = body}} when code in @account_codes -> {:error, :account, explain(status, body)}
      {:ok, %{status: 401, body: body}} -> {:error, :account, explain(401, body)}
      {:ok, %{status: status, body: body}} -> {:error, :permanent, explain(status, body)}
      {:error, error} -> unreachable(error)
    end
  end

  # Failures to connect at all: Twilio cannot have seen the message.
  @never_connected [:econnrefused, :nxdomain, :ehostunreach, :enetunreach, :enetdown, :eaddrnotavail]

  # A connection lost or silent after the request went out is different. Twilio
  # may well have taken the message, and trying again could text someone twice.
  defp unreachable(%{reason: reason} = error) when reason in @never_connected, do: {:error, :transient, "Could not reach Twilio: #{Exception.message(error)}"}
  defp unreachable(error), do: {:error, :permanent, "Twilio did not answer, so this may or may not have been sent: #{Exception.message(error)}"}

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
    # Twilio sends flat text fields only; anything else cannot be one of its requests.
    Enum.all?(params, fn {k, v} -> is_binary(k) and is_binary(v) end) and Plug.Crypto.secure_compare(signature(url, params, auth_token), given)
  end

  def valid_signature?(_, _, _, _), do: false

  @doc "Twilio's message states, in Volley's words."
  def status("delivered"), do: {"delivered", nil}
  def status("undelivered"), do: {"failed", "The carrier could not deliver it"}
  def status("failed"), do: {"failed", "Twilio could not send it"}
  def status(_), do: nil
end
