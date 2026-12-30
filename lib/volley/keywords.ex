defmodule Volley.Keywords do
  @moduledoc """
  The reply keywords every sender must honour. A message counts as a keyword
  only when the keyword is the whole message (punctuation and case aside), so
  "please stop by on Friday" does not unsubscribe anyone.

  Opting out is read a little more widely than the other two, because missing
  one is the costly mistake: the keyword may be repeated or said politely
  ("STOP STOP", "please stop", "Unsubscribe, thanks"), and a few phrases that
  can mean nothing else ("stop texting me", "remove me") count as well.
  Opting back in is never guessed at.
  """

  # ARRET and AIDE are the French ones, which Canadian carriers require beside the English.
  @stop ~w(stop stopall unsubscribe cancel end quit optout revoke arret)
  @start ~w(start unstop subscribe yes optin)
  @help ~w(help info aide)

  # Words that may stand beside a stop keyword without changing what it means.
  @courtesy ~w(please pls plz thanks thank you thx now svp merci)

  @stop_phrases [
    "stop texting",
    "stop texting me",
    "stop messaging me",
    "stop sending me texts",
    "stop sending me messages",
    "unsubscribe me",
    "remove me",
    "remove me from this list",
    "remove me from your list",
    "take me off this list",
    "take me off your list",
    "opt me out",
    "do not text me",
    "dont text me"
  ]

  @spec classify(String.t()) :: :stop | :start | :help | :none
  def classify(body) when is_binary(body) do
    # Accents are taken off, so "Arrêt" is read as "arret".
    lower = body |> String.downcase() |> String.normalize(:nfd) |> String.replace(~r/\p{Mn}/u, "")
    word = String.replace(lower, ~r/[^a-z]/, "")
    words = lower |> String.replace(~r/['\x{2019}]/u, "") |> String.split(~r/[^a-z]+/, trim: true)

    cond do
      word in @stop -> :stop
      stop_request?(words) -> :stop
      word in @start -> :start
      word in @help -> :help
      true -> :none
    end
  end

  defp stop_request?(words) do
    rest = Enum.reject(words, &(&1 in @courtesy))

    cond do
      rest == [] -> false
      Enum.all?(rest, &(&1 in @stop)) -> true
      true -> Enum.join(rest, " ") in @stop_phrases
    end
  end

  def stop_words, do: @stop
  def start_words, do: @start
  def help_words, do: @help
end
