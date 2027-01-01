defmodule Volley.Messaging do
  @moduledoc """
  Single messages: handing one to the carrier, recording what became of it,
  and taking in replies, including the keywords that unsubscribe people.
  """
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.{Repo, Campaigns, Campaign, Message, Contact, Carrier, Audience, Settings, Keywords, Segments, Phone, Events}
  alias Volley.Accounts.Scope

  @max_attempts 4

  def max_attempts, do: @max_attempts

  @doc """
  Hands a message already marked `sending` to the carrier and records the
  answer. A busy carrier puts a campaign message back in the queue with a
  growing delay; after #{@max_attempts} tries it is marked failed.
  """
  def dispatch(%Message{} = m, phone, price_micros) do
    case hand_over(m, %{to: phone, body: m.body, ref: m.id, kind: m.kind}) do
      {:ok, carrier_id} ->
        now = now()

        # Both or neither: one that stopped in between would look sent and in the carrier's hands at once.
        Repo.transaction(fn ->
          Repo.update_all(from(x in Message, where: x.id == ^m.id), [set: [carrier_id: carrier_id, sent_at: now, cost_micros: m.segments * price_micros, updated_at: now]], mine(m))
          # A receipt can be quicker than this. If it said the message failed, its reason stays.
          Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "sending"), [set: [status: "sent", error: nil]], mine(m))
        end)

        changed(m)
        :sent

      {:error, :transient, reason} when m.attempts < @max_attempts ->
        wait = backoff_seconds(m.attempts)
        put_back(m, error: reason, not_before: DateTime.add(now(), wait))
        {:retry, wait}

      # Nothing is wrong with this message, and everyone else on the list would
      # be refused the same way: the campaign waits for someone to put it right.
      {:error, :account, reason} when m.kind == "campaign" ->
        Campaigns.halt(Scope.of(m), m.campaign_id, "#{Carrier.label(m)} refused the account: #{reason}")
        put_back(m, attempts: max(m.attempts - 1, 0))
        {:halted, reason}

      {:error, :account, reason} ->
        fail(m, reason)

      {:error, :transient, reason} ->
        fail(m, "Gave up after #{@max_attempts} tries. Last answer: #{reason}")

      {:error, :permanent, reason} ->
        fail(m, reason)

      {:error, :opted_out, reason} ->
        carrier_opt_out(m.id)
        fail(m, reason)
    end
  end

  defp put_back(m, set) do
    Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "sending"), [set: [status: "queued", updated_at: now()] ++ set], mine(m))
    # The campaign may have been cancelled while the carrier was making up
    # its mind; its queue has already been cleared, so this one is too.
    cancelled = from c in Campaign, where: c.status == "cancelled", select: c.id
    Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "queued" and x.campaign_id in subquery(cancelled)), [set: [status: "cancelled", error: nil, not_before: nil]], mine(m))
    changed(m)
  end

  @doc """
  The carrier refused a message because its own records say the person opted
  out, so Volley's should say so too: they are opted out here as well.
  """
  def carrier_opt_out(ref) do
    if scope = scope_of(ref) do
      contact = Repo.one(from(c in Contact, join: m in Message, on: m.contact_id == c.id, where: m.id == ^ref), mine(scope))
      if contact, do: Audience.opt_out(contact, "carrier")
    end

    :ok
  end

  @doc """
  The account a message of ours belongs to, as it was stored, or nil. For a
  carrier's answer about the message, which arrives with nobody signed in.
  """
  def scope_of(ref) do
    account_id = Repo.one(from(m in Message, where: m.id == ^ref, select: m.account_id), account_id: :any)
    account_id && Scope.for_id(account_id)
  end

  def backoff_seconds(attempt), do: min(60, Integer.pow(2, attempt))

  # An adapter that crashes must not leave the message marked `sending` for
  # ever, which would also keep its campaign from finishing. It is not tried
  # again, because the crash may have come after the carrier took it.
  defp hand_over(m, message) do
    Carrier.send_sms(m, message)
  rescue
    error -> {:error, :permanent, "The carrier connection broke, so this may or may not have been sent: #{Exception.message(error)}"}
  catch
    kind, reason -> {:error, :permanent, "The carrier connection broke, so this may or may not have been sent: #{inspect({kind, reason})}"}
  end

  defp fail(m, reason) do
    Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "sending"), [set: [status: "failed", error: String.slice(reason, 0, 250), updated_at: now()]], mine(m))
    changed(m)
    :failed
  end

  @doc "A delivery receipt from the carrier. `ref` is the message id."
  def record_status(ref, status, reason) when status in ["delivered", "failed"] do
    if scope = scope_of(ref), do: record_status(scope, ref, status, reason), else: :ignored
  end

  defp record_status(scope, ref, status, reason) do
    now = now()
    set = if status == "delivered", do: [status: "delivered", error: nil, delivered_at: now, updated_at: now], else: [status: "failed", error: reason || "The carrier could not deliver it", updated_at: now]

    # A receipt never overturns a final state, and can arrive before our own "sent".
    case Repo.update_all(from(x in Message, where: x.id == ^ref and x.status in ["sending", "sent"], select: x), [set: set], mine(scope)) do
      {1, [m]} -> changed(m); :ok
      _ -> if status == "delivered", do: found_delivered(scope, ref, now), else: :ignored
    end
  end

  # A message marked failed because nobody knew whether it had gone (a restart,
  # a lost connection) never got a `sent_at`. A delivery receipt settles it.
  defp found_delivered(scope, ref, now) do
    q = from x in Message, where: x.id == ^ref and x.status == "failed" and is_nil(x.sent_at), select: x

    case Repo.update_all(q, [set: [status: "delivered", error: nil, sent_at: now, delivered_at: now, updated_at: now]], mine(scope)) do
      {1, [m]} ->
        Repo.update_all(from(x in Message, where: x.id == ^m.id), [set: [cost_micros: m.segments * Settings.price_micros(scope)]], mine(scope))
        changed(m)
        :ok

      _ ->
        :ignored
    end
  end

  @doc """
  A text from a person to one account. Unknown senders become contacts. STOP and its
  relatives unsubscribe, START resubscribes, HELP gets the help text; each of
  those is answered automatically, START only for someone who had opted out.

  Options: `:id` is the carrier's own id for the text. Carriers deliver a
  reply again when they are not sure it arrived the first time; one already
  taken in is returned as it is and nothing happens twice. `:media` is how
  many pictures or files came with it; the conversation mentions them.
  """
  def receive_inbound(scope, from, body, opts \\ []) when is_binary(body) do
    settings = Settings.all(scope)

    case Phone.normalize(from, settings["default_country"]) do
      {:ok, phone} ->
        # All or nothing: a STOP stored without its opt-out would look taken in
        # when the carrier delivers it again, and the opt-out would be lost.
        {:ok, {inbound, after_commit}} =
          Repo.transaction(fn ->
            known = opts[:id] && Repo.one(from(m in Message, where: m.carrier_id == ^opts[:id] and m.kind == "inbound", limit: 1), mine(scope))
            if known, do: {known, fn -> :ok end}, else: take_in(scope, phone, body, settings, opts)
          end)

        after_commit.()
        {:ok, inbound}

      {:error, why} ->
        {:error, "sender #{inspect(from)} is not a phone number (#{why})"}
    end
  end

  # A picture on its own has no text, and would show as an empty bubble.
  defp with_media(body, n) when n in [nil, 0], do: body
  defp with_media(body, n), do: String.trim("#{body}\n[#{if n == 1, do: "1 picture or file", else: "#{n} pictures or files"} attached, not shown here]")

  @doc "What the person wrote, without the note about pictures added to a stored reply."
  def words(body), do: String.replace(body, ~r/\n?\[[\w ]+ attached, not shown here\]\z/, "")

  # Returns the stored reply, and what to do once it is safely stored: answer a keyword and tell the open pages.
  defp take_in(scope, phone, body, settings, opts) do
    contact = find_or_create(scope, phone)
    now = now()
    body = String.slice(body, 0, 1600)

    source =
      Repo.one(
        from(m in Message,
          where: m.contact_id == ^contact.id and m.kind == "campaign" and m.status in ["sent", "delivered"] and m.sent_at > ^DateTime.add(now, -7, :day),
          order_by: [desc: m.id],
          limit: 1),
        mine(scope)
      )

    inbound =
      Repo.insert!(%Message{account_id: scope.account_id, contact_id: contact.id, campaign_id: source && source.campaign_id, direction: "inbound", kind: "inbound", body: with_media(body, opts[:media]), segments: Segments.count(body).segments, status: "received", carrier_id: opts[:id]})

    keyword = Keywords.classify(body)

    # An opt-out is counted as one, not as a reply as well: a campaign that
    # drives people away should not look like one that gets them talking.
    if source && is_nil(source.replied_at) && keyword != :stop, do: Repo.update_all(from(m in Message, where: m.id == ^source.id), [set: [replied_at: now]], mine(scope))
    Repo.update_all(from(c in Contact, where: c.id == ^contact.id), [set: [last_inbound_at: now], inc: [unread: 1]], mine(scope))

    answer =
      case keyword do
        # Confirmed once: someone already opted out who says STOP again is sent nothing more.
        :stop -> Audience.opt_out(contact, if(source, do: "campaign:#{source.campaign_id}", else: "keyword")) && "stop_reply"
        # Answered only when it changed something. "Yes" from someone who never
        # opted out is an answer to the campaign, not a request to rejoin.
        :start -> Audience.opt_in(contact) && "start_reply"
        :help -> "help_reply"
        :none -> nil
      end

    {inbound,
     fn ->
       if answer, do: auto_reply(contact, settings[answer], settings)
       Events.broadcast(scope, "inbox", {:inbound, contact.id})
       Events.broadcast(scope, "nav", :unread_changed)
       if source, do: changed(source)
     end}
  end

  defp find_or_create(scope, phone) do
    case Audience.get_contact_by_phone(scope, phone) do
      nil ->
        Repo.insert!(%Contact{account_id: scope.account_id, phone: phone}, on_conflict: :nothing, conflict_target: [:account_id, :phone])
        # Someone who opted out and was then deleted is still opted out when they write again.
        Audience.restore_opt_outs(scope, [phone])
        Audience.get_contact_by_phone(scope, phone)

      contact ->
        contact
    end
  end

  # The one message the law lets you send someone who has just opted out: the confirmation.
  defp auto_reply(contact, text, settings), do: send_direct(contact, text, "auto", settings)

  @doc "A reply typed by a person in the inbox. Refused for anyone who has opted out."
  def send_reply(%Contact{} = contact, body) do
    body = String.trim(body)
    scope = Scope.of(contact)
    fresh = Audience.get_contact(scope, contact.id)

    cond do
      fresh == nil -> {:error, "This contact no longer exists."}
      fresh.status == "opted_out" -> {:error, "This person has opted out, so nothing can be sent to them."}
      body == "" -> {:error, "Write a message first."}
      Segments.count(body).segments > 10 -> {:error, "That message is too long to send as a text."}
      just_sent?(fresh, body) -> {:error, "You sent them exactly that a moment ago. Change it, or wait a few seconds to send it again."}
      true -> {:ok, send_direct(fresh, body, "reply", Settings.all(scope))}
    end
  end

  # A double click, or the same reply open in two windows. A failed one may be sent again at once.
  defp just_sent?(contact, body) do
    since = DateTime.add(now(), -10)
    Repo.exists?(from(m in Message, where: m.contact_id == ^contact.id and m.kind == "reply" and m.body == ^body and m.status != "failed" and m.inserted_at > ^since), mine(contact))
  end

  defp send_direct(contact, body, kind, settings) do
    m = Repo.insert!(%Message{account_id: contact.account_id, contact_id: contact.id, direction: "outbound", kind: kind, body: body, segments: Segments.count(body).segments, status: "sending", attempts: 1})
    price = Settings.price_micros(settings)
    Task.Supervisor.start_child(Volley.TaskSupervisor, fn -> direct_loop(m, contact.phone, price) end)
    Events.broadcast(contact, "inbox", {:outbound, contact.id})
    m
  end

  defp direct_loop(m, phone, price) do
    case dispatch(m, phone, price) do
      {:retry, wait} ->
        Process.sleep(wait * direct_retry_unit())
        if claim_retry(m), do: direct_loop(%{m | attempts: m.attempts + 1}, phone, price)

      _ ->
        :ok
    end
  end

  # Things may have changed during the wait: nothing goes to someone who has
  # opted out since (the confirmation of that opt-out aside), and a contact
  # deleted meanwhile has taken the message with them.
  defp claim_retry(m) do
    contact = Audience.get_contact(Scope.of(m), m.contact_id)

    if contact && contact.status == "opted_out" && m.kind == "reply" do
      Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "queued"), [set: [status: "failed", error: "Not sent: they opted out while this was waiting to go", updated_at: now()]], mine(m))
      changed(m)
      false
    else
      {n, _} = Repo.update_all(from(x in Message, where: x.id == ^m.id and x.status == "queued"), [set: [status: "sending", updated_at: now()], inc: [attempts: 1]], mine(m))
      n == 1
    end
  end

  defp direct_retry_unit, do: Application.get_env(:volley, :direct_retry_unit_ms, 1000)

  # ---- inbox ----

  def conversations(scope, opts \\ %{}) do
    q =
      from c in Contact,
        where: not is_nil(c.last_inbound_at),
        order_by: [desc: c.last_inbound_at, desc: c.id],
        limit: ^Map.get(opts, :limit, 60),
        select: %{contact: c, last: fragment("(SELECT body FROM messages m WHERE m.contact_id = ? AND (m.status NOT IN ('queued','skipped','cancelled') OR (m.status = 'queued' AND m.kind <> 'campaign')) ORDER BY m.id DESC LIMIT 1)", c.id),
          last_direction: fragment("(SELECT direction FROM messages m WHERE m.contact_id = ? AND (m.status NOT IN ('queued','skipped','cancelled') OR (m.status = 'queued' AND m.kind <> 'campaign')) ORDER BY m.id DESC LIMIT 1)", c.id)}

    q = if Map.get(opts, :unread), do: from(c in q, where: c.unread > 0), else: q
    q |> matching(scope, opts |> Map.get(:q, "") |> String.trim()) |> Repo.all(mine(scope))
  end

  defp matching(q, _scope, ""), do: q

  # By who they are, or by anything they or the workspace said to each other.
  defp matching(q, scope, term) do
    people = Audience.matching_ids(scope, term)
    like = "%" <> String.replace(term, ~r/[%_\\]/, "") <> "%"
    said = from m in Message, where: m.account_id == ^scope.account_id and m.kind != "campaign" and like(m.body, ^like), select: m.contact_id
    from c in q, where: c.id in subquery(people) or c.id in subquery(said)
  end

  def unread_count(scope), do: Repo.one(from(c in Contact, where: c.unread > 0, select: count()), mine(scope))

  @doc "Everything said to and by one person. Campaign messages still in the queue are left out; a reply waiting to be tried again is not."
  def thread(scope, contact_id) do
    Repo.all(from(m in Message, where: m.contact_id == ^contact_id and (m.status not in ["queued", "skipped", "cancelled"] or (m.status == "queued" and m.kind != "campaign")), order_by: [asc: m.id], preload: [:campaign]), mine(scope))
  end

  def mark_read(scope, contact_id) do
    {n, _} = Repo.update_all(from(c in Contact, where: c.id == ^contact_id and c.unread > 0), [set: [unread: 0]], mine(scope))
    if n > 0, do: Events.broadcast(scope, "nav", :unread_changed)
    :ok
  end

  defp changed(%{campaign_id: nil, contact_id: contact_id} = m), do: Events.broadcast(m, "inbox", {:status, contact_id})
  defp changed(%{campaign_id: id} = m), do: Events.broadcast(m, "campaigns", {:progress, id})

  defp now, do: DateTime.utc_now(:second)
end
