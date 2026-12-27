defmodule Volley.Template do
  @moduledoc """
  Merge fields: `Hi {{first_name}}` or, with a fallback for blanks,
  `Hi {{first_name|there}}`.
  """

  @field ~r/\{\{\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*(?:\|([^}]*))?\}\}/

  @known ~w(first_name last_name full_name company phone email)

  def known_fields, do: @known

  @doc "Field names used, in order of first appearance."
  def fields(text), do: @field |> Regex.scan(text) |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq()

  @doc "Fields used with no fallback, which leave a gap for contacts missing them."
  def fields_without_fallback(text) do
    @field |> Regex.scan(text) |> Enum.filter(&(length(&1) == 2)) |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq()
  end

  @doc "Anything that looks like a field but is not written correctly, e.g. `{first_name}` or `{{first name}}`."
  def malformed(text) do
    stripped = Regex.replace(@field, text, "")
    Regex.scan(~r/\{\{[^}]*\}\}|\{\{[^}]*$|(?<!\{)\{[a-zA-Z_ ]+\}(?!\})/, stripped) |> Enum.map(&hd/1) |> Enum.uniq()
  end

  @doc "Fills the fields from a map with string keys. Runs of spaces left by blanks are closed up."
  def render(text, values) when is_map(values) do
    @field
    |> Regex.replace(text, fn _, name, fallback ->
      case values |> Map.get(name) |> to_string() |> String.trim() do
        "" -> String.trim(fallback)
        value -> value
      end
    end)
    |> String.replace(~r/[ \t]{2,}/, " ")
    |> String.replace(~r/ +([,.!?])/, "\\1")
    |> String.trim()
  end

  @doc "The values a contact offers to a template."
  def values(contact) do
    base = %{
      "first_name" => contact.first_name,
      "last_name" => contact.last_name,
      "full_name" => [contact.first_name, contact.last_name] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" "),
      "company" => contact.company,
      "email" => contact.email,
      "phone" => contact.phone
    }

    Map.merge(contact.fields || %{}, base)
  end
end
