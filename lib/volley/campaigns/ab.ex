defmodule Volley.Campaigns.AB do
  @moduledoc """
  Running an A/B test inside a campaign.

  At launch a random part of the list is split into two test groups, one per
  variant; everyone else is queued but held back. The campaign's own process
  sends the test groups like any other messages, so pace, sending hours and
  opt-outs apply unchanged. When the last test message has gone the wait
  begins; when it ends the replies are compared and the held messages are
  rewritten with the chosen variant and released.

  Every step is a field on the campaign row (`ab_phase`, `ab_decide_at`), so
  a restart in the middle of a test picks up exactly where it stopped.
  """
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.Accounts.Scope
  alias Volley.{Repo, Campaign, Message, Contact, ABTest, Template, Segments, Keywords, Messaging, Campaigns}

  @open ["testing", "waiting", "undecided"]

  @doc "Whether the campaign is still in its test, with the rest of the list held back."
  def open?(%Campaign{ab_test: true, ab_phase: phase}), do: phase in @open
  def open?(_), do: false

  @doc "Which contacts get which variant: a random `percent` of the eligible ids, half each."
  def assign(eligible_ids, percent) do
    {each, _rest} = ABTest.group_sizes(length(eligible_ids), percent)
    {a, others} = eligible_ids |> Enum.shuffle() |> Enum.split(each)
    Map.merge(Map.new(a, &{&1, "a"}), Map.new(Enum.take(others, each), &{&1, "b"}))
  end

  @doc "Marks a launched campaign as testing. Does nothing to one whose test has already begun."
  def begin(%Campaign{ab_test: true, id: id} = c) do
    Repo.update_all(from(x in Campaign, where: x.id == ^id and is_nil(x.ab_phase)), [set: [ab_phase: "testing"]], mine(c))
    :ok
  end

  def begin(_), do: :ok

  @doc """
  Moves the test on if it is time: from sending the test groups to waiting
  for replies, and from waiting to a decision. Called by the campaign's
  process on every tick. Returns the campaign as it now stands.
  """
  def advance(%Campaign{ab_test: true, ab_phase: "testing"} = c) do
    if Repo.exists?(from(m in Message, where: m.campaign_id == ^c.id and m.ab_sample and m.status in ["queued", "sending"]), mine(c)) do
      c
    else
      at = DateTime.add(now(), c.ab_wait_minutes * 60)
      Repo.update_all(from(x in Campaign, where: x.id == ^c.id and x.ab_phase == "testing"), [set: [ab_phase: "waiting", ab_decide_at: at]], mine(c))
      Campaigns.announce(c)
      Repo.get(Campaign, c.id, mine(c))
    end
  end

  def advance(%Campaign{ab_test: true, ab_phase: "waiting", ab_decide_at: at} = c) do
    if DateTime.compare(now(), at) == :lt, do: c, else: decide(c)
  end

  def advance(c), do: c

  @doc """
  Compares the two test groups and acts on it: a clear winner goes to
  everyone else; without one, variant A does, or the campaign waits for a
  person, whichever the campaign was set to.
  """
  def decide(%Campaign{ab_test: true, ab_phase: "waiting"} = c) do
    figures = figures(Scope.of(c), c.id)
    result = ABTest.verdict(figures["a"], figures["b"])

    cond do
      result["outcome"] == "winner" ->
        roll_out(c, result["winner"], Map.put(result, "picked_by", "rule"), ["waiting"])

      c.ab_fallback == "ask" ->
        Repo.update_all(from(x in Campaign, where: x.id == ^c.id and x.ab_phase == "waiting"), [set: [ab_phase: "undecided", ab_result: result, ab_decided_at: now()]], mine(c))

      true ->
        roll_out(c, "a", Map.put(result, "picked_by", "fallback"), ["waiting"])
    end

    Campaigns.announce(c)
    Repo.get(Campaign, c.id, mine(c))
  end

  @doc "A person picks the variant for everyone else: early, while replies are still awaited, or when asked after an unclear test."
  def choose(%Campaign{ab_test: true, ab_phase: phase, status: status} = c, variant) when variant in ["a", "b"] and phase in ["waiting", "undecided"] and status in ["running", "paused"] do
    result =
      if phase == "undecided" do
        Map.put(c.ab_result || %{}, "picked_by", "person")
      else
        figures = figures(Scope.of(c), c.id)
        %{"a" => figures["a"], "b" => figures["b"], "outcome" => "early", "winner" => nil, "p" => nil, "picked_by" => "person"}
      end

    case roll_out(c, variant, result, [phase]) do
      :ok ->
        Campaigns.announce(c)
        {:ok, Campaigns.get(Scope.of(c), c.id)}

      :stale ->
        {:error, "The test was decided a moment ago."}
    end
  end

  def choose(%Campaign{ab_test: true, ab_phase: "testing"}, _), do: {:error, "The test messages are still going out."}
  def choose(_, _), do: {:error, "This campaign has no test waiting for a choice."}

  # The phase changes and the held messages are rewritten in one transaction,
  # so a crash leaves either the whole test still open or the whole list released.
  defp roll_out(c, variant, result, from_phases) do
    render = c |> Campaign.variant_body(variant) |> Template.renderer()
    now = now()

    {:ok, outcome} =
      Repo.transaction(fn ->
        case Repo.update_all(from(x in Campaign, where: x.id == ^c.id and x.ab_phase in ^from_phases), [set: [ab_phase: "decided", ab_winner: variant, ab_result: result, ab_decided_at: now]], mine(c)) do
          {1, _} ->
            held = Repo.all(from(m in Message, where: m.campaign_id == ^c.id and m.kind == "campaign" and not m.ab_sample and m.status == "queued", join: p in Contact, on: p.id == m.contact_id, select: {m.id, p}), mine(c))

            held
            |> Enum.group_by(fn {_id, contact} -> render.(Template.values(contact)) end, &elem(&1, 0))
            |> Enum.each(fn {body, ids} ->
              set =
                if body == "",
                  do: [status: "skipped", error: "The message was empty for this contact", variant: variant, updated_at: now],
                  else: [body: body, segments: Segments.count(body).segments, variant: variant]

              ids |> Enum.chunk_every(400) |> Enum.each(&Repo.update_all(from(m in Message, where: m.id in ^&1 and m.status == "queued"), [set: set], mine(c)))
            end)

            :ok

          _ ->
            :stale
        end
      end)

    outcome
  end

  @doc """
  Each variant's test-group numbers, by `"a"` and `"b"`: how many are in the
  group, still queued, sent, delivered, failed, replied (with anything but an
  opt-out), opted out, and `"base"`, the messages that went out and did not fail.
  """
  def figures(scope, id) do
    by_status =
      Repo.all(from(m in Message, where: m.campaign_id == ^id and m.kind == "campaign" and m.ab_sample, group_by: [m.variant, m.status], select: {m.variant, m.status, count()}), mine(scope))
      |> Enum.reduce(%{}, fn {v, status, n}, acc -> Map.update(acc, v, %{status => n}, &Map.put(&1, status, n)) end)

    # Several texts from one person count once, and a person counts as a reply
    # when at least one of them was something other than a request to stop.
    replied =
      Repo.all(
        from(i in Message,
          join: m in Message, on: m.campaign_id == i.campaign_id and m.contact_id == i.contact_id and m.kind == "campaign" and m.ab_sample,
          where: i.campaign_id == ^id and i.kind == "inbound",
          select: {m.variant, i.contact_id, i.body}),
        mine(scope)
      )
      |> Enum.reject(fn {_, _, body} -> Keywords.classify(Messaging.words(body)) == :stop end)
      |> Enum.uniq_by(fn {_, contact_id, _} -> contact_id end)
      |> Enum.frequencies_by(&elem(&1, 0))

    opted =
      Repo.all(
        from(c in Contact,
          join: m in Message, on: m.contact_id == c.id and m.campaign_id == ^id and m.kind == "campaign" and m.ab_sample,
          where: c.status == "opted_out" and c.opt_out_source == ^"campaign:#{id}",
          group_by: m.variant,
          select: {m.variant, count()}),
        mine(scope)
      )
      |> Map.new()

    Map.new(["a", "b"], fn v ->
      s = Map.get(by_status, v, %{})
      n = fn key -> Map.get(s, key, 0) end
      handed = n.("sent") + n.("delivered") + n.("failed")

      {v,
       %{
         "group" => s |> Map.values() |> Enum.sum(),
         "queued" => n.("queued") + n.("sending"),
         "sent" => handed,
         "delivered" => n.("delivered"),
         "failed" => n.("failed"),
         "replies" => Map.get(replied, v, 0),
         "opted_out" => Map.get(opted, v, 0),
         "base" => n.("sent") + n.("delivered")
       }}
    end)
  end

  @doc "People whose message is held until the test is decided."
  def held(scope, id), do: Repo.aggregate(from(m in Message, where: m.campaign_id == ^id and m.kind == "campaign" and not m.ab_sample and is_nil(m.variant) and m.status == "queued"), :count, mine(scope))

  @doc "People outside the test groups: the ones the chosen variant goes to."
  def others(scope, id), do: Repo.aggregate(from(m in Message, where: m.campaign_id == ^id and m.kind == "campaign" and not m.ab_sample and m.status not in ["skipped"]), :count, mine(scope))

  defp now, do: DateTime.utc_now(:second)
end
