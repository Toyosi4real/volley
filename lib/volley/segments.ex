defmodule Volley.Segments do
  @moduledoc """
  How a text message is split and billed.

  Carriers send text in the 7-bit GSM alphabet when every character fits it:
  160 characters in one message, or 153 per part once it has to be split,
  because each part then carries a joining header. A few GSM characters
  (`^ { } \\ [ ] ~ |` and the euro sign) take two slots each. One character
  outside the alphabet, such as an emoji or a curly quote, switches the whole
  message to UCS-2: 70 characters, or 67 per part, counted in UTF-16 units.
  A character that takes two slots is never split between two parts.
  """

  @basic ~c"@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà"
  @extended ~c"\f^{}\\[~]|€"

  @basic_set MapSet.new(@basic)
  @extended_set MapSet.new(@extended)

  @type t :: %{
          encoding: :gsm7 | :ucs2,
          units: non_neg_integer,
          segments: non_neg_integer,
          per_segment: pos_integer,
          remaining: non_neg_integer,
          offenders: [String.t()]
        }

  @doc "Encoding, length in billing units, number of parts, and room left in the last part."
  @spec count(String.t()) :: t
  def count(text) when is_binary(text) do
    chars = String.to_charlist(text)
    offenders = chars |> Enum.reject(&gsm?/1) |> Enum.uniq()

    if offenders == [] do
      build(:gsm7, Enum.map(chars, &if(MapSet.member?(@extended_set, &1), do: 2, else: 1)), 160, 153, [])
    else
      build(:ucs2, Enum.map(chars, &if(&1 > 0xFFFF, do: 2, else: 1)), 70, 67, Enum.map(offenders, &<<&1::utf8>>))
    end
  end

  defp gsm?(c), do: MapSet.member?(@basic_set, c) or MapSet.member?(@extended_set, c)

  # `widths` is the slots each character takes, in order.
  defp build(encoding, widths, single, multi, offenders) do
    units = Enum.sum(widths)

    {segments, per_segment, used_in_last} =
      cond do
        units == 0 -> {0, single, 0}
        units <= single -> {1, single, units}
        true -> pack(widths, multi)
      end

    %{encoding: encoding, units: units, segments: segments, per_segment: per_segment, remaining: per_segment - used_in_last, offenders: offenders}
  end

  # A two-slot character (a GSM escape pair, or a UTF-16 surrogate pair) is
  # never cut in half: when only one slot is left in a part it moves whole to
  # the next one, so such a message can need a part more than its length suggests.
  defp pack(widths, multi) do
    {segments, used} =
      Enum.reduce(widths, {1, 0}, fn w, {segments, used} ->
        if used + w > multi, do: {segments + 1, w}, else: {segments, used + w}
      end)

    {segments, multi, used}
  end

  @doc """
  Replaces common typographic characters with GSM equivalents, so a pasted
  curly quote does not silently more than double the cost of a campaign.
  """
  @spec simplify(String.t()) :: String.t()
  def simplify(text) do
    text
    |> String.replace(["\u2018", "\u2019", "\u201A", "\u2032"], "'")
    |> String.replace(["\u201C", "\u201D", "\u201E", "\u2033"], "\"")
    |> String.replace(["\u2013", "\u2014", "\u2212"], "-")
    |> String.replace("\u2026", "...")
    |> String.replace(["\u00A0", "\u2009", "\u202F"], " ")
  end
end
