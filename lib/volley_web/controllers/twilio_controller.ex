defmodule VolleyWeb.TwilioController do
  @moduledoc """
  Where Twilio reports delivery receipts and replies. Nobody is signed in
  here: every request must carry Twilio's signature instead.

  Whose message it is comes from what is stored, never from the request. A
  receipt belongs to the account of the message it is about. A reply came to
  the server's one number, so it belongs to the account that holds the number.
  """
  use VolleyWeb, :controller
  alias Volley.Carrier.Twilio

  plug :verify

  def status(conn, %{"ref" => ref, "MessageStatus" => status}) do
    with {id, ""} <- Integer.parse(ref), {ours, reason} <- Twilio.status(status) do
      reason = if reason && conn.body_params["ErrorCode"], do: "#{reason} (Twilio #{conn.body_params["ErrorCode"]})", else: reason
      Volley.Messaging.record_status(id, ours, reason)
      if Twilio.opted_out_code?(conn.body_params["ErrorCode"]), do: Volley.Messaging.carrier_opt_out(id)
    end

    send_resp(conn, 204, "")
  end

  def status(conn, _), do: send_resp(conn, 204, "")

  def inbound(conn, %{"From" => from, "Body" => body} = params) do
    media = case Integer.parse(params["NumMedia"] || "0") do {n, _} -> n; :error -> 0 end

    # With nobody to take it in, the error shows in Twilio's own log instead of the reply vanishing.
    if scope = Volley.Accounts.carrier_scope() do
      Volley.Messaging.receive_inbound(scope, from, body, id: params["MessageSid"], media: media)
      # An empty response: Volley sends any automatic reply itself.
      conn |> put_resp_content_type("text/xml") |> send_resp(200, "<Response></Response>")
    else
      send_resp(conn, 404, "")
    end
  end

  def inbound(conn, _), do: send_resp(conn, 400, "")

  defp verify(conn, _opts) do
    cfg = Twilio.config()

    cond do
      Volley.Carrier.impl() != Twilio or cfg[:public_url] == nil ->
        conn |> send_resp(404, "") |> halt()

      true ->
        query = if conn.query_string == "", do: "", else: "?" <> conn.query_string
        url = cfg[:public_url] <> conn.request_path <> query
        given = conn |> get_req_header("x-twilio-signature") |> List.first()

        if Twilio.valid_signature?(url, conn.body_params, cfg[:auth_token], given) do
          conn
        else
          conn |> send_resp(403, "") |> halt()
        end
    end
  end
end
