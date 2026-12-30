defmodule Volley.Phone do
  @moduledoc """
  Turns phone numbers as people type them into E.164 (`+14155550123`).

  Numbers written with a leading `+` or `00` are taken as international.
  Anything else is read as a national number of the default country. This is
  shape checking, not a carrier lookup: it cannot tell a mobile from a landline.
  """

  # country => {calling code, national number lengths, trunk prefix to drop}
  @countries %{
    "US" => {"1", [10], "1"},
    "CA" => {"1", [10], "1"},
    "GB" => {"44", [10], "0"},
    "NG" => {"234", [10], "0"},
    "AU" => {"61", [9], "0"},
    "DE" => {"49", [10, 11], "0"},
    "FR" => {"33", [9], "0"},
    "IN" => {"91", [10], "0"},
    "ZA" => {"27", [9], "0"}
  }

  def countries, do: @countries |> Map.keys() |> Enum.sort()

  # Calling codes after which a national number never starts with the trunk
  # zero, so one written there ("+44 07911…") is dropped, not kept as a digit.
  @zero_trunk_codes for {_, {code, _, "0"}} <- @countries, uniq: true, do: code

  @spec normalize(term, String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def normalize(raw, country \\ "US")

  def normalize(raw, country) when is_binary(raw) do
    trimmed = tidy(raw)
    # "+44 (0)20 7946 0958": the bracketed zero is only dialled inside the country
    trimmed = if trimmed =~ ~r/^(\+|00)/, do: String.replace(trimmed, ~r/\(\s*0\s*\)/, ""), else: trimmed
    cleaned = String.replace(trimmed, ~r/[\s\-\.\(\)\/]/u, "")

    cond do
      trimmed == "" -> {:error, "empty"}
      trimmed =~ ~r/^\d([.,]\d+)?e\+?\d+$/i -> {:error, "a spreadsheet shortened it and the digits are lost; format the column as text and export it again"}
      String.match?(cleaned, ~r/[^\d+]/) -> {:error, "contains letters or symbols"}
      String.starts_with?(cleaned, "+") -> international(String.slice(cleaned, 1..-1//1))
      String.starts_with?(cleaned, "00") -> international(String.slice(cleaned, 2..-1//1))
      true -> national(cleaned, country)
    end
  end

  def normalize(_, _), do: {:error, "empty"}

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
      String.length(digits) < 8 -> {:error, "too short"}
      String.length(digits) > 15 -> {:error, "too long"}
      String.starts_with?(digits, "1") -> nanp(String.slice(digits, 1..-1//1))
      true -> {:ok, "+" <> digits}
    end
  end

  defp drop_trunk_zero(digits) do
    case Enum.find(@zero_trunk_codes, &String.starts_with?(digits, &1 <> "0")) do
      nil -> digits
      code -> code <> String.slice(digits, (String.length(code) + 1)..-1//1)
    end
  end

  defp national(digits, country) do
    case Map.get(@countries, country) do
      nil ->
        {:error, "unknown default country #{country}"}

      {"1", _, _} ->
        nanp(if String.length(digits) == 11 and String.starts_with?(digits, "1"), do: String.slice(digits, 1..-1//1), else: digits)

      {code, lengths, trunk} ->
        local = if String.starts_with?(digits, trunk), do: String.slice(digits, String.length(trunk)..-1//1), else: digits
        # "447911123456": the country code with its plus left off. It is longer
        # than any national number, so it cannot be mistaken for one.
        abroad = if String.starts_with?(digits, code) and String.length(digits) > Enum.max(lengths), do: digits |> drop_trunk_zero() |> String.slice(String.length(code)..-1//1), else: ""

        cond do
          String.length(abroad) in lengths and not String.contains?(abroad, "+") -> {:ok, "+" <> code <> abroad}
          String.contains?(digits, "+") -> {:error, "contains letters or symbols"}
          String.length(local) < Enum.min(lengths) -> {:error, "too short"}
          String.length(local) > Enum.max(lengths) -> {:error, "too long"}
          String.length(local) in lengths -> {:ok, "+" <> code <> local}
          true -> {:error, "wrong length"}
        end
    end
  end

  # North American numbers: NXX-NXX-XXXX, where N is 2 to 9.
  defp nanp(digits) do
    cond do
      String.contains?(digits, "+") -> {:error, "contains letters or symbols"}
      String.length(digits) < 10 -> {:error, "too short"}
      String.length(digits) > 10 -> {:error, "too long"}
      not String.match?(digits, ~r/^[2-9]\d{2}[2-9]\d{6}$/) -> {:error, "not a valid North American number"}
      true -> {:ok, "+1" <> digits}
    end
  end

  @doc "`+14155550123` as `+1 (415) 555-0123`; other countries are grouped loosely."
  def pretty("+1" <> <<a::binary-size(3), b::binary-size(3), c::binary-size(4)>>), do: "+1 (#{a}) #{b}-#{c}"
  def pretty(other) when is_binary(other), do: other
  def pretty(_), do: ""
end
