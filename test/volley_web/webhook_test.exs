defmodule VolleyWeb.WebhookTest do
  use VolleyWeb.ConnCase, async: false
  import Volley.TestHelpers
  alias Volley.EveryRepo, as: Repo
  alias Volley.{Audience, Campaigns, Message}
  alias Volley.Carrier.{Fake, Twilio}

  @public "https://sms.example.test"
  @token "webhook-secret"

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    {list, [contact]} = list_with(1)
    c = campaign(list)
    {:ok, c} = Campaigns.launch(c)
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    [message] = Repo.all(Message)

    # From here on the workspace is "connected to Twilio".
    Application.put_env(:volley, :carrier, Twilio)
    Application.put_env(:volley, Twilio, account_sid: "ACtest", auth_token: @token, from: "+15005550006", public_url: @public, req_options: [plug: fn conn -> Req.Test.json(conn, %{"sid" => "SMauto"}) end])

    on_exit(fn ->
      Application.put_env(:volley, :carrier, Fake)
      Application.delete_env(:volley, Twilio)
    end)

    {:ok, message: message, contact: contact, campaign: c}
  end

  defp signed(conn, path, params, token \\ @token) do
    conn
    |> put_req_header("x-twilio-signature", Twilio.signature(@public <> path, params, token))
    |> post(path, params)
  end

  test "a signed receipt marks the message delivered", %{conn: conn, message: m} do
    assert m.status == "sent"
    conn = signed(conn, "/webhooks/twilio/status?ref=#{m.id}", %{"MessageStatus" => "delivered", "MessageSid" => "SM1"})
    assert conn.status == 204
    assert %{status: "delivered", delivered_at: %DateTime{}} = Repo.get(Message, m.id)
  end

  test "a failed receipt keeps the carrier's error code", %{conn: conn, message: m} do
    signed(conn, "/webhooks/twilio/status?ref=#{m.id}", %{"MessageStatus" => "undelivered", "ErrorCode" => "30003"})
    assert %{status: "failed", error: "The carrier could not deliver it (Twilio 30003)"} = Repo.get(Message, m.id)
  end

  test "an in-between state changes nothing", %{conn: conn, message: m} do
    assert signed(conn, "/webhooks/twilio/status?ref=#{m.id}", %{"MessageStatus" => "sending"}).status == 204
    assert Repo.get(Message, m.id).status == "sent"
  end

  test "a wrong or missing signature is refused and changes nothing", %{conn: conn, message: m} do
    path = "/webhooks/twilio/status?ref=#{m.id}"
    params = %{"MessageStatus" => "delivered"}
    assert signed(conn, path, params, "not-the-token").status == 403
    assert post(conn, path, params).status == 403
    # Fields Twilio never sends, such as a nested one, are refused rather than crashing the check.
    assert conn |> put_req_header("x-twilio-signature", "anything") |> post(path, %{"MessageStatus" => %{"x" => "delivered"}}) |> Map.get(:status) == 403
    # Signed for another message, replayed against this one.
    other = Twilio.signature(@public <> "/webhooks/twilio/status?ref=999", params, @token)
    assert conn |> put_req_header("x-twilio-signature", other) |> post(path, params) |> Map.get(:status) == 403
    assert Repo.get(Message, m.id).status == "sent"
  end

  test "a public address set with a trailing slash still matches Twilio's signature", %{conn: conn, message: m} do
    Application.put_env(:volley, Twilio, Keyword.put(Application.get_env(:volley, Twilio), :public_url, @public <> "/"))
    assert signed(conn, "/webhooks/twilio/status?ref=#{m.id}", %{"MessageStatus" => "delivered"}).status == 204
    assert Repo.get(Message, m.id).status == "delivered"
  end

  test "a signed STOP reply opts the person out", %{conn: conn, contact: contact, campaign: c} do
    conn = signed(conn, "/webhooks/twilio/inbound", %{"From" => contact.phone, "To" => "+15005550006", "Body" => "STOP"})
    assert conn.status == 200
    assert conn.resp_body == "<Response></Response>"
    assert %{status: "opted_out", opt_out_source: source} = Audience.get_contact(scope(), contact.id)
    assert source == "campaign:#{c.id}"
  end

  test "an unsigned reply is refused", %{conn: conn, contact: contact} do
    assert post(conn, "/webhooks/twilio/inbound", %{"From" => contact.phone, "Body" => "STOP"}).status == 403
    assert Audience.get_contact(scope(), contact.id).status == "subscribed"
  end

  test "the addresses do not exist while Twilio is not connected", %{conn: conn, message: m} do
    Application.put_env(:volley, :carrier, Fake)
    assert signed(conn, "/webhooks/twilio/status?ref=#{m.id}", %{"MessageStatus" => "delivered"}).status == 404
    assert Repo.get(Message, m.id).status == "sent"
  end

  test "a reply Twilio delivers twice is taken in once, and START after it still counts", %{conn: conn, contact: contact} do
    say = fn body, sid -> assert signed(conn, "/webhooks/twilio/inbound", %{"From" => contact.phone, "Body" => body, "MessageSid" => sid}).status == 200 end
    say.("STOP", "SMin1")
    say.("START", "SMin2")
    # The first one again: it must not undo what they said since.
    say.("STOP", "SMin1")

    assert %{status: "subscribed", unread: 2} = Audience.get_contact(scope(), contact.id)
    assert ["STOP", "START"] = for(%{kind: "inbound", body: b} <- Volley.Messaging.thread(scope(), contact.id), do: b)
  end

  test "a picture sent with or without words says so in the conversation", %{conn: conn, contact: contact} do
    say = fn body, sid, n -> signed(conn, "/webhooks/twilio/inbound", %{"From" => contact.phone, "Body" => body, "MessageSid" => sid, "NumMedia" => n}) end
    say.("", "SMp1", "1")
    say.("Like these?", "SMp2", "2")
    say.("No picture", "SMp3", "0")
    bodies = for(%{kind: "inbound", body: b} <- Volley.Messaging.thread(scope(), contact.id), do: b)
    assert bodies == ["[1 picture or file attached, not shown here]", "Like these?\n[2 pictures or files attached, not shown here]", "No picture"]

    # The note is for people to read; the keyword is still found beside it.
    say.("STOP", "SMp4", "1")
    assert Audience.get_contact(scope(), contact.id).status == "opted_out"
  end

  test "a receipt saying the person unsubscribed at Twilio opts them out here too", %{conn: conn, message: m, contact: contact} do
    signed(conn, "/webhooks/twilio/status?ref=#{m.id}", %{"MessageStatus" => "failed", "ErrorCode" => "21610"})
    assert Repo.get(Message, m.id).status == "failed"
    assert %{status: "opted_out", opt_out_source: "carrier"} = Audience.get_contact(scope(), contact.id)
  end
end
