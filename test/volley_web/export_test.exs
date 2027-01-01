defmodule VolleyWeb.ExportTest do
  use VolleyWeb.ConnCase, async: false
  import Volley.TestHelpers
  alias Volley.{Audience, Campaigns, Csv, Messaging, Settings}
  alias Volley.Carrier.Fake

  setup do
    Fake.setup(self())
    on_exit(&quiesce/0)
    Settings.put(scope(), "default_timezone", "Etc/UTC")
    :ok
  end

  defp rows(conn) do
    {:ok, [header | rows]} = Csv.parse(conn.resp_body)
    Enum.map(rows, &Map.new(Enum.zip(header, &1)))
  end

  test "contacts download as shown, and the file can be imported again", %{conn: conn} do
    {:ok, list} = Audience.create_list(scope(), %{name: "L"})
    {:ok, a} = Audience.create_contact(scope(), %{phone: "4155550101", first_name: "Zoë", last_name: "O\"Neil, Jr", tags: ["vip", "a b"], timezone: "America/Chicago"}, list.id)
    {:ok, b} = Audience.create_contact(scope(), %{phone: "4155550102", first_name: "=HYPERLINK(\"http://x\")"})
    Audience.opt_out(b, "manual")

    conn1 = get(conn, "/export/contacts.csv")
    assert get_resp_header(conn1, "content-disposition") == [~s(attachment; filename="contacts-#{Date.utc_today()}.csv")]
    assert [one, two] = rows(conn1)
    assert %{"First name" => "Zoë", "Last name" => "O\"Neil, Jr", "Phone" => "+14155550101", "Tags" => "vip, a b", "Status" => "Subscribed"} = one
    # A name that is a formula stays text when a spreadsheet opens it.
    assert %{"First name" => "'=HYPERLINK" <> _, "Status" => "Opted out"} = two

    assert [%{"Phone" => "+14155550102"}] = conn |> get("/export/contacts.csv?status=opted_out") |> rows()
    assert [%{"Phone" => "+14155550101"}] = conn |> get("/export/contacts.csv?list=#{list.id}&q=zo") |> rows()

    Audience.delete_contact(scope(), a.id)
    {:ok, headers, rows} = Audience.read_csv(scope(), conn1.resp_body)
    rows |> then(&Audience.plan_import(scope(), &1, Audience.guess_mapping(scope(), headers, rows))) |> then(&Audience.run_import(scope(), &1))
    assert Audience.get_contact_by_phone(scope(), "+14155550102").status == "opted_out"
    assert %{status: "subscribed", first_name: "Zoë", last_name: "O\"Neil, Jr", tags: ["vip", "a b"], timezone: "America/Chicago"} = Audience.get_contact_by_phone(scope(), "+14155550101")
  end

  test "a list longer than one page comes out whole and in order", %{conn: conn} do
    now = DateTime.utc_now(:second)
    contacts = for i <- 1..2500, do: %{account_id: scope().account_id, phone: "+1415#{5_550_000 + i}", status: "subscribed", tags: [], fields: %{}, unread: 0, inserted_at: now, updated_at: now}
    contacts |> Enum.chunk_every(500) |> Enum.each(&Volley.EveryRepo.insert_all(Volley.Contact, &1))
    assert conn |> get("/export/contacts.csv") |> rows() |> Enum.map(& &1["Phone"]) == Enum.map(contacts, & &1.phone)
  end

  test "a campaign's report has a row for everyone, with what became of their message", %{conn: conn} do
    {list, [_, out]} = list_with(2)
    Audience.opt_out(out, "manual")
    {:ok, c} = Campaigns.launch(campaign(list, %{name: "Spring sale & café!"}))
    eventually(fn -> Campaigns.get(scope(), c.id).status == "completed" end)
    {:ok, _} = Messaging.receive_inbound(scope(), "+14155550101", "Yes")

    conn1 = get(conn, "/export/campaigns/#{c.id}")
    assert [disposition] = get_resp_header(conn1, "content-disposition")
    assert disposition =~ "spring-sale-cafe-"
    assert [sent, skipped] = rows(conn1)
    assert %{"Name" => "Person1", "Status" => "Sent", "Parts" => "1", "Cost (USD)" => "0.0083", "Message" => "Hi Person1", "Variant" => ""} = sent
    assert sent["Sent (Etc/UTC)"] != "" and sent["Replied (Etc/UTC)"] != "" and sent["Delivered (Etc/UTC)"] == ""
    assert %{"Status" => "Skipped", "Reason" => "Opted out before the campaign started"} = skipped

    assert conn |> get("/export/campaigns/999999") |> redirected_to() == "/campaigns"
  end

  test "downloads ask for the password when the console does", %{conn: conn} do
    Application.put_env(:volley, :basic_auth, username: "u", password: "p")
    on_exit(fn -> Application.delete_env(:volley, :basic_auth) end)
    assert get(conn, "/export/contacts.csv").status == 401
  end
end
