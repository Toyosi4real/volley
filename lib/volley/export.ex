defmodule Volley.Export do
  @moduledoc """
  Contacts and campaign reports as CSV, a page of rows at a time, so a long
  list never sits in memory whole. Times are in the workspace's zone.
  """
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.{Repo, Message, Audience, Csv, Settings}
  alias Volley.Accounts.Scope

  @page 1000

  @doc "The contacts a search and filter find (the options of `Audience.contacts/1`). The file can be imported again."
  def contacts(scope, opts) do
    zone = Settings.get(scope, "default_timezone")
    header = ["First name", "Last name", "Phone", "Email", "Company", "Time zone", "Tags", "Status", "Opted out (#{zone})", "Added (#{zone})"]

    pages(header, fn last ->
      scope
      |> Audience.contacts_after(opts, last, @page)
      |> Enum.map(fn c ->
        {c.id, [c.first_name, c.last_name, c.phone, c.email, c.company, c.timezone, Enum.join(c.tags, ", "), label(c.status), time(c.opted_out_at, zone), time(c.inserted_at, zone)]}
      end)
    end)
  end

  @doc "What became of every message of a campaign."
  def campaign(campaign) do
    zone = Settings.get(Scope.of(campaign), "default_timezone")
    header = ["Name", "Phone", "Variant", "Status", "Reason", "Parts", "Cost (USD)", "Sent (#{zone})", "Delivered (#{zone})", "Replied (#{zone})", "Message"]

    pages(header, fn last ->
      Repo.all(from(m in Message, where: m.campaign_id == ^campaign.id and m.kind == "campaign" and m.id > ^last, order_by: m.id, limit: @page, preload: [:contact]), mine(campaign))
      |> Enum.map(fn m ->
        {m.id,
         [
           Volley.Contact.name(m.contact), m.contact.phone, m.variant && String.upcase(m.variant), label(m.status), m.error, m.segments,
           :erlang.float_to_binary(m.cost_micros / 1_000_000, decimals: 4), time(m.sent_at, zone), time(m.delivered_at, zone), time(m.replied_at, zone), m.body
         ]}
      end)
    end)
  end

  # The byte-order mark is what makes Excel read the file as UTF-8.
  defp pages(header, fetch) do
    rows =
      Stream.unfold(0, fn last ->
        case fetch.(last) do
          [] -> nil
          page -> {Enum.map(page, fn {_, cells} -> Csv.line(cells) end), page |> List.last() |> elem(0)}
        end
      end)

    Stream.concat([["\uFEFF", Csv.line(header)]], rows)
  end

  defp time(nil, _), do: nil
  defp time(at, zone), do: at |> VolleyWeb.Format.local(zone) |> Calendar.strftime("%Y-%m-%d %H:%M")

  defp label(status), do: VolleyWeb.Format.status_label(status)
end
