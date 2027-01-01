defmodule Volley.Audience do
  @moduledoc "Contacts, lists and CSV import, each belonging to one account."
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.{Repo, Contact, Suppression, Settings, Phone, Csv, Events}
  alias Volley.Accounts.Scope
  alias Volley.List, as: ContactList

  # ---- lists ----

  def lists(scope) do
    Repo.all(
      from(l in ContactList,
        left_join: m in "list_members", on: m.list_id == l.id,
        left_join: c in Contact, on: c.id == m.contact_id,
        group_by: l.id,
        order_by: l.name,
        select: %{
          id: l.id,
          name: l.name,
          description: l.description,
          inserted_at: l.inserted_at,
          total: count(c.id),
          subscribed: sum(fragment("CASE WHEN ? = 'subscribed' THEN 1 ELSE 0 END", c.status))
        }),
      mine(scope)
    )
    |> Enum.map(&%{&1 | subscribed: &1.subscribed || 0})
  end

  def get_list(scope, id), do: Repo.get(ContactList, id, mine(scope))

  def create_list(scope, attrs), do: %ContactList{account_id: scope.account_id} |> ContactList.changeset(attrs) |> Repo.insert() |> tell()

  def update_list(scope, id, attrs) do
    case get_list(scope, id) do
      nil -> {:error, :gone}
      list -> list |> ContactList.changeset(attrs) |> Repo.update() |> tell()
    end
  end

  def delete_list(scope, id) do
    case get_list(scope, id) do
      nil -> :ok
      list -> list |> Repo.delete() |> tell(); :ok
    end
  end

  # Other open windows show what has changed.
  defp tell({:ok, row} = done) do
    Events.broadcast(row, "audience", :audience_changed)
    done
  end

  defp tell(other), do: other

  @doc "How many people on a list can and cannot be texted."
  def list_counts(_scope, nil), do: %{total: 0, subscribed: 0, opted_out: 0}

  def list_counts(scope, list_id) do
    rows =
      Repo.all(
        from(c in Contact,
          join: m in "list_members", on: m.contact_id == c.id,
          where: m.list_id == ^list_id,
          group_by: c.status,
          select: {c.status, count()}),
        mine(scope)
      )
      |> Map.new()

    sub = Map.get(rows, "subscribed", 0)
    out = Map.get(rows, "opted_out", 0)
    %{total: sub + out, subscribed: sub, opted_out: out}
  end

  def sample_contact(scope, list_id) do
    Repo.one(
      from(c in Contact,
        join: m in "list_members", on: m.contact_id == c.id,
        where: m.list_id == ^list_id and c.status == "subscribed",
        order_by: c.id,
        limit: 1),
      mine(scope)
    )
  end

  def add_to_list(scope, list_id, contact_ids) do
    %ContactList{} = Repo.get!(ContactList, list_id, mine(scope))
    rows = Enum.map(contact_ids, &%{list_id: list_id, contact_id: &1})
    rows |> Enum.chunk_every(400) |> Enum.each(&Repo.insert_all("list_members", &1, on_conflict: :nothing))
    :ok
  end

  # ---- contacts ----

  def get_contact(scope, id), do: Repo.get(Contact, id, mine(scope))
  def get_contact_by_phone(scope, phone), do: Repo.get_by(Contact, [phone: phone], mine(scope))

  def contact_lists(scope, contact_id) do
    Repo.all(from(l in ContactList, join: m in "list_members", on: m.list_id == l.id, where: m.contact_id == ^contact_id, order_by: l.name, select: %{id: l.id, name: l.name}), mine(scope))
  end

  def count_contacts(scope, opts \\ %{}), do: opts |> contacts_query() |> exclude(:order_by) |> Repo.aggregate(:count, mine(scope))

  def contacts(scope, opts \\ %{}) do
    limit = Map.get(opts, :limit, 50)
    offset = Map.get(opts, :offset, 0)
    opts |> contacts_query() |> limit(^limit) |> offset(^offset) |> Repo.all(mine(scope))
  end

  @doc "The next `limit` contacts of a search after the one with id `last`, oldest first, for going through all of them."
  def contacts_after(scope, opts, last, limit) do
    q = opts |> contacts_query() |> exclude(:order_by)
    Repo.all(from(c in q, where: c.id > ^last, order_by: c.id, limit: ^limit), mine(scope))
  end

  @doc "A query for the ids of the contacts a search finds, for use inside another query, which limits it to the account itself."
  def matching_ids(scope, term), do: %{q: term} |> contacts_query() |> exclude(:order_by) |> where([c], c.account_id == ^scope.account_id) |> select([c], c.id)

  defp contacts_query(opts) do
    q = from c in Contact, order_by: [desc: c.id]

    q =
      case Map.get(opts, :list_id) do
        nil -> q
        id -> from c in q, join: m in "list_members", on: m.contact_id == c.id and m.list_id == ^id
      end

    q =
      case Map.get(opts, :status) do
        s when s in ["subscribed", "opted_out"] -> from c in q, where: c.status == ^s
        _ -> q
      end

    case opts |> Map.get(:q, "") |> String.trim() do
      "" ->
        q

      term ->
        like = "%" <> String.replace(term, ~r/[%_\\]/, "") <> "%"
        # Numbers are searched only when the whole term could be part of one, so
        # "Studio 54" does not also match every number with 54 in it.
        # A leading 0 is how the number is dialled at home; it is not stored.
        digits = if term =~ ~r/^[\d\s+().\-]+$/, do: term |> String.replace(~r/\(0\)|\D/, "") |> String.trim_leading("0"), else: ""
        phone_like = if digits == "", do: "\u0000", else: "%" <> digits <> "%"

        from c in q,
          where:
            like(c.first_name, ^like) or like(c.last_name, ^like) or like(c.company, ^like) or like(c.email, ^like) or
              like(c.phone, ^phone_like) or fragment("EXISTS (SELECT 1 FROM json_each(?) WHERE value LIKE ?)", c.tags, ^like) or like(fragment("coalesce(?, '') || ' ' || coalesce(?, '')", c.first_name, c.last_name), ^like)
    end
  end

  def status_counts(scope) do
    rows = Repo.all(from(c in Contact, group_by: c.status, select: {c.status, count()}), mine(scope)) |> Map.new()
    sub = Map.get(rows, "subscribed", 0)
    out = Map.get(rows, "opted_out", 0)
    %{all: sub + out, subscribed: sub, opted_out: out}
  end

  def create_contact(scope, attrs, list_id \\ nil) do
    country = Settings.get(scope, "default_country")

    with {:ok, contact} <- %Contact{account_id: scope.account_id} |> Contact.changeset(attrs, country) |> Repo.insert() do
      if list_id, do: add_to_list(scope, list_id, [contact.id])
      restore_opt_outs(scope, [contact.phone])
      tell({:ok, get_contact(scope, contact.id)})
    end
  end

  @doc """
  Adds a person typed in by hand to a list. Someone who is already a contact
  joins the list as they are, their details untouched: `{:already, contact}`.
  Without a list, a number that is taken is an error like any other.
  """
  def add_person(scope, attrs, list_id) do
    with {:error, cs} when list_id != nil <- create_contact(scope, attrs, list_id),
         {_, [constraint: :unique, constraint_name: _]} <- cs.errors[:phone],
         %Contact{} = contact <- get_contact_by_phone(scope, Ecto.Changeset.get_field(cs, :phone)) do
      add_to_list(scope, list_id, [contact.id])
      {:already, contact}
    else
      {:ok, contact} -> {:ok, contact}
      {:error, cs} -> {:error, cs}
      _ -> create_contact(scope, attrs, list_id)
    end
  end

  @doc """
  Corrects a contact's details and, when `list_ids` is given, which lists
  they are on. The number of someone who opted out cannot be changed: the
  opt-out belongs to it. A new number that opted out in the past still is.
  """
  def update_contact(%Contact{} = contact, attrs, list_ids \\ nil) do
    scope = Scope.of(contact)
    contact = get_contact(scope, contact.id) || contact
    changeset = Contact.changeset(contact, attrs, Settings.get(scope, "default_country"))
    moved? = Ecto.Changeset.changed?(changeset, :phone)

    changeset =
      if moved? and contact.status == "opted_out",
        do: Ecto.Changeset.add_error(changeset, :phone, "cannot be changed, because they opted out with it"),
        else: changeset

    result =
      Repo.transaction(fn ->
        with {:ok, updated} <- Repo.update(changeset, stale_error_field: :phone, stale_error_message: "belongs to a contact who was just deleted") do
          if moved?, do: restore_opt_outs(scope, [updated.phone])
          if list_ids, do: set_lists(scope, updated.id, list_ids)
          # Messages held for the old time zone's morning are looked at again.
          if updated.timezone != contact.timezone, do: Volley.Campaigns.recheck_hours(scope, updated.id)
          get_contact(scope, updated.id)
        else
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    if match?({:ok, _}, result), do: Events.broadcast(scope, "audience", :audience_changed)
    result
  end

  defp set_lists(scope, contact_id, list_ids) do
    Repo.delete_all(from m in "list_members", where: m.contact_id == ^contact_id and m.list_id not in ^list_ids)
    known = Repo.all(from(l in ContactList, where: l.id in ^list_ids, select: l.id), mine(scope))
    Repo.insert_all("list_members", Enum.map(known, &%{list_id: &1, contact_id: contact_id}), on_conflict: :nothing)
  end

  @doc """
  Deletes a contact. If they had opted out, their number is kept on the
  do-not-text list, so adding or importing it again cannot resubscribe them.
  """
  def delete_contact(scope, id) do
    Repo.transaction(fn ->
      case get_contact(scope, id) do
        %Contact{status: "opted_out"} = c ->
          Repo.insert_all(Suppression, [%{account_id: c.account_id, phone: c.phone, opted_out_at: c.opted_out_at || DateTime.utc_now(:second), source: c.opt_out_source}], on_conflict: :nothing)

        _ ->
          :ok
      end

      Repo.delete_all(from(c in Contact, where: c.id == ^id), mine(scope))
    end)

    Events.broadcast(scope, "audience", :audience_changed)
    Events.broadcast(scope, "nav", :unread_changed)
    :ok
  end

  @doc "How many deleted numbers are still on the do-not-text list."
  def suppressed_count(scope), do: Repo.aggregate(Suppression, :count, mine(scope))

  @doc """
  Marks contacts just created with any of `phones` as opted out again if the
  number opted out before its contact was deleted. The opt-out then lives on
  the contact, with its original date and source, and only START undoes it.
  """
  def restore_opt_outs(scope, phones) do
    phones
    |> Enum.chunk_every(500)
    |> Enum.flat_map(&Repo.all(from(s in Suppression, where: s.phone in ^&1), mine(scope)))
    |> Enum.each(fn s ->
      {n, _} = Repo.update_all(from(c in Contact, where: c.phone == ^s.phone), [set: [status: "opted_out", opted_out_at: s.opted_out_at, opt_out_source: s.source]], mine(scope))
      if n > 0, do: Repo.delete_all(from(x in Suppression, where: x.phone == ^s.phone), mine(scope))
    end)

    :ok
  end

  @doc "Marks a contact as opted out. Nothing is sent to them again until they opt back in."
  def opt_out(%Contact{} = contact, source) do
    now = DateTime.utc_now(:second)
    {n, _} = Repo.update_all(from(c in Contact, where: c.id == ^contact.id and c.status != "opted_out"), [set: [status: "opted_out", opted_out_at: now, opt_out_source: source, updated_at: now]], mine(contact))
    if n > 0, do: Events.broadcast(contact, "audience", :audience_changed)
    n > 0
  end

  def opt_in(%Contact{} = contact) do
    now = DateTime.utc_now(:second)
    {n, _} = Repo.update_all(from(c in Contact, where: c.id == ^contact.id and c.status == "opted_out"), [set: [status: "subscribed", opted_out_at: nil, opt_out_source: nil, updated_at: now]], mine(contact))
    if n > 0, do: Events.broadcast(contact, "audience", :audience_changed)
    n > 0
  end

  # ---- import ----

  @doc """
  Reads numbered rows (from `read_csv/1`) against a column mapping (`%{phone: 0, first_name: 1, ...}`) and
  sorts them into what would happen, without writing anything.

  Returns counts and the rows themselves: `new`, `existing` (already a
  contact; added to the list and blanks filled in, never overwritten),
  `duplicate` (the same number earlier in this file) and `invalid`.
  `lost_zones` lists time zones that could not be made out; those people get
  the workspace's. `suppressed` counts the new ones who opted out before their contact was
  deleted: they are imported, and stay opted out.

  A person the file marks as opted out (its `:opt_out` column, or everyone
  with the option `:all_opted_out`) is opted out here too, new or not, even if
  only one of several rows with their number says so. `marked_out` counts them.
  """
  def plan_import(scope, rows, mapping, opts \\ []) do
    country = opts[:country] || Settings.get(scope, "default_country")
    out? = fn row -> opts[:all_opted_out] == true or opted_out_cell?(mapping[:opt_out] && Enum.at(row, mapping[:opt_out])) end
    phone_col = Map.fetch!(mapping, :phone)

    {entries, _seen} =
      rows
      |> Enum.map_reduce(MapSet.new(), fn {line, row}, seen ->
        raw = Enum.at(row, phone_col) || ""

        case Phone.normalize(raw, country) do
          {:ok, phone} ->
            if MapSet.member?(seen, phone) do
              {%{line: line, kind: :duplicate, phone: phone, raw: raw, why: "same number as an earlier row", out: out?.(row)}, seen}
            else
              {%{line: line, kind: :new, phone: phone, raw: raw, attrs: attrs(row, mapping), lost_zone: lost_zone(row, mapping), out: out?.(row)}, MapSet.put(seen, phone)}
            end

          {:error, why} ->
            {%{line: line, kind: :invalid, phone: nil, raw: raw, why: why}, seen}
        end
      end)

    phones = for %{kind: :new, phone: p} <- entries, do: p
    known = phones |> Enum.chunk_every(500) |> Enum.flat_map(&Repo.all(from(c in Contact, where: c.phone in ^&1, select: {c.phone, c.status}), mine(scope))) |> Map.new()

    suppressed = phones |> Enum.chunk_every(500) |> Enum.flat_map(&Repo.all(from(s in Suppression, where: s.phone in ^&1, select: s.phone), mine(scope))) |> MapSet.new()

    entries =
      Enum.map(entries, fn
        %{kind: :new, phone: p} = e when is_map_key(known, p) -> %{e | kind: :existing} |> Map.put(:opted_out, known[p] == "opted_out")
        %{kind: :new, phone: p} = e -> Map.put(e, :suppressed, MapSet.member?(suppressed, p))
        e -> e
      end)

    counts = Enum.frequencies_by(entries, & &1.kind)

    %{
      entries: entries,
      new: Map.get(counts, :new, 0),
      existing: Map.get(counts, :existing, 0),
      duplicate: Map.get(counts, :duplicate, 0),
      invalid: Map.get(counts, :invalid, 0),
      opted_out: Enum.count(entries, &Map.get(&1, :opted_out, false)),
      suppressed: Enum.count(entries, &Map.get(&1, :suppressed, false)),
      marked_out: for(%{out: true, phone: p} <- entries, uniq: true, do: p) |> length(),
      lost_zones: for(%{lost_zone: z} when z != nil <- entries, do: z)
    }
  end

  # "Opted out", "Unsubscribed", "STOP", a yes in a column about opting out,
  # or the date it happened, and "Not subscribed". "Subscribed", "No", "0" and an empty cell are not.
  defp opted_out_cell?(cell) when is_binary(cell) do
    text = cell |> String.trim() |> String.downcase()
    never? = text =~ ~r/^(not|no longer|un)[ _-]?subscribed$|^not opted[ _-]?in$/

    never? or
      (text =~ ~r/^(yes|y|true|1|x|✓|stop(ped)?|blocked|dnc|revoked|withdrawn)$|opt(ed)?[ _-]?out|unsubscribed|do[ _-]?not|\b(19|20)\d\d\b/u and not (text =~ ~r/^not? /)) or
      # the day it happened, with a short year or a month by name: 5/12/24, 12-May-24
      text =~ ~r"^\d{1,2}([/.\- ])(\d{1,2}|[a-z]{3,9})\1\d{2}\b"
  end

  defp opted_out_cell?(_), do: false

  # What the time zone column says, when it says something nobody can make out.
  defp lost_zone(row, mapping) do
    with i when is_integer(i) <- mapping[:timezone], text when text not in [nil, ""] <- Enum.at(row, i), :error <- Volley.QuietHours.parse_zone(text), do: text, else: (_ -> nil)
  end

  defp attrs(row, mapping) do
    get = fn key -> with i when is_integer(i) <- Map.get(mapping, key), v when is_binary(v) and v != "" <- Enum.at(row, i), do: String.slice(v, 0, 200), else: (_ -> nil) end

    {first, last} = if get.(:first_name) || get.(:last_name), do: {get.(:first_name), get.(:last_name)}, else: split_name(get.(:full_name))
    zone = with z when is_binary(z) <- get.(:timezone), {:ok, name} <- Volley.QuietHours.parse_zone(z), do: name, else: (_ -> nil)

    %{
      first_name: first,
      last_name: last,
      email: get.(:email),
      company: get.(:company),
      timezone: zone,
      tags: (get.(:tags) || "") |> String.split(~r/[,;|]/, trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()
    }
  end

  # "Dr. Amara Okafor" and "Okafor, Amara" both greet Amara, where the whole
  # name in the first name's place would read "Hi Amara Okafor".
  defp split_name(nil), do: {nil, nil}

  defp split_name(name) do
    some = fn text -> if String.trim(text) != "", do: String.trim(text) end

    case String.split(name, ",", parts: 2) do
      [last, first] ->
        if some.(first), do: {some.(first), some.(last)}, else: split_name(last)

      [name] ->
        case name |> String.replace(~r/^\s*(mr|mrs|ms|miss|mx|dr|prof)\b\.?\s+/i, "") |> String.split(~r/\s+/, trim: true) do
          [] -> {nil, nil}
          [only] -> {only, nil}
          [first | rest] -> {first, Enum.join(rest, " ")}
        end
    end
  end

  @doc "Carries out a plan from `plan_import/3`, adding everyone valid to `list_id` if given."
  def run_import(scope, plan, list_id \\ nil) do
    now = DateTime.utc_now(:second)

    Repo.transaction(fn ->
      new = for %{kind: :new} = e <- plan.entries, do: Map.merge(e.attrs, %{account_id: scope.account_id, phone: e.phone, status: "subscribed", fields: %{}, unread: 0, inserted_at: now, updated_at: now})
      new |> Enum.chunk_every(300) |> Enum.each(&Repo.insert_all(Contact, &1, on_conflict: :nothing, conflict_target: [:account_id, :phone]))
      restore_opt_outs(scope, for(%{kind: :new, suppressed: true} = e <- plan.entries, do: e.phone))

      for phones <- for(%{out: true, phone: p} <- plan.entries, uniq: true, do: p) |> Enum.chunk_every(500) do
        Repo.update_all(from(c in Contact, where: c.phone in ^phones and c.status != "opted_out"), [set: [status: "opted_out", opted_out_at: now, opt_out_source: "import", updated_at: now]], mine(scope))
      end

      fill_blanks(scope, for(%{kind: :existing} = e <- plan.entries, do: e))
      add_tags(scope, for(%{kind: :existing, attrs: %{tags: [_ | _] = tags}} = e <- plan.entries, into: %{}, do: {e.phone, tags}))

      if list_id do
        phones = for %{kind: k, phone: p} <- plan.entries, k in [:new, :existing], do: p
        ids = phones |> Enum.chunk_every(500) |> Enum.flat_map(&Repo.all(from(c in Contact, where: c.phone in ^&1, select: c.id), mine(scope)))
        add_to_list(scope, list_id, ids)
      end

      :ok
    end)

    Events.broadcast(scope, "audience", :audience_changed)
    %{added: plan.new, updated: plan.existing, skipped: plan.duplicate + plan.invalid}
  end

  @fillable [:first_name, :last_name, :email, :company, :timezone]

  # What the file knows and the contact does not. Most people in a file that is
  # imported again have nothing to fill in, and are not written to.
  defp fill_blanks(scope, entries) do
    for chunk <- Enum.chunk_every(entries, 500),
        by_phone = Map.new(chunk, &{&1.phone, &1.attrs}),
        contact <- Repo.all(from(c in Contact, where: c.phone in ^Map.keys(by_phone), select: map(c, ^[:id, :phone | @fillable])), mine(scope)),
        set = for(f <- @fillable, contact[f] in [nil, ""], v = by_phone[contact.phone][f], do: {f, v}),
        set != [] do
      Repo.update_all(from(c in Contact, where: c.id == ^contact.id), [set: set], mine(scope))
    end
  end

  # Tags add up: a contact keeps the ones they have and gains the file's.
  defp add_tags(scope, by_phone) do
    for phones <- by_phone |> Map.keys() |> Enum.chunk_every(500),
        {id, phone, have} <- Repo.all(from(c in Contact, where: c.phone in ^phones, select: {c.id, c.phone, c.tags}), mine(scope)),
        both = Enum.uniq(have ++ by_phone[phone]),
        both != have do
      Repo.update_all(from(c in Contact, where: c.id == ^id), [set: [tags: both]], mine(scope))
    end
  end

  @max_rows 200_000

  @doc """
  Parses CSV text into headers and rows, each row with its number in the
  file: `{2, ["Amara", …]}`. A file that starts straight in with a person,
  which a phone number in its first row gives away, has blank headers.
  """
  def read_csv(scope, data) do
    with {:ok, rows} <- Csv.parse_numbered(data) do
      case rows do
        [] ->
          {:error, "the file is empty"}

        rows when length(rows) > @max_rows + 1 ->
          {:error, "the file has #{length(rows) - 1} rows; the limit is 200,000"}

        [{_, first} | rest] ->
          country = Settings.get(scope, "default_country")

          cond do
            Enum.any?(first, &phone?(&1, country)) -> {:ok, Enum.map(first, fn _ -> "" end), rows}
            rest == [] -> {:error, "the file has a header row but no contacts under it"}
            true -> {:ok, first, rest}
          end
      end
    end
  end

  @doc """
  Which column holds what: from the headers where they say, and for the phone
  number otherwise the column whose values mostly are phone numbers. A header
  that says "phone" over something else ("Phone 1 - Label", a count of phones)
  gives way to a column that does hold them.
  """
  def guess_mapping(scope, headers, rows) do
    mapping = Csv.guess_mapping(headers)
    country = Settings.get(scope, "default_country")
    sample = rows |> Enum.take(20) |> Enum.map(&elem(&1, 1))
    phones = fn i -> Enum.count(sample, &phone?(Enum.at(&1, i), country)) end
    named = mapping[:phone]

    if named && phones.(named) > 0 do
      mapping
    else
      free = Enum.to_list(0..(length(headers) - 1)//1) -- Map.values(mapping)
      # Of columns that do equally well, one whose header says "phone" is surer.
      best = Enum.max_by(free, &{phones.(&1), Enum.at(headers, &1) =~ ~r/phone|mobile|cell/i}, fn -> nil end)
      if best != nil and phones.(best) * 2 > length(sample), do: Map.put(mapping, :phone, best), else: mapping
    end
  end

  defp phone?(value, country), do: match?({:ok, _}, Phone.normalize(value, country))
end
