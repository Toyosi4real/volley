defmodule Volley.Csv do
  @moduledoc """
  A small reader for the CSV files people export from spreadsheets and CRMs:
  quoted fields, doubled quotes, line breaks inside quotes, CRLF or LF, a
  byte-order mark, and comma, semicolon or tab as the separator. A lone
  carriage return also ends a line, as in the "CSV (Macintosh)" format some
  spreadsheets still offer.
  """

  @spec parse(binary) :: {:ok, [[String.t()]]} | {:error, String.t()}
  def parse(data) when is_binary(data) do
    data = String.replace_prefix(data, "\uFEFF", "")

    if String.valid?(data) do
      sep = separator(data)
      rows(data, sep, "", [], [], 1)
    else
      {:error, "the file is not UTF-8 text; save it as CSV UTF-8 and try again"}
    end
  end

  @doc "Guesses the separator from the first line."
  def separator(data) do
    line = data |> String.split(~r/\r\n?|\n/, parts: 2) |> hd()
    Enum.max_by([?,, ?;, ?\t], fn c -> line |> String.to_charlist() |> Enum.count(&(&1 == c)) end)
  end

  # field: text so far; row: fields so far, reversed; acc: rows so far, reversed
  defp rows(<<>>, _sep, "", [], acc, _line), do: {:ok, Enum.reverse(acc)}
  defp rows(<<>>, _sep, field, row, acc, _line), do: {:ok, Enum.reverse(push(acc, [field | row]))}

  defp rows(<<?", rest::binary>>, sep, "", row, acc, line) do
    case quoted(rest, "", line) do
      {:ok, field, rest, line} -> after_quoted(rest, sep, field, row, acc, line)
      :error -> {:error, "a quoted value opened on line #{line} is never closed"}
    end
  end

  defp rows(<<c, rest::binary>>, sep, field, row, acc, line) when c == sep, do: rows(rest, sep, "", [field | row], acc, line)
  defp rows(<<"\r\n", rest::binary>>, sep, field, row, acc, line), do: rows(rest, sep, "", [], push(acc, [field | row]), line + 1)
  defp rows(<<c, rest::binary>>, sep, field, row, acc, line) when c in [?\n, ?\r], do: rows(rest, sep, "", [], push(acc, [field | row]), line + 1)
  defp rows(<<c::utf8, rest::binary>>, sep, field, row, acc, line), do: rows(rest, sep, field <> <<c::utf8>>, row, acc, line)

  defp after_quoted(<<c, rest::binary>>, sep, field, row, acc, line) when c == sep, do: rows(rest, sep, "", [field | row], acc, line)
  defp after_quoted(<<"\r\n", rest::binary>>, sep, field, row, acc, line), do: rows(rest, sep, "", [], push(acc, [field | row]), line + 1)
  defp after_quoted(<<c, rest::binary>>, sep, field, row, acc, line) when c in [?\n, ?\r], do: rows(rest, sep, "", [], push(acc, [field | row]), line + 1)
  defp after_quoted(<<>>, _sep, field, row, acc, _line), do: {:ok, Enum.reverse(push(acc, [field | row]))}
  # Text after a closing quote: keep it rather than fail the whole file.
  defp after_quoted(rest, sep, field, row, acc, line), do: rows(rest, sep, field, row, acc, line)

  defp quoted(<<?", ?", rest::binary>>, field, line), do: quoted(rest, field <> "\"", line)
  defp quoted(<<?", rest::binary>>, field, line), do: {:ok, field, rest, line}
  defp quoted(<<"\r\n", rest::binary>>, field, line), do: quoted(rest, field <> "\r\n", line + 1)
  defp quoted(<<c, rest::binary>>, field, line) when c in [?\n, ?\r], do: quoted(rest, field <> <<c>>, line + 1)
  defp quoted(<<c::utf8, rest::binary>>, field, line), do: quoted(rest, field <> <<c::utf8>>, line)
  defp quoted(<<>>, _field, _line), do: :error

  defp push(acc, reversed_row) do
    row = reversed_row |> Enum.reverse() |> Enum.map(&String.trim/1)
    if Enum.all?(row, &(&1 == "")), do: acc, else: [row | acc]
  end

  @doc """
  Suggests which column holds which contact field, from the header names.
  Returns a map of field => column index.
  """
  def guess_mapping(headers) do
    # Each field lists its patterns from the surest to the loosest, and the
    # first pattern that any free column matches wins, so "Mobile" is taken
    # as the phone before "Order number" is, wherever they sit in the file.
    patterns = [
      phone: [~r/phone|mobile|\bcell|msisdn/i, ~r/\btel|number/i],
      first_name: [~r/^(first|given|fname|first[ _-]?name)/i, ~r/^(full[ _-]?)?name$/i],
      last_name: [~r/last[ _-]?name|surname|family|lname|^last$/i],
      email: [~r/e-?mail/i],
      company: [~r/company|organi[sz]ation|business/i, ~r/account/i],
      timezone: [~r/time[ _-]?zone|^tz$/i],
      tags: [~r/\b(tags?|labels?|segments?)\b/i]
    ]

    Enum.reduce(patterns, %{}, fn {field, alternatives}, map ->
      taken = Map.values(map)
      free = headers |> Enum.with_index() |> Enum.reject(fn {_, i} -> i in taken end)

      case Enum.find_value(alternatives, fn pattern -> Enum.find(free, fn {header, _} -> header =~ pattern end) end) do
        nil -> map
        {_, i} -> Map.put(map, field, i)
      end
    end)
  end
end
