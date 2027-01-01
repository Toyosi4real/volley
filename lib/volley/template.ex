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
  def render(text, values) when is_map(values), do: renderer(text).(values)

  @doc "The same as `render/2` for many people: reads the text once and returns a function of the values."
  def renderer(text) do
    parts =
      for part <- Regex.split(@field, text, include_captures: true) do
        case Regex.run(@field, part) do
          nil -> part
          [_, name] -> {name, ""}
          [_, name, fallback] -> {name, String.trim(fallback)}
        end
      end

    fn values -> parts |> Enum.map_join(&fill(&1, values)) |> close_up() end
  end

  defp fill(text, _) when is_binary(text), do: text

  defp fill({name, fallback}, values) do
    case values |> Map.get(name) |> to_string() |> String.trim() do
      "" -> fallback
      value -> value
    end
  end

  # Most messages have no gap to close, and looking first is much quicker than replacing.
  defp close_up(text) do
    text = if String.contains?(text, ["  ", "\t"]), do: String.replace(text, ~r/[ \t]{2,}/, " "), else: text
    text = if String.contains?(text, [" ,", " .", " !", " ?"]), do: String.replace(text, ~r/ +([,.!?])/, "\\1"), else: text
    String.trim(text)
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
