defmodule Volley.Keywords do
  @moduledoc """
  The reply keywords every sender must honour. A message counts as a keyword
  only when the keyword is the whole message (punctuation and case aside), so
  "please stop by on Friday" does not unsubscribe anyone.
  """

  @stop ~w(stop stopall unsubscribe cancel end quit optout revoke)
  @start ~w(start unstop subscribe yes optin)
  @help ~w(help info)

  @spec classify(String.t()) :: :stop | :start | :help | :none
  def classify(body) when is_binary(body) do
    word = body |> String.downcase() |> String.replace(~r/[^a-z]/, "")

    cond do
      word in @stop -> :stop
      word in @start -> :start
      word in @help -> :help
      true -> :none
    end
  end

  def stop_words, do: @stop
  def start_words, do: @start
  def help_words, do: @help
end
