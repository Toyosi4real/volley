defmodule Volley.PureTest do
  use ExUnit.Case, async: true
  alias Volley.{Segments, Phone, Template, Csv, QuietHours, TokenBucket, Keywords}

  describe "segments" do
    test "plain text is GSM-7: one part up to 160, then 153 a part" do
      assert %{encoding: :gsm7, segments: 0} = Segments.count("")
      assert %{encoding: :gsm7, segments: 1, remaining: 0} = Segments.count(String.duplicate("a", 160))
      assert %{segments: 2, per_segment: 153} = Segments.count(String.duplicate("a", 161))
      assert %{segments: 2, remaining: 0} = Segments.count(String.duplicate("a", 306))
      assert %{segments: 3} = Segments.count(String.duplicate("a", 307))
    end

    test "GSM extension characters take two slots" do
      assert %{encoding: :gsm7, units: 2} = Segments.count("€")
      assert %{encoding: :gsm7, units: 6} = Segments.count("[ok]")
      assert %{segments: 2} = Segments.count(String.duplicate("a", 159) <> "{")
    end

    test "accented letters in the GSM alphabet stay GSM" do
      assert %{encoding: :gsm7, offenders: []} = Segments.count("Ça va? Größe: señor, è é ù ì ò Ø £ ¥")
    end

    test "one character outside the alphabet switches everything to UCS-2: 70, then 67" do
      assert %{encoding: :ucs2, segments: 1, offenders: ["’"]} = Segments.count("Don’t miss it")
      assert %{encoding: :ucs2, segments: 1} = Segments.count(String.duplicate("я", 70))
      assert %{segments: 2, per_segment: 67} = Segments.count(String.duplicate("я", 71))
      assert %{encoding: :ucs2, offenders: ["ç"]} = Segments.count("ç")
    end

    test "an emoji outside the basic plane counts as two units" do
      assert %{encoding: :ucs2, units: 2} = Segments.count("👍")
      assert %{segments: 2} = Segments.count(String.duplicate("👍", 36))
      assert %{segments: 1} = Segments.count(String.duplicate("👍", 35))
    end

    test "a two-slot character is never split between two parts" do
      # 152 slots, then a brace that needs two: it moves to the second part,
      # which leaves the 153 that follow one slot short of fitting in two parts.
      text = String.duplicate("a", 152) <> "{" <> String.duplicate("a", 152)
      assert %{encoding: :gsm7, units: 306, segments: 3, remaining: 152} = Segments.count(text)
      assert %{segments: 2, remaining: 0} = Segments.count(String.duplicate("a", 151) <> "{" <> String.duplicate("a", 153))

      # The same for an emoji across the 67-unit boundary of a Unicode message.
      text = String.duplicate("я", 66) <> "👍" <> String.duplicate("я", 66)
      assert %{encoding: :ucs2, units: 134, segments: 3, remaining: 66} = Segments.count(text)
      assert %{segments: 2, remaining: 0} = Segments.count(String.duplicate("я", 65) <> "👍" <> String.duplicate("я", 67))
    end

    test "simplify turns typographic characters into GSM ones" do
      text = Segments.simplify("“Don’t” wait — 50% off…")
      assert text == "\"Don't\" wait - 50% off..."
      assert %{encoding: :gsm7} = Segments.count(text)
    end
  end

  describe "phone" do
    test "accepts the ways people write US numbers" do
      for raw <- ["4155550123", "(415) 555-0123", "415.555.0123", "1 415 555 0123", "+1 415-555-0123", "0014155550123", " +14155550123 "] do
        assert Phone.normalize(raw) == {:ok, "+14155550123"}, raw
      end
    end

    test "sees through what copying and spreadsheets do to a number" do
      for raw <- ["\u202A+1 415-555-0123\u202C", "415\u2011555\u20110123", "(415)\u202F555\u20130123", "tel:+14155550123", "14155550123.0", "4155550123.00", "415/555/0123"],
          do: assert({raw, Phone.normalize(raw)} == {raw, {:ok, "+14155550123"}})

      # The added zero would otherwise pass as an eleventh digit, and reach a stranger.
      assert Phone.normalize("1511234567.0", "DE") == {:ok, "+491511234567"}
      # A dot that is punctuation is still only that.
      assert Phone.normalize("415.555.0100") == {:ok, "+14155550100"}

      for raw <- ["4.15556E+09", "1,41556e+10"], do: assert({:error, "a spreadsheet shortened it" <> _} = Phone.normalize(raw))
    end

    test "the default country's own code is understood without its plus" do
      assert Phone.normalize("447911123456", "GB") == {:ok, "+447911123456"}
      assert Phone.normalize("44 (0)7911 123456", "GB") == {:ok, "+447911123456"}
      assert Phone.normalize("2348031234567", "NG") == {:ok, "+2348031234567"}
      assert Phone.normalize("49 151 12345678", "DE") == {:ok, "+4915112345678"}
      # A national number that happens to begin with the same digits stays one.
      assert Phone.normalize("4912345678", "DE") == {:ok, "+494912345678"}
      # Another country's code still needs the plus: nothing says it is one.
      assert Phone.normalize("447911123456", "FR") == {:error, "too long"}
    end

    test "says why a number is refused" do
      assert {:error, "empty"} = Phone.normalize("")
      assert {:error, "empty"} = Phone.normalize(nil)
      assert {:error, "too short"} = Phone.normalize("555-0123")
      assert {:error, "too long"} = Phone.normalize("415555012345")
      assert {:error, "contains letters or symbols"} = Phone.normalize("call me")
      assert {:error, "contains letters or symbols"} = Phone.normalize("415555O123")
      assert {:error, "not a valid North American number"} = Phone.normalize("0155550123")
      assert {:error, "not a valid North American number"} = Phone.normalize("4151550123")
      assert {:error, "contains letters or symbols"} = Phone.normalize("+1415+5550123")
      for raw <- ["(415) 555-0123 x12", "415-555-0123 ext. 5", "+44 20 7946 0958, extension 301"], do: assert({:error, "has an extension" <> _} = Phone.normalize(raw))
      for raw <- ["415-555-0123 / 415-555-0199", "+1 415 555 0123 ::: +1 415 555 0199", "4155550123; 4155550199", "4155550123 or 4155550199", "4155550123\n4155550199"], do: assert({raw, {:error, "holds more than one number; keep the one to text"}} == {raw, Phone.normalize(raw)})
      # one number, however it is punctuated
      assert {:ok, "+14155550123"} = Phone.normalize("415/555-0123")
      assert {:ok, "+4930123456789"} = Phone.normalize("030/123456789", "DE")
    end

    test "other countries: trunk zero dropped, international kept" do
      assert Phone.normalize("07911 123456", "GB") == {:ok, "+447911123456"}
      assert Phone.normalize("0803 123 4567", "NG") == {:ok, "+2348031234567"}
      assert Phone.normalize("+44 7911 123456", "US") == {:ok, "+447911123456"}
      assert {:error, _} = Phone.normalize("07911", "GB")

      # a trunk zero written after the country code is not part of the number
      for raw <- ["+44 (0)20 7946 0958", "+44 (0) 20 7946 0958", "0044 (0)20 7946 0958", "+44 020 7946 0958"] do
        assert Phone.normalize(raw, "US") == {:ok, "+442079460958"}, raw
      end

      # but brackets around an area code that happens to be (0…) are left alone at home
      assert Phone.normalize("(020) 7946 0958", "GB") == {:ok, "+442079460958"}
      assert {:error, "unknown default country ZZ"} = Phone.normalize("12345678", "ZZ")
    end

    test "pretty" do
      assert Phone.pretty("+14155550123") == "+1 (415) 555-0123"
      assert Phone.pretty("+447911123456") == "+44 7911 123456"
      assert Phone.pretty("+33612345678") == "+33 612 345 678"
      assert Phone.pretty("+2348031234567") == "+234 803 123 4567"
      assert Phone.pretty("+4915112345678") == "+49 151 1234 5678"
      assert Phone.pretty("+6581234567") == "+65 8123 4567"
      # a country Volley has no rules for is left as it is
      assert Phone.pretty("+380501234567") == "+380501234567"
    end

    test "countries whose numbers have no trunk prefix, and ones with several lengths" do
      assert Phone.normalize("612 34 56 78", "ES") == {:ok, "+34612345678"}
      assert Phone.normalize("8123 4567", "SG") == {:ok, "+6581234567"}
      assert Phone.normalize("(11) 98765-4321", "BR") == {:ok, "+5511987654321"}
      assert Phone.normalize("021 123 456", "NZ") == {:ok, "+6421123456"}
      assert Phone.normalize("0211234567", "NZ") == {:ok, "+64211234567"}
      assert Phone.normalize("087 123 4567", "IE") == {:ok, "+353871234567"}
      assert Phone.normalize("0612345678", "ES") == {:error, "too long"}
      assert {"IE", "Ireland (+353)"} in Phone.country_options()
      assert length(Phone.country_options()) == length(Phone.countries())
    end
  end

  describe "template" do
    test "fills fields, uses fallbacks, and closes the gaps blanks leave" do
      assert Template.render("Hi {{first_name}}, welcome", %{"first_name" => "Ada"}) == "Hi Ada, welcome"
      assert Template.render("Hi {{ first_name | there }}!", %{"first_name" => nil}) == "Hi there!"
      assert Template.render("Hi {{first_name}}, welcome", %{}) == "Hi, welcome"
      assert Template.render("{{first_name}} {{last_name}} from {{company|your team}}", %{"first_name" => "Ada", "last_name" => "", "company" => " "}) == "Ada from your team"
    end

    test "lists fields and spots ones with no fallback or written wrongly" do
      body = "Hi {{first_name|there}}, {{company}} {{company}}"
      assert Template.fields(body) == ["first_name", "company"]
      assert Template.fields_without_fallback(body) == ["company"]
      assert Template.malformed(body) == []
      assert Template.malformed("Hi {first_name}") == ["{first_name}"]
      assert Template.malformed("Hi {{first name}}") == ["{{first name}}"]
      assert Template.malformed("Hi {{first_name") == ["{{first_name"]
    end
  end

  describe "csv" do
    test "quoted fields, doubled quotes, line breaks in quotes, CRLF and a BOM" do
      data = "\uFEFFname,phone,note\r\n\"Okafor, Amara\",4155550123,\"said \"\"hi\"\"\"\r\n\"Two\nlines\",2125550144,\r\n\r\n"
      assert {:ok, [["name", "phone", "note"], ["Okafor, Amara", "4155550123", "said \"hi\""], ["Two\nlines", "2125550144", ""]]} = Csv.parse(data)
    end

    test "old Mac line endings: a carriage return on its own ends a row" do
      assert {:ok, [["name", "phone"], ["Amara", "4155550123"], ["Two\rlines", "2125550144"]]} = Csv.parse("name,phone\rAmara,4155550123\r\"Two\rlines\",2125550144\r")
      assert {:ok, [["a", "b"], ["1", "2"]]} = Csv.parse("a;b\r1;2")
      assert {:error, "a quoted value opened on line 3 is never closed"} = Csv.parse("a,b\r1,2\r\"oops,2\r")
    end

    test "semicolons and tabs are recognised from the header" do
      assert {:ok, [["a", "b"], ["1", "2"]]} = Csv.parse("a;b\n1;2\n")
      assert {:ok, [["a", "b"], ["1,5", "2"]]} = Csv.parse("a\tb\n1,5\t2")
      # a blank line on top says nothing either
      assert {:ok, [["a", "b"], ["1", "2"]]} = Csv.parse("\r\n \na;b\n1;2\n")
      # one inside a quoted header says nothing about the file
      assert {:ok, [["Name, first, last", "phone"], ["Amara", "415"]]} = Csv.parse("\"Name, first, last\";phone\nAmara;415")
    end

    test "Excel's own separator line is obeyed, not imported" do
      assert {:ok, [["name", "phone"], ["Okafor; Amara", "415"]]} = Csv.parse("sep=;\r\nname;phone\r\n\"Okafor; Amara\";415\r\n")
      assert {:ok, [["name", "note"], ["Amara", "a;b;c"]]} = Csv.parse("SEP=,\nname,note\nAmara,a;b;c")
      assert {:error, "a quoted value opened on line 3 is never closed"} = Csv.parse("sep=,\na,b\n\"oops,2")
    end

    test "an unclosed quote and non-text files are refused with a reason" do
      assert {:error, "a quoted value opened on line 2 is never closed"} = Csv.parse("a,b\n\"oops,2\n")
      assert {:error, "the file is not text" <> _} = Csv.parse(<<0x89, "PNG\r\n", 0x1A, "\n", 0, 0>>)
      assert {:error, "it is an Excel workbook" <> _} = Csv.parse("PK\x03\x04" <> <<0x14, 0, 6, 0>>)
    end

    test "files from Excel on Windows keep their accents: Windows-1252 and UTF-16" do
      expected = {:ok, [["name", "phone"], ["José Müller – “Café”", "4155550123"]]}
      assert Csv.parse("name,phone\r\n" <> <<"Jos", 0xE9, " M", 0xFC, "ller ", 0x96, " ", 0x93, "Caf", 0xE9, 0x94, ",4155550123\r\n">>) == expected

      tabbed = "name\tphone\r\nJosé Müller – “Café”\t4155550123\r\n"
      for endian <- [:little, :big] do
        assert Csv.parse(:unicode.encoding_to_bom({:utf16, endian}) <> :unicode.characters_to_binary(tabbed, :utf8, {:utf16, endian})) == expected
      end
    end

    test "guesses which column is which" do
      assert Csv.guess_mapping(["First Name", "Surname", "Mobile", "E-mail", "Company", "Timezone", "Tags"]) ==
               %{first_name: 0, last_name: 1, phone: 2, email: 3, company: 4, timezone: 5, tags: 6}

      assert Csv.guess_mapping(["name", "cell"]) == %{first_name: 0, phone: 1}
      assert Csv.guess_mapping(["id", "created"]) == %{}
    end

    test "is not misled by columns that only look like a field" do
      # "Hotel" contains "tel", "Order number" is a number, "Stage" contains "tag", "Last order" is not a surname
      assert Csv.guess_mapping(["Hotel", "Order number", "Stage", "Last order", "Mobile", "Surname", "Labels"]) == %{phone: 4, last_name: 5, tags: 6}
      # with nothing better on offer, a "number" or "tel" column is still the phone
      assert Csv.guess_mapping(["Full name", "Contact number"]) == %{first_name: 0, phone: 1}
      assert Csv.guess_mapping(["Tel.", "Account"]) == %{phone: 0, company: 1}
    end
  end

  describe "time zones as people write them" do
    test "common names and abbreviations are understood, and follow daylight saving" do
      for {text, zone} <- [
            {"Eastern Time (US & Canada)", "America/New_York"},
            {"EST", "America/New_York"},
            {"Pacific Standard Time", "America/Los_Angeles"},
            {"pst", "America/Los_Angeles"},
            {"US Central", "America/Chicago"},
            {"america/new_york", "America/New_York"},
            {" America/New York ", "America/New_York"},
            {"Europe/Paris", "Europe/Paris"},
            {"US/Pacific", "America/Los_Angeles"},
            {"utc", "UTC"},
            {"London", "Europe/London"},
            {"los angeles", "America/Los_Angeles"},
            {"BST", "Europe/London"},
            {"CEST", "Europe/Paris"},
            {"W. Europe Standard Time", "Europe/Berlin"},
            {"AEDT", "Australia/Sydney"}
          ],
          do: assert({text, QuietHours.parse_zone(text)} == {text, {:ok, zone}})

      for text <- ["Mars/Olympus", "", "tomorrow", "IST", "Springfield", nil], do: assert(QuietHours.parse_zone(text) == :error)
    end
  end

  describe "quiet hours" do
    @window {9 * 60, 20 * 60}

    test "inside the window in the recipient's own time zone" do
      # 15:00 UTC in January is 10:00 in New York and 07:00 in Los Angeles
      now = ~U[2026-01-15 15:00:00Z]
      assert QuietHours.check(now, "America/New_York", @window) == :ok
      assert QuietHours.check(now, "America/Los_Angeles", @window) == {:wait, ~U[2026-01-15 17:00:00Z]}
    end

    test "after closing, waits for the next morning" do
      assert QuietHours.check(~U[2026-01-16 02:30:00Z], "America/New_York", @window) == {:wait, ~U[2026-01-16 14:00:00Z]}
    end

    test "the boundaries: open at the start minute, closed at the end minute" do
      assert QuietHours.check(~U[2026-01-15 14:00:00Z], "America/New_York", @window) == :ok
      assert {:wait, _} = QuietHours.check(~U[2026-01-15 13:59:59Z], "America/New_York", @window)
      assert {:wait, _} = QuietHours.check(~U[2026-01-16 01:00:00Z], "America/New_York", @window)
      assert QuietHours.check(~U[2026-01-16 00:59:59Z], "America/New_York", @window) == :ok
    end

    test "follows daylight saving: 9am is an hour earlier in UTC in summer" do
      assert QuietHours.check(~U[2026-07-15 12:00:00Z], "America/New_York", @window) == {:wait, ~U[2026-07-15 13:00:00Z]}
      # the night the clocks go forward (8 March 2026): next opening is 09:00 EDT = 13:00 UTC
      assert QuietHours.check(~U[2026-03-08 03:00:00Z], "America/New_York", @window) == {:wait, ~U[2026-03-08 13:00:00Z]}
    end

    test "zones and labels" do
      assert QuietHours.valid_zone?("Africa/Lagos")
      refute QuietHours.valid_zone?("Mars/Olympus")
      refute QuietHours.valid_zone?(nil)
      assert QuietHours.format_minutes(540) == "9am"
      assert QuietHours.format_minutes(1230) == "8:30pm"
      assert QuietHours.format_minutes(0) == "12am"
      assert QuietHours.format_minutes(720) == "12pm"
      # the end of the day is not noon
      assert QuietHours.format_minutes(1440) == "midnight"
    end
  end

  describe "token bucket" do
    test "starts empty and fills at the rate" do
      b = TokenBucket.new(10, 0)
      assert {0, b} = TokenBucket.take(b, 5, 0)
      assert {5, b} = TokenBucket.take(b, 5, 500)
      assert {0, b} = TokenBucket.take(b, 5, 500)
      assert TokenBucket.wait_ms(b) == 100
      assert {1, _} = TokenBucket.take(b, 5, 600)
    end

    test "never saves up more than a second's worth" do
      b = TokenBucket.new(10, 0)
      assert {10, _} = TokenBucket.take(b, 100, 60_000)
    end

    test "over a long run the total is the rate times the time" do
      {total, _} =
        Enum.reduce(1..600, {0, TokenBucket.new(7, 0)}, fn i, {sum, b} ->
          {n, b} = TokenBucket.take(b, 7, i * 100)
          {sum + n, b}
        end)

      assert total == 420
    end

    test "fractional tokens carry over at slow rates" do
      b = TokenBucket.new(1, 0)
      {a, b} = TokenBucket.take(b, 1, 600)
      {c, _} = TokenBucket.take(b, 1, 1000)
      assert {a, c} == {0, 1}
    end
  end

  describe "keywords" do
    test "a keyword must be the whole message" do
      assert Keywords.classify("STOP") == :stop
      assert Keywords.classify(" stop. ") == :stop
      assert Keywords.classify("Unsubscribe!") == :stop
      assert Keywords.classify("opt out") == :stop
      assert Keywords.classify("please stop by on Friday") == :none
      assert Keywords.classify("thanks, see you at the end of the month") == :none
      assert Keywords.classify("START") == :start
      assert Keywords.classify("Help") == :help
      assert Keywords.classify("") == :none
    end

    test "the French keywords count, with or without their accents" do
      for text <- ["ARRET", "Arrêt", "arre\u0302t svp", "ARRÊT."], do: assert({text, Keywords.classify(text)} == {text, :stop})
      assert Keywords.classify("Aide") == :help
      assert Keywords.classify("un arrêt de bus") == :none
    end

    test "an opt-out is understood when it is repeated, polite, or a phrase that can mean nothing else" do
      for body <- ["STOP STOP STOP", "Stop!! stop!!", "please stop", "Stop, please.", "STOP. Thank you", "pls unsubscribe now", "Stop texting me", "stop texting me please", "Remove me from your list", "DON’T TEXT ME", "Do not text me.", "unsubscribe me", "opt out please", "Please opt me out, thanks", "stop contacting me", "No more texts please", "Do not contact this number again", "stop texting this number", "please remove my number", "Leave me alone!", "don't text me anymore"] do
        assert Keywords.classify(body) == :stop, body
      end

      for body <- ["please", "thank you", "can't stop thinking about those boots", "stop by tomorrow?", "don't stop", "please call me", "Yes please", "no more, thanks", "can I opt out of the boots and keep the jacket?", "stop sending the blue ones, send red", "text me again"] do
        refute Keywords.classify(body) == :stop, body
      end

      # Opting back in is never guessed at: it takes the keyword alone.
      assert Keywords.classify("start please") == :none
    end
  end
end
