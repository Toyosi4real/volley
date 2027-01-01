defmodule Volley.AudienceTest do
  use Volley.DataCase, async: false
  import Volley.TestHelpers
  alias Volley.Audience

  @csv """
  First Name,Last Name,Mobile,Company,Timezone,Tags
  Amara,Okafor,(415) 555-0101,Harbor Coffee,America/Los_Angeles,"vip, in-store"
  Liam,Nguyen,415-555-0102,,Mars/Olympus,
  Dup,Licate,+1 415 555 0101,,,
  Bad,Number,555-0103,,,
  ,,not a phone,,,
  Sofia,Martinez,2125550104,,,
  """

  test "a CSV is read, mapped and sorted into new, duplicate and invalid before anything is written" do
    {:ok, headers, rows} = Audience.read_csv(scope(), @csv)
    mapping = Volley.Csv.guess_mapping(headers)
    plan = Audience.plan_import(scope(), rows, mapping)

    assert %{new: 3, existing: 0, duplicate: 1, invalid: 2, lost_zones: ["Mars/Olympus"]} = plan
    assert Audience.count_contacts(scope()) == 0
    assert [%{line: 5, why: "too short"}, %{line: 6, why: "contains letters or symbols"}] = Enum.filter(plan.entries, &(&1.kind == :invalid))
    assert [%{line: 4, phone: "+14155550101"}] = Enum.filter(plan.entries, &(&1.kind == :duplicate))
  end

  test "importing adds contacts to the list, keeps tags and valid time zones, and drops a bad zone" do
    {:ok, list} = Audience.create_list(scope(), %{name: "Imported"})
    {:ok, headers, rows} = Audience.read_csv(scope(), @csv)
    result = rows |> then(&Audience.plan_import(scope(), &1, Volley.Csv.guess_mapping(headers))) |> then(&Audience.run_import(scope(), &1, list.id))

    assert result == %{added: 3, updated: 0, skipped: 3}
    assert Audience.list_counts(scope(), list.id) == %{total: 3, subscribed: 3, opted_out: 0}
    amara = Audience.get_contact_by_phone(scope(), "+14155550101")
    assert %{first_name: "Amara", company: "Harbor Coffee", timezone: "America/Los_Angeles", tags: ["vip", "in-store"]} = amara
    assert Audience.get_contact_by_phone(scope(), "+14155550102").timezone == nil
  end

  test "importing again fills blanks, never overwrites, and never resubscribes someone who opted out" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "415 555 0101", first_name: "Amy"})
    Audience.opt_out(c, "manual")
    {:ok, list} = Audience.create_list(scope(), %{name: "Second"})
    {:ok, headers, rows} = Audience.read_csv(scope(), @csv)
    plan = Audience.plan_import(scope(), rows, Volley.Csv.guess_mapping(headers))
    assert %{new: 2, existing: 1, opted_out: 1} = plan
    Audience.run_import(scope(), plan, list.id)

    c = Audience.get_contact(scope(), c.id)
    assert %{first_name: "Amy", last_name: "Okafor", company: "Harbor Coffee", status: "opted_out"} = c
    assert Audience.list_counts(scope(), list.id) == %{total: 3, subscribed: 2, opted_out: 1}
    assert Audience.count_contacts(scope()) == 3
  end

  test "an opt-out outlives the contact: deleted, then added or imported again, they are still opted out" do
    {:ok, a} = Audience.create_contact(scope(), %{phone: "4155550101", first_name: "Amara"})
    {:ok, b} = Audience.create_contact(scope(), %{phone: "4155550150"})
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550151"})
    Audience.opt_out(a, "campaign:7")
    Audience.opt_out(b, "manual")
    for x <- [a, b, c], do: Audience.delete_contact(scope(), x.id)
    assert Audience.status_counts(scope()).all == 0
    assert Audience.suppressed_count(scope()) == 2

    # Added by hand: opted out again, with where the opt-out came from.
    assert {:ok, %{status: "opted_out", opt_out_source: "manual", opted_out_at: %DateTime{}}} = Audience.create_contact(scope(), %{phone: "(415) 555-0150"})

    # Imported: the plan says so before anything is written, and nobody who never opted out is touched.
    {:ok, headers, rows} = Audience.read_csv(scope(), @csv)
    plan = Audience.plan_import(scope(), rows, Volley.Csv.guess_mapping(headers), country: "US")
    assert %{new: 3, suppressed: 1} = plan
    Audience.run_import(scope(), plan)
    assert %{status: "opted_out", opt_out_source: "campaign:7", first_name: "Amara"} = Audience.get_contact_by_phone(scope(), "+14155550101")
    assert %{subscribed: 2, opted_out: 2} = Audience.status_counts(scope())
    assert Audience.suppressed_count(scope()) == 0

    # Deleting someone who never opted out leaves nothing behind.
    assert Audience.get_contact_by_phone(scope(), "+14155550151") == nil
  end

  test "files with nothing to import are refused with a reason" do
    assert {:error, "the file is empty"} = Audience.read_csv(scope(), "")
    assert {:error, "the file has a header row but no contacts under it"} = Audience.read_csv(scope(), "name,phone\n")
  end

  test "contacts: numbers are normalised, duplicates and junk refused" do
    assert {:ok, %{phone: "+14155550123"}} = Audience.create_contact(scope(), %{phone: "(415) 555-0123"})
    assert {:error, cs} = Audience.create_contact(scope(), %{phone: "415.555.0123"})
    assert %{phone: ["is already one of your contacts"]} = errors_on(cs)
    assert {:error, cs} = Audience.create_contact(scope(), %{phone: "12"})
    assert %{phone: ["is not a phone number we can text (too short)"]} = errors_on(cs)
    assert {:error, cs} = Audience.create_contact(scope(), %{phone: "4155550124", timezone: "Nowhere"})
    assert %{timezone: ["is not a known time zone"]} = errors_on(cs)
  end

  test "search by name, company and digits; filter by status and list" do
    {:ok, list} = Audience.create_list(scope(), %{name: "L"})
    {:ok, a} = Audience.create_contact(scope(), %{phone: "4155550101", first_name: "Amara", last_name: "Okafor", company: "Harbor"}, list.id)
    {:ok, b} = Audience.create_contact(scope(), %{phone: "2125550144", first_name: "Liam"})
    Audience.opt_out(b, "manual")

    ids = fn opts -> opts |> then(&Audience.contacts(scope(), &1)) |> Enum.map(& &1.id) end
    assert ids.(%{q: "amara ok"}) == [a.id]
    assert ids.(%{q: "harb"}) == [a.id]
    assert ids.(%{q: "(212) 555"}) == [b.id]
    assert ids.(%{q: "+1 415-555"}) == [a.id]
    # digits inside a name search are not looked for in phone numbers
    assert ids.(%{q: "harbor 44"}) == []
    assert ids.(%{q: "liam 2"}) == []
    assert ids.(%{q: "100%"}) == []
    assert ids.(%{status: "opted_out"}) == [b.id]
    assert ids.(%{list_id: list.id}) == [a.id]
    assert Audience.status_counts(scope()) == %{all: 2, subscribed: 1, opted_out: 1}
    assert Audience.count_contacts(scope(), %{status: "subscribed"}) == 1
  end

  test "lists report how many members can be texted; names are unique" do
    {list, [c | _]} = Volley.TestHelpers.list_with(3)
    Audience.opt_out(c, "manual")
    assert [%{name: "Test list", total: 3, subscribed: 2}] = Audience.lists(scope())
    assert {:error, cs} = Audience.create_list(scope(), %{name: " Test list "})
    assert %{name: ["is already used by another list"]} = errors_on(cs)
    Audience.delete_list(scope(), list.id)
    assert Audience.lists(scope()) == []
    assert Audience.count_contacts(scope()) == 3
  end

  test "a problem row is pointed out by the number the spreadsheet shows, blank rows and all" do
    {:ok, headers, rows} = Audience.read_csv(scope(), "name,phone\n\n\"Two\nlines\",4155550101\n,,\nBad,555\n")
    plan = Audience.plan_import(scope(), rows, Volley.Csv.guess_mapping(headers))
    assert [%{line: 5, raw: "555"}] = Enum.filter(plan.entries, &(&1.kind == :invalid))
  end

  test "a file without a header row loses nobody, and its phone column is found by what is in it" do
    {:ok, headers, rows} = Audience.read_csv(scope(), "Amara,Okafor,(415) 555-0101\nLiam,Nguyen,415-555-0102\n")
    assert headers == ["", "", ""]
    mapping = Audience.guess_mapping(scope(), headers, rows)
    assert mapping == %{phone: 2}
    assert %{new: 2, invalid: 0} = Audience.plan_import(scope(), rows, mapping)
    assert {:ok, [""], [{1, ["4155550101"]}]} = Audience.read_csv(scope(), "4155550101")

    # The same goes for a header that does not say what its column is.
    {:ok, headers, rows} = Audience.read_csv(scope(), "Name,WhatsApp\nAmara,4155550101\nLiam,none")
    assert Audience.guess_mapping(scope(), headers, rows) == %{full_name: 0}
    {:ok, headers, rows} = Audience.read_csv(scope(), "Name,WhatsApp\nAmara,4155550101\nLiam,4155550102")
    assert Audience.guess_mapping(scope(), headers, rows) == %{full_name: 0, phone: 1}
  end

  test "importing someone again adds the file's tags to the ones they have" do
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550101", tags: ["vip", "2025"]})
    {:ok, other} = Audience.create_contact(scope(), %{phone: "4155550102", tags: ["kept"]})
    {:ok, headers, rows} = Audience.read_csv(scope(), "phone,tags\n4155550101,\"spring, vip\"\n4155550102,\n")
    rows |> then(&Audience.plan_import(scope(), &1, Audience.guess_mapping(scope(), headers, rows))) |> then(&Audience.run_import(scope(), &1))
    assert Audience.get_contact(scope(), c.id).tags == ["vip", "2025", "spring"]
    assert Audience.get_contact(scope(), other.id).tags == ["kept"]
  end

  test "search finds a tag, and a number written the way it is dialled at home" do
    {:ok, a} = Audience.create_contact(scope(), %{phone: "+447911123456", tags: ["VIP", "in-store"]})
    {:ok, b} = Audience.create_contact(scope(), %{phone: "+442079460958", first_name: "Vi"})
    ids = fn q -> %{q: q} |> then(&Audience.contacts(scope(), &1)) |> Enum.map(& &1.id) end
    assert ids.("vip") == [a.id]
    assert ids.("store") == [a.id]
    assert ids.("[") == []
    assert ids.("07911 123456") == [a.id]
    assert ids.("+44 (0)20 7946") == [b.id]
    assert ids.("0") == []
  end

  test "a contact can be corrected: details, lists, and the number unless they opted out with it" do
    {:ok, old} = Audience.create_list(scope(), %{name: "Old"})
    {:ok, new} = Audience.create_list(scope(), %{name: "New"})
    {:ok, c} = Audience.create_contact(scope(), %{phone: "4155550101", first_name: "Amra", tags: ["vip"]}, old.id)

    assert {:ok, c} = Audience.update_contact(c, %{"first_name" => "Amara", "timezone" => "Pacific", "company" => "", "phone" => "(415) 555-0109"}, [new.id])
    assert %{first_name: "Amara", timezone: "America/Los_Angeles", phone: "+14155550109", tags: ["vip"]} = c
    assert [%{name: "New"}] = Audience.contact_lists(scope(), c.id)
    assert {:error, %{errors: [timezone: _]}} = Audience.update_contact(c, %{"timezone" => "Mars"})
    {:ok, c} = Audience.update_contact(c, %{"timezone" => ""})
    assert c.timezone == nil
    assert [%{name: "New"}] = Audience.contact_lists(scope(), c.id)

    {:ok, other} = Audience.create_contact(scope(), %{phone: "4155550102"})
    assert {:error, %{errors: [phone: {"is already one of your contacts", _}]}} = Audience.update_contact(other, %{"phone" => "4155550109"})

    # An opt-out belongs to the number: it cannot be edited away, nor dodged by taking the number over.
    Audience.opt_out(other, "manual")
    assert {:error, %{errors: [phone: {"cannot be changed" <> _, _}]}} = Audience.update_contact(other, %{"phone" => "4155550103"})
    assert {:ok, %{last_name: "Ng", status: "opted_out"}} = Audience.update_contact(other, %{"last_name" => "Ng", "phone" => "+1 415 555 0102"})
    Audience.delete_contact(scope(), other.id)
    assert {:ok, %{status: "opted_out"}} = Audience.update_contact(c, %{"phone" => "4155550102"})
  end

  test "opt-outs in a file are kept: from a column in any of the usual forms, or for the whole file" do
    {:ok, known} = Audience.create_contact(scope(), %{phone: "4155550102"})

    csv = """
    phone,Status
    4155550101,Subscribed
    4155550102,Unsubscribed
    4155550103,opted-out
    4155550104,
    4155550104,Opted out
    4155550105,Not opted out
    """

    {:ok, headers, rows} = Audience.read_csv(scope(), csv)
    mapping = Audience.guess_mapping(scope(), headers, rows)
    assert mapping == %{phone: 0, opt_out: 1}
    plan = Audience.plan_import(scope(), rows, mapping)
    assert %{new: 4, existing: 1, duplicate: 1, marked_out: 3} = plan
    Audience.run_import(scope(), plan)
    status = fn n -> Audience.get_contact_by_phone(scope(), "+1415555010#{n}").status end
    assert Enum.map(1..5, status) == ~w(subscribed opted_out opted_out opted_out subscribed)
    assert %{opt_out_source: "import", opted_out_at: %DateTime{}} = Audience.get_contact(scope(), known.id)

    # A column about opting out is answered with yes, or with when.
    {:ok, headers, rows} = Audience.read_csv(scope(), "phone,Opted out\n4155550111,no\n4155550112,Yes\n4155550113,2026-03-01 10:00\n4155550114,0\n")
    assert %{marked_out: 2} = Audience.plan_import(scope(), rows, Audience.guess_mapping(scope(), headers, rows))

    {:ok, headers, rows} = Audience.read_csv(scope(), "4155550121\n4155550101\n")
    rows |> then(&Audience.plan_import(scope(), &1, Audience.guess_mapping(scope(), headers, rows), all_opted_out: true)) |> then(&Audience.run_import(scope(), &1))
    assert status.(1) == "opted_out"
    assert Audience.get_contact_by_phone(scope(), "+14155550121").status == "opted_out"
  end

  test "a header that says phone over something else gives way to the column with the numbers" do
    # as Google Contacts exports them
    {:ok, headers, rows} = Audience.read_csv(scope(), "First Name,Phone 1 - Label,Phone 1 - Value,Fax\nAmara,Mobile,+1 415-555-0101,2125550199\nLiam,* Work,+1 415-555-0102,2125550198\n")
    assert %{first_name: 0, phone: 2} = Audience.guess_mapping(scope(), headers, rows)
    # With no better column the header is believed.
    {:ok, headers, rows} = Audience.read_csv(scope(), "name,phone\nAmara,555-0101\n")
    assert Audience.guess_mapping(scope(), headers, rows) == %{full_name: 0, phone: 1}
  end

  test "an opt-out column with short dates, or that says someone is not subscribed, is understood" do
    marked = fn cell -> Audience.plan_import(scope(), [{2, ["4155550101", cell]}], %{phone: 0, opt_out: 1}).marked_out end
    for cell <- ["5/12/24", "12-May-24", "05.12.24 10:31", "Not subscribed", "No longer subscribed", "Revoked", "2024-05-12"], do: assert({cell, marked.(cell)} == {cell, 1})
    for cell <- ["", "no", "0", "Subscribed", "Not opted out", "n/a", "never", "Active"], do: assert({cell, marked.(cell)} == {cell, 0})
  end

  test "one column with the whole name becomes a first name to greet and a last name" do
    names = ["Amara Okafor", "Okafor, Amara", "Dr. Ana de la Cruz", "Cher", "", "Drew Mist"]
    rows = for {n, i} <- Enum.with_index(names, 1), do: {i + 1, [n, "415555010#{i}"]}
    mapping = Audience.guess_mapping(scope(), ["Name", "Phone"], rows)
    got = for e <- Audience.plan_import(scope(), rows, mapping).entries, do: {e.attrs.first_name, e.attrs.last_name}
    assert got == [{"Amara", "Okafor"}, {"Amara", "Okafor"}, {"Ana", "de la Cruz"}, {"Cher", nil}, {nil, nil}, {"Drew", "Mist"}]

    # Columns of their own are surer.
    {:ok, headers, rows} = Audience.read_csv(scope(), "Name,Given Name,Family Name,Phone\nA. Okafor,Amara,Okafor,4155550101\n")
    plan = Audience.plan_import(scope(), rows, Audience.guess_mapping(scope(), headers, rows))
    assert [%{attrs: %{first_name: "Amara", last_name: "Okafor"}}] = plan.entries
  end

  test "importing people who are already contacts writes only to those with something to fill in" do
    rows = for i <- 1..30, do: {i + 1, ["41555503#{String.pad_leading(to_string(i), 2, "0")}", "Person#{i}", "Acme"]}
    mapping = %{phone: 0, first_name: 1, company: 2}
    rows |> then(&Audience.plan_import(scope(), &1, mapping)) |> then(&Audience.run_import(scope(), &1))
    {:ok, _} = Audience.update_contact(Audience.get_contact_by_phone(scope(), "+14155550307"), %{"company" => "", "first_name" => "Renamed"})

    test = self()
    :telemetry.attach("writes", [:volley, :repo, :query], fn _, _, meta, _ -> if self() == test and meta.query =~ ~r/^UPDATE "contacts"/, do: send(test, :write) end, nil)
    on_exit(fn -> :telemetry.detach("writes") end)
    rows |> then(&Audience.plan_import(scope(), &1, mapping)) |> then(&Audience.run_import(scope(), &1))

    assert_received :write
    refute_received :write
    assert %{company: "Acme", first_name: "Renamed"} = Audience.get_contact_by_phone(scope(), "+14155550307")
  end
end
