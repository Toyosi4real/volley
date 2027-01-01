defmodule Volley.TwilioTest do
  use ExUnit.Case, async: false
  alias Volley.Carrier.Twilio

  # The worked example from Twilio's own documentation on validating requests.
  @url "https://mycompany.com/myapp.php?foo=1&bar=2"
  @params %{"CallSid" => "CA1234567890ABCDE", "Caller" => "+12349013030", "Digits" => "1234", "From" => "+12349013030", "To" => "+18005551212"}
  @token "12345"

  test "the signature matches Twilio's documented example" do
    assert Twilio.signature(@url, @params, @token) == "0/KCTR6DLpKmkAf8muzZqo1nDgQ="
    assert Twilio.valid_signature?(@url, @params, @token, "0/KCTR6DLpKmkAf8muzZqo1nDgQ=")
    # The vector used by Twilio's own helper libraries.
    other = %{@params | "Caller" => "+14158675309", "From" => "+14158675309"}
    assert Twilio.signature(@url, other, @token) == "RSOYDt4T1cUTdK1PDd93/VVr8B8="
  end

  test "a changed field, URL or token fails, and so does a missing header" do
    good = Twilio.signature(@url, @params, @token)
    refute Twilio.valid_signature?(@url, Map.put(@params, "Digits", "9999"), @token, good)
    refute Twilio.valid_signature?(@url <> "&x=1", @params, @token, good)
    refute Twilio.valid_signature?(@url, @params, "other", good)
    refute Twilio.valid_signature?(@url, @params, @token, nil)
    refute Twilio.valid_signature?(@url, Map.put(@params, "Digits", %{"0" => "1234"}), @token, good)
    refute Twilio.valid_signature?(@url, @params, nil, good)
  end

  test "only final states are passed on" do
    assert Twilio.status("delivered") == {"delivered", nil}
    assert {"failed", _} = Twilio.status("undelivered")
    assert {"failed", _} = Twilio.status("failed")
    assert Twilio.status("queued") == nil
    assert Twilio.status("sent") == nil
  end

  describe "sending" do
    setup do
      before = Application.get_env(:volley, Twilio)
      on_exit(fn -> if before, do: Application.put_env(:volley, Twilio, before), else: Application.delete_env(:volley, Twilio) end)
      :ok
    end

    defp answer_with(fun, extra \\ []) do
      test = self()

      plug = fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:request, conn.request_path, Plug.Conn.get_req_header(conn, "authorization"), URI.decode_query(body)})
        fun.(conn)
      end

      Application.put_env(:volley, Twilio, [account_sid: "ACtest", auth_token: "secret", from: "+15005550006", req_options: [plug: plug]] ++ extra)
    end

    defp json(conn, status, body), do: conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(body))

    test "posts the message with basic auth and returns Twilio's id" do
      answer_with(&json(&1, 201, %{"sid" => "SM123"}), public_url: "https://sms.example.test")
      assert {:ok, "SM123"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi there", ref: 42})

      assert_receive {:request, "/2010-04-01/Accounts/ACtest/Messages.json", ["Basic " <> basic], form}
      assert Base.decode64!(basic) == "ACtest:secret"
      assert form == %{"To" => "+14155550101", "Body" => "Hi there", "From" => "+15005550006", "StatusCallback" => "https://sms.example.test/webhooks/twilio/status?ref=42"}
    end

    test "a trailing slash on the public address does not double up in the callback, and a blank one means none" do
      answer_with(&json(&1, 201, %{"sid" => "SM1"}), public_url: "https://sms.example.test/ ")
      assert {:ok, _} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 7})
      assert_receive {:request, _, _, %{"StatusCallback" => "https://sms.example.test/webhooks/twilio/status?ref=7"}}

      answer_with(&json(&1, 201, %{"sid" => "SM2"}), public_url: "")
      assert {:ok, _} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 8})
      assert_receive {:request, _, _, form}
      refute Map.has_key?(form, "StatusCallback")
    end

    test "a messaging service id is sent as such, and no callback without a public address" do
      answer_with(&json(&1, 201, %{"sid" => "SM9"}))
      Application.put_env(:volley, Twilio, Keyword.put(Application.get_env(:volley, Twilio), :from, "MGabc"))
      assert {:ok, "SM9"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
      assert_receive {:request, _, _, form}
      assert form == %{"To" => "+14155550101", "Body" => "Hi", "MessagingServiceSid" => "MGabc"}
    end

    test "a refusal is permanent and keeps Twilio's reason" do
      answer_with(&json(&1, 400, %{"code" => 21211, "message" => "The 'To' number is not a valid phone number."}))
      assert {:error, :permanent, reason} = Twilio.send_sms(%{to: "+1", body: "Hi", ref: 1})
      assert reason == "The 'To' number is not a valid phone number. (Twilio 21211)"
    end

    test "a refusal because the person unsubscribed at Twilio says so" do
      answer_with(&json(&1, 400, %{"code" => 21610, "message" => "Attempt to send to unsubscribed recipient"}))
      assert {:error, :opted_out, "Attempt to send to unsubscribed recipient (Twilio 21610)"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
    end

    test "a refused login is about the account, not the message" do
      answer_with(&json(&1, 401, %{"code" => 20003, "message" => "Authenticate"}))
      assert {:error, :account, "Authenticate (Twilio 20003)"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
      answer_with(&json(&1, 401, %{}))
      assert {:error, :account, "Twilio refused the message (401)"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
    end

    test "rate limits and server errors are worth another try" do
      answer_with(&json(&1, 429, %{"code" => 20429, "message" => "Too many requests"}))
      assert {:error, :transient, "Twilio answered 429"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
      answer_with(&json(&1, 503, %{}))
      assert {:error, :transient, "Twilio answered 503"} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
    end

    test "no answer after the message was handed over is not tried again: it may have been sent" do
      for reason <- [:timeout, :closed] do
        answer_with(&Req.Test.transport_error(&1, reason))
        assert {:error, :permanent, "Twilio did not answer, so this may or may not have been sent" <> _} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
      end
    end

    test "a connection that was never made is worth another try" do
      answer_with(&Req.Test.transport_error(&1, :econnrefused))
      assert {:error, :transient, "Could not reach Twilio" <> _} = Twilio.send_sms(%{to: "+14155550101", body: "Hi", ref: 1})
    end
  end
end
