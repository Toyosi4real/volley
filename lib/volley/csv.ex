defmodule Volley.Csv do
  @moduledoc """
  A small reader for the CSV files people export from spreadsheets and CRMs:
  quoted fields, doubled quotes, line breaks inside quotes, CRLF or LF, a
  byte-order mark, and comma, semicolon or tab as the separator. A lone
  carriage return also ends a line, as in the "CSV (Macintosh)" format some
  spreadsheets still offer.

  Text may be UTF-8, UTF-16 (Excel's "Unicode Text") or Windows-1252, which
  is what plain "CSV" from Excel on Windows is, accents and all.
  """

  @spec parse(binary) :: {:ok, [[String.t()]]} | {:error, String.t()}
  def parse(data) when is_binary(data) do
    with {:ok, rows} <- parse_numbered(data), do: {:ok, Enum.map(rows, &elem(&1, 1))}
  end

  @doc """
  The rows with something in them, each with the row number a spreadsheet
  shows for it: blank rows count, and a line break inside a cell does not.
  """
  @spec parse_numbered(binary) :: {:ok, [{pos_integer, [String.t()]}]} | {:error, String.t()}
  def parse_numbered(data) when is_binary(data) do
    with {:ok, rows} <- read(data) do
      {:ok, for({row, n} <- Enum.with_index(rows, 1), Enum.any?(row, &(&1 != "")), do: {n, row})}
    end
  end

  defp read(data) do
    with {:ok, text} <- to_utf8(data) do
      # "sep=;" on a line of its own is an instruction to Excel, not a row.
      case Regex.run(~r/\Asep=([,;\t])(?:\r\n|\r|\n)/i, text) do
        [line, <<sep>>] -> rows(binary_part(text, byte_size(line), byte_size(text) - byte_size(line)), sep, "", [], [], 2)
        nil -> rows(text, separator(text), "", [], [], 1)
      end
    end
  end

  # A workbook is a zip archive, whatever its name ends in.
  defp to_utf8("PK\x03\x04" <> _), do: {:error, "it is an Excel workbook, not a CSV; open it, choose Save As, and pick “CSV UTF-8”"}
  defp to_utf8(<<0xD0, 0xCF, 0x11, 0xE0, _::binary>>), do: {:error, "it is an old Excel workbook, not a CSV; open it, choose Save As, and pick “CSV UTF-8”"}
  defp to_utf8(<<0xFF, 0xFE, rest::binary>>), do: utf16(rest, :little)
  defp to_utf8(<<0xFE, 0xFF, rest::binary>>), do: utf16(rest, :big)

  defp to_utf8(data) do
    data = String.replace_prefix(data, "\uFEFF", "")

    cond do
      String.contains?(data, <<0>>) -> not_text()
      String.valid?(data) -> {:ok, data}
      true -> windows_1252(data)
    end
  end

  defp utf16(data, endian) do
    case :unicode.characters_to_binary(data, {:utf16, endian}) do
      text when is_binary(text) -> if String.contains?(text, <<0>>), do: not_text(), else: {:ok, text}
      _ -> not_text()
    end
  end

  # Windows-1252 is Latin-1 except for these, and the five codes it leaves undefined.
  @windows Enum.zip(
             [0x80, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8E, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9E, 0x9F],
             ~c"€‚ƒ„…†‡ˆ‰Š‹ŒŽ‘’“”•–—˜™š›œžŸ"
           )
           |> Map.new()

  defp windows_1252(data) do
    if data =~ ~r/[\x00-\x08\x0E-\x1F\x81\x8D\x8F\x90\x9D]/ do
      not_text()
    else
      {:ok, for(<<byte <- data>>, into: "", do: <<Map.get(@windows, byte, byte)::utf8>>)}
    end
  end

  defp not_text, do: {:error, "the file is not text; save it as CSV UTF-8 and try again"}

  @doc """
  One line of CSV. A cell that a spreadsheet would run as a formula, which a
  contact's name or a reply can be made to look like, is written with a quote
  mark in front so that it stays text. Phone numbers keep their plus.
  """
  @spec line([term]) :: iodata
  def line(cells), do: [cells |> Enum.map(&cell/1) |> Enum.intersperse(","), "\r\n"]

  defp cell(nil), do: ""

  defp cell(value) do
    text = to_string(value)
    text = if text =~ ~r/\A[=+\-@\t\r]/ and not (text =~ ~r/\A[+\-]?[\d.]+\z/), do: "'" <> text, else: text
    if text =~ ~r/[",;\r\n\t]/, do: ["\"", String.replace(text, "\"", "\"\""), "\""], else: text
  end

  @doc "Guesses the separator from the first line with something on it, leaving out what is inside quotes."
  def separator(data) do
    line = Regex.replace(~r/"[^"]*"/, first_line(data), "")
    Enum.max_by([?,, ?;, ?\t], fn c -> line |> String.to_charlist() |> Enum.count(&(&1 == c)) end)
  end

  defp first_line(data) do
    case String.split(data, ~r/\r\n?|\n/, parts: 2) do
      [line, rest] -> if String.trim(line) == "", do: first_line(rest), else: line
      [line] -> line
    end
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

  defp push(acc, reversed_row), do: [reversed_row |> Enum.reverse() |> Enum.map(&String.trim/1) | acc]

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
      first_name: [~r/^(first|given|fname|first[ _-]?name)/i],
      last_name: [~r/last[ _-]?name|surname|family|lname|^last$/i],
      full_name: [~r/^((full|display|contact|customer|client)[ _-]?)?name$/i],
      email: [~r/e-?mail/i],
      company: [~r/company|organi[sz]ation|business/i, ~r/account/i],
      timezone: [~r/time[ _-]?zone|^tz$/i],
      tags: [~r/\b(tags?|labels?|segments?)\b/i],
      opt_out: [~r/opt(ed)?[ _-]?out|unsubscribed|do[ _-]?not[ _-]?(text|contact|call)|\bdnc\b/i, ~r/^((sms|subscription|contact|marketing)[ _-]?)?status$/i]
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
