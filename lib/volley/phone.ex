defmodule Volley.Phone do
  @moduledoc """
  Turns phone numbers as people type them into E.164 (`+14155550123`).

  Numbers written with a leading `+` or `00` are taken as international.
  Anything else is read as a national number of the default country. This is
  shape checking, not a carrier lookup: it cannot tell a mobile from a landline.
  """

  # country => {calling code, national number lengths, trunk prefix to drop}
  @countries %{
    "AU" => {"61", [9], "0"},
    "BE" => {"32", [8, 9], "0"},
    "BR" => {"55", [10, 11], "0"},
    "CA" => {"1", [10], "1"},
    "CH" => {"41", [9], "0"},
    "DE" => {"49", [10, 11], "0"},
    "ES" => {"34", [9], ""},
    "FR" => {"33", [9], "0"},
    "GB" => {"44", [10], "0"},
    "GH" => {"233", [9], "0"},
    "IE" => {"353", [9], "0"},
    "IN" => {"91", [10], "0"},
    "KE" => {"254", [9], "0"},
    "MX" => {"52", [10], ""},
    "NG" => {"234", [10], "0"},
    "NL" => {"31", [9], "0"},
    "NZ" => {"64", [8, 9, 10], "0"},
    "PT" => {"351", [9], ""},
    "SE" => {"46", [9], "0"},
    "SG" => {"65", [8], ""},
    "US" => {"1", [10], "1"},
    "ZA" => {"27", [9], "0"}
  }

  @names %{
    "AU" => "Australia", "BE" => "Belgium", "BR" => "Brazil", "CA" => "Canada", "CH" => "Switzerland", "DE" => "Germany",
    "ES" => "Spain", "FR" => "France", "GB" => "United Kingdom", "GH" => "Ghana", "IE" => "Ireland", "IN" => "India",
    "KE" => "Kenya", "MX" => "Mexico", "NG" => "Nigeria", "NL" => "Netherlands", "NZ" => "New Zealand", "PT" => "Portugal",
    "SE" => "Sweden", "SG" => "Singapore", "US" => "United States", "ZA" => "South Africa"
  }

  def countries, do: @countries |> Map.keys() |> Enum.sort()

  @doc "Countries for a menu, by name: `{\"GB\", \"United Kingdom (+44)\"}`."
  def country_options do
    @countries |> Enum.map(fn {c, {code, _, _}} -> {c, "#{@names[c]} (+#{code})"} end) |> Enum.sort_by(&elem(&1, 1))
  end

  # Calling codes after which a national number never starts with the trunk
  # zero, so one written there ("+44 07911…") is dropped, not kept as a digit.
  @zero_trunk_codes for {_, {code, _, "0"}} <- @countries, uniq: true, do: code

  @spec normalize(term, String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def normalize(raw, country \\ "US")

  def normalize(raw, country) when is_binary(raw) do
    trimmed = if plain?(raw), do: String.trim(raw), else: tidy(raw)
    # "+44 (0)20 7946 0958": the bracketed zero is only dialled inside the country
    abroad? = String.starts_with?(trimmed, ["+", "00"]) and String.contains?(trimmed, "(")
    trimmed = if abroad?, do: String.replace(trimmed, ~r/\(\s*0\s*\)/, ""), else: trimmed
    cleaned = if plain?(trimmed), do: for(<<c <- trimmed>>, c == ?+ or c in ?0..?9, into: "", do: <<c>>), else: String.replace(trimmed, ~r/[\s\-\.\(\)\/]/u, "")

    cond do
      trimmed == "" -> {:error, "empty"}
      String.contains?(trimmed, ["e", "E"]) and trimmed =~ ~r/^\d([.,]\d+)?e\+?\d+$/i -> {:error, "a spreadsheet shortened it and the digits are lost; format the column as text and export it again"}
      not plain?(cleaned) and trimmed =~ ~r/^[+(\d][\d\s().\-\/]{5,}[\s,;]*(x|ext|extension|poste)\.?\s*\d+$/iu -> {:error, "has an extension, and a phone behind one cannot be texted"}
      several?(trimmed) -> {:error, "holds more than one number; keep the one to text"}
      not plain?(cleaned) -> {:error, "contains letters or symbols"}
      String.starts_with?(cleaned, "+") -> international(drop(cleaned, 1))
      String.starts_with?(cleaned, "00") -> international(drop(cleaned, 2))
      true -> national(cleaned, country)
    end
  end

  def normalize(_, _), do: {:error, "empty"}

  # Most numbers in a file are only digits and the usual punctuation, and need
  # none of the patterns below, which are slow over a hundred thousand rows.
  # A dot is left to them: it may be a decimal point.
  defp plain?(<<c, rest::binary>>) when c in ?0..?9 or c in ~c"+-() /", do: plain?(rest)
  defp plain?(rest), do: rest == ""

  # "415-555-0123 / 415-555-0199", or the " ::: " Google Contacts puts between them.
  defp several?(text) do
    String.contains?(text, ["/", ",", ";", "|", ":::", "\n", " or ", " and "]) and
      text |> String.split(~r{[/,;|\n]|:::| or | and }) |> Enum.count(&(&1 |> String.replace(~r/\D/, "") |> byte_size() >= 7)) > 1
  end

  # What copying leaves around a number: invisible marks from address books and
  # web pages, typographic dashes and spaces, a "tel:" link, and the ".0" a
  # spreadsheet adds when it takes the column for decimals.
  defp tidy(raw) do
    raw
    |> String.replace(~r/[\x{200B}-\x{200F}\x{202A}-\x{202E}\x{2060}-\x{2069}\x{FEFF}]/u, "")
    |> String.replace(~r/[\x{2010}-\x{2015}\x{2212}]/u, "-")
    |> String.replace(~r/[\x{00A0}\x{2000}-\x{200A}\x{202F}\x{3000}]/u, " ")
    |> String.trim()
    |> String.replace(~r/^tel:\s*/i, "")
    |> String.replace(~r/^(\+?\d{7,15})\.0+$/, "\\1")
  end

  defp international(digits) do
    digits = drop_trunk_zero(digits)

    cond do
      String.contains?(digits, "+") -> {:error, "contains letters or symbols"}
      String.starts_with?(digits, "0") -> {:error, "country code cannot start with 0"}
      byte_size(digits) < 8 -> {:error, "too short"}
      byte_size(digits) > 15 -> {:error, "too long"}
      String.starts_with?(digits, "1") -> nanp(drop(digits, 1))
      true -> {:ok, "+" <> digits}
    end
  end

  # By now a number is digits and pluses only, one byte each.
  defp drop(digits, n), do: binary_part(digits, n, byte_size(digits) - n)

  defp drop_trunk_zero(digits) do
    case Enum.find(@zero_trunk_codes, &String.starts_with?(digits, &1 <> "0")) do
      nil -> digits
      code -> code <> drop(digits, byte_size(code) + 1)
    end
  end

  defp national(digits, country) do
    case Map.get(@countries, country) do
      nil ->
        {:error, "unknown default country #{country}"}

      {"1", _, _} ->
        nanp(if byte_size(digits) == 11 and String.starts_with?(digits, "1"), do: drop(digits, 1), else: digits)

      {code, lengths, trunk} ->
        local = if String.starts_with?(digits, trunk), do: drop(digits, byte_size(trunk)), else: digits
        # "447911123456": the country code with its plus left off. It is longer
        # than any national number, so it cannot be mistaken for one.
        abroad = if String.starts_with?(digits, code) and byte_size(digits) > Enum.max(lengths), do: digits |> drop_trunk_zero() |> drop(byte_size(code)), else: ""

        cond do
          byte_size(abroad) in lengths and not String.contains?(abroad, "+") -> {:ok, "+" <> code <> abroad}
          String.contains?(digits, "+") -> {:error, "contains letters or symbols"}
          byte_size(local) < Enum.min(lengths) -> {:error, "too short"}
          byte_size(local) > Enum.max(lengths) -> {:error, "too long"}
          byte_size(local) in lengths -> {:ok, "+" <> code <> local}
          true -> {:error, "wrong length"}
        end
    end
  end

  # North American numbers: NXX-NXX-XXXX, where N is 2 to 9.
  defp nanp(digits) do
    cond do
      String.contains?(digits, "+") -> {:error, "contains letters or symbols"}
      byte_size(digits) < 10 -> {:error, "too short"}
      byte_size(digits) > 10 -> {:error, "too long"}
      match?(<<area, _, _, exchange, _::binary>> when area in ?2..?9 and exchange in ?2..?9, digits) -> {:ok, "+1" <> digits}
      true -> {:error, "not a valid North American number"}
    end
  end

  @codes @countries |> Map.values() |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> List.delete("1")

  @doc "`+14155550123` as `+1 (415) 555-0123`; countries in the list above get their code set apart and the rest in groups."
  def pretty("+1" <> <<a::binary-size(3), b::binary-size(3), c::binary-size(4)>>), do: "+1 (#{a}) #{b}-#{c}"
  def pretty("+44" <> <<a::binary-size(4), b::binary-size(6)>>), do: "+44 #{a} #{b}"

  def pretty("+" <> digits = other) do
    case Enum.find(@codes, &String.starts_with?(digits, &1)) do
      nil -> other
      code -> Enum.join(["+" <> code | digits |> drop(byte_size(code)) |> groups()], " ")
    end
  end

  def pretty(other) when is_binary(other), do: other
  def pretty(_), do: ""

  # Threes from the left, with no group of one or two left over at the end.
  defp groups(digits) when byte_size(digits) <= 4, do: [digits]
  defp groups(<<_::binary-size(8)>> = digits), do: [binary_part(digits, 0, 4), binary_part(digits, 4, 4)]
  defp groups(<<_::binary-size(5)>> = digits), do: [binary_part(digits, 0, 2), binary_part(digits, 2, 3)]
  defp groups(<<head::binary-size(3), rest::binary>>), do: [head | groups(rest)]
end
