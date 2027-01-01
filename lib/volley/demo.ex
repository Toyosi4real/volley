defmodule Volley.Demo do
  @moduledoc """
  Sample data for looking around: a fictional outdoor-gear shop, its contact
  lists, two weeks of past campaigns, some replies, and one campaign sending
  live through the simulator.

  It belongs to the demo account, which anyone can open with one click while
  `VOLLEY_DEMO` is set and which always sends through the simulator.

  Every phone number is in the 555-01xx range, which is reserved for fiction
  and reaches nobody.
  """
  use Task, restart: :temporary
  import Ecto.Query
  import Volley.Accounts.Scope, only: [mine: 1]
  alias Volley.Accounts
  alias Volley.Accounts.Scope
  alias Volley.{Repo, Contact, Campaign, Message, Audience, Campaigns, Settings, Template, Segments}
  alias Volley.Carrier.Simulator

  def start_link(_), do: Task.start_link(__MODULE__, :seed_if_empty, [])

  @doc "Whether the demo can be opened from the sign-in page."
  def enabled?, do: Application.get_env(:volley, :demo, false)

  @doc "Makes the demo account if there is none, and fills it if it is empty: `:seeded` or `:already`."
  def seed_if_empty do
    scope = Scope.for_account(Accounts.demo_account())

    if Repo.aggregate(Contact, :count, mine(scope)) == 0 do
      seed(scope)
      :seeded
    else
      :already
    end
  end

  @first ~w(Amara Liam Sofia Noah Chidi Emma Mateo Aisha Oliver Zara Lucas Maya Ethan Nia Kenji Isla Omar Ruby Diego Hana Tobi Clara Ravi Elena Kwame Grace Felix Leila Jonas Priya Marcus Ada Theo Imani Viktor Yuki Samir Chloe Andre Mei Dara Hugo Farah Jude Lena Kofi Rosa Ivan Tessa Malik)
  @last ~w(Okafor Nguyen Martinez Schmidt Patel Johnson Kim Rossi Adeyemi Carter Silva Novak Haddad Brooks Tanaka Mensah Fischer Reyes Dubois Bello Sato Murphy Costa Ahmed Larsen Park Romero Walsh Eze Lindqvist Moreau Khan Baker Ito Vargas Owens Ferrari Mwangi Hoffman Castillo)
  @companies ["Harbor Coffee Co", "Pine & Post", "Atlas Fitness", "Juniper Dental", "Brightside Realty", "Copper Kettle Bakery", "Northgate Auto", "Willow Yoga", "Summit Cycles", "Fernhill Vet", nil, nil, nil, nil, nil, nil]
  @areas [{"212", "America/New_York"}, {"617", "America/New_York"}, {"404", "America/New_York"}, {"305", "America/New_York"}, {"202", "America/New_York"}, {"312", "America/Chicago"}, {"214", "America/Chicago"}, {"713", "America/Chicago"}, {"615", "America/Chicago"}, {"303", "America/Denver"}, {"801", "America/Denver"}, {"602", "America/Phoenix"}, {"415", "America/Los_Angeles"}, {"206", "America/Los_Angeles"}, {"503", "America/Los_Angeles"}, {"619", "America/Los_Angeles"}]

  @past [
    {13, "Winter sale early access", "VIP customers", "Hi {{first_name|there}}, VIP early access is open: 30% off all winter jackets until Sunday. Shop: nwo.example/vip Reply STOP to opt out."},
    {10, "Restock: Trailhead boots", "Newsletter", "Northwind: Trailhead boots are back in every size. They sold out in 4 days last time. nwo.example/boots Reply STOP to opt out."},
    {8, "Cart reminder", "Abandoned carts", "{{first_name|Hi}}, you left something in your cart. Finish checking out in the next 24h and shipping is on us: nwo.example/cart Reply STOP to opt out."},
    {6, "Store event: gear clinic", "VIP customers", "Hi {{first_name|there}}, free gear clinic this Saturday 10am at our Pearl St store. Bring your boots, we'll re-waterproof them. Reply YES to save a spot."},
    {3, "Holiday shipping cutoff", "Newsletter", "Northwind: order by Dec 20 for delivery before the holidays. Free returns until Jan 31. nwo.example Reply STOP to opt out."},
    {1, "Service reminders", "Workshop bookings", "Hi {{first_name|there}}, a reminder that your ski service is booked for tomorrow. Reply C to confirm or call us to move it."}
  ]

  @replies ["Yes please", "Thanks!", "Can you hold a pair in size 10?", "What time do you close on Saturday?", "YES", "Is the sale online too?", "Do you ship to Canada?", "C", "Great, see you then", "Can I move my booking to Friday?", "How do I return an order?", "Love the new jackets"]

  def seed(scope) do
    account_id = scope.account_id
    :rand.seed(:exsss, {11, 22, 33})
    now = DateTime.utc_now(:second)
    Settings.put(scope, "workspace", "Northwind Outfitters")
    Settings.put(scope, "sender_name", "Northwind")

    numbers = for {area, zone} <- @areas, n <- 100..199, do: {"+1#{area}5550#{n}", zone}

    rows =
      numbers
      |> Enum.shuffle()
      |> Enum.take(1480)
      |> Enum.with_index()
      |> Enum.map(fn {{phone, zone}, i} ->
        first = Enum.random(@first)
        last = Enum.random(@last)
        tags = Enum.filter(["vip", "newsletter", "in-store", "online"], fn _ -> :rand.uniform() < 0.3 end)

        %{account_id: account_id, phone: phone, first_name: if(rem(i, 23) == 0, do: nil, else: first), last_name: last, email: String.downcase("#{first}.#{last}@example.com"), company: Enum.random(@companies),
          timezone: zone, tags: tags, fields: %{}, status: "subscribed", unread: 0, inserted_at: DateTime.add(now, -(20 + rem(i, 60)), :day), updated_at: now}
      end)

    rows |> Enum.chunk_every(300) |> Enum.each(&Repo.insert_all(Contact, &1))
    ids = Repo.all(from(c in Contact, order_by: c.id, select: c.id), mine(scope))

    lists =
      for {name, desc, slice} <- [
            {"Newsletter", "Opted in at checkout or on the website", Enum.slice(ids, 0, 1040)},
            {"VIP customers", "Three or more orders in the last year", Enum.slice(ids, 900, 320)},
            {"Abandoned carts", "Left a cart in the last 7 days", Enum.slice(ids, 1180, 180)},
            {"Workshop bookings", "Ski and bike service appointments", Enum.slice(ids, 1340, 140)}
          ], into: %{} do
        {:ok, list} = Audience.create_list(scope, %{name: name, description: desc})
        Audience.add_to_list(scope, list.id, slice)
        {name, list}
      end

    price = Settings.price_micros(scope)
    Enum.each(@past, fn {days_ago, name, list_name, body} -> past_campaign(days_ago, name, lists[list_name], body, now, price) end)
    past_ab_test(2, lists["VIP customers"], now, price)

    {:ok, _} = Campaigns.create(scope, %{name: "New year, new trails", body: "Happy New Year {{first_name|from Northwind}}! Start it outside: 20% off all trail maps and guidebooks this week. nwo.example/trails Reply STOP to opt out.", list_id: lists["Newsletter"].id, rate_per_second: 20, scheduled_at: DateTime.add(now, 4, :day)})
    {:ok, _} = Campaigns.create(scope, %{name: "Spring preview (draft)", body: "Hi {{first_name|there}}, the spring collection lands March 1. VIPs get first pick.", list_id: lists["VIP customers"].id})

    {:ok, live} = Campaigns.create(scope, %{name: "Boxing week flash sale", body: "Hi {{first_name|there}}, 48 hours only: an extra 15% off everything already on sale at Northwind. nwo.example/flash Reply STOP to opt out.", list_id: lists["Newsletter"].id, rate_per_second: 4, quiet_hours: false})
    {:ok, _} = Campaigns.launch(live)
    :ok
  end

  @ab_a "Northwind: your loyalty points expire on Dec 31. Spend them at nwo.example/points Reply STOP to opt out."
  @ab_b "Hi {{first_name|there}}, your Northwind points expire Dec 31. Want to know what they are worth? Reply YES and we will tell you. Reply STOP to opt out."

  # A finished A/B test: two wordings to two random groups, an hour's wait, then
  # whatever the figures support, worked out by the same rule a live test uses.
  defp past_ab_test(days_ago, list, now, price) do
    start = now |> DateTime.add(-days_ago, :day) |> Map.put(:minute, 30) |> Map.put(:second, 0)
    decided = DateTime.add(start, 3700)

    campaign =
      Repo.insert!(%Campaign{account_id: list.account_id, name: "Loyalty points reminder", body: @ab_a, body_b: @ab_b, ab_test: true, ab_sample_percent: 40, ab_wait_minutes: 60, ab_phase: "waiting", ab_decide_at: decided, list_id: list.id, status: "completed", rate_per_second: 10, started_at: start, finished_at: DateTime.add(decided, 40), inserted_at: DateTime.add(start, -1800), updated_at: start})

    contacts = Repo.all(from(c in Contact, join: m in "list_members", on: m.contact_id == c.id, where: m.list_id == ^list.id, order_by: c.id), mine(list))
    variants = Campaigns.AB.assign(for(c <- contacts, c.status != "opted_out", do: c.id), campaign.ab_sample_percent)
    {tested, others} = Enum.split_with(contacts, &Map.has_key?(variants, &1.id))

    row = fn c, variant, sent, sample ->
      text = Template.render(Campaign.variant_body(campaign, variant), Template.values(c))
      seg = Segments.count(text).segments
      base = %{account_id: campaign.account_id, campaign_id: campaign.id, contact_id: c.id, direction: "outbound", kind: "campaign", body: text, segments: seg, attempts: 1, variant: variant, ab_sample: sample, inserted_at: start, updated_at: sent, error: nil, sent_at: nil, delivered_at: nil, replied_at: nil, cost_micros: 0, carrier_id: nil, status: "delivered"}
      handed = %{sent_at: sent, cost_micros: seg * price, carrier_id: "SIM" <> Integer.to_string(c.id * 7919 + campaign.id, 16)}

      cond do
        c.status == "opted_out" -> Map.merge(base, %{attempts: 0, variant: nil, ab_sample: false, status: "skipped", error: "Opted out before the campaign started"})
        match?({:failed, _}, Simulator.fate(c.phone)) -> base |> Map.merge(handed) |> Map.merge(%{status: "failed", error: elem(Simulator.fate(c.phone), 1)})
        true -> base |> Map.merge(handed) |> Map.put(:delivered_at, DateTime.add(sent, 2))
      end
    end

    answer = fn variant, sample, reply_rate ->
      for {mid, cid, at} <- Repo.all(from(m in Message, where: m.campaign_id == ^campaign.id and m.variant == ^variant and m.ab_sample == ^sample and m.status == "delivered", select: {m.id, m.contact_id, m.delivered_at}), mine(campaign)) do
        roll = :rand.uniform()
        at = DateTime.add(at, 30 + :rand.uniform(3000))

        if roll < reply_rate + 0.015 do
          stop? = roll < 0.015
          if not stop?, do: Repo.update_all(from(m in Message, where: m.id == ^mid), [set: [replied_at: at]], mine(campaign))
          Repo.insert!(%Message{account_id: campaign.account_id, campaign_id: campaign.id, contact_id: cid, direction: "inbound", kind: "inbound", body: if(stop?, do: "STOP", else: Enum.random(["YES", "Yes", "Yes please", "YES", "How many do I have?", "Thanks!"])), segments: 1, status: "received", inserted_at: at, updated_at: at})
          Repo.update_all(from(c in Contact, where: c.id == ^cid), [set: [last_inbound_at: at, unread: if(stop?, do: 0, else: 1)]], mine(campaign))
          if stop?, do: Repo.update_all(from(c in Contact, where: c.id == ^cid), [set: [status: "opted_out", opted_out_at: at, opt_out_source: "campaign:#{campaign.id}"]], mine(campaign))
        end
      end
    end

    tested |> Enum.with_index() |> Enum.map(fn {c, i} -> row.(c, variants[c.id], DateTime.add(start, div(i, 10)), true) end) |> then(&Repo.insert_all(Message, &1))
    answer.("a", true, 0.07)
    answer.("b", true, 0.19)

    figures = Campaigns.AB.figures(Scope.of(campaign), campaign.id)
    result = Volley.ABTest.verdict(figures["a"], figures["b"])
    winner = result["winner"] || "a"
    result = Map.put(result, "picked_by", if(result["winner"], do: "rule", else: "fallback"))
    campaign |> Ecto.Changeset.change(ab_phase: "decided", ab_winner: winner, ab_decided_at: decided, ab_result: result) |> Repo.update!()

    others |> Enum.with_index() |> Enum.map(fn {c, i} -> row.(c, winner, DateTime.add(decided, div(i, 10)), false) end) |> Enum.chunk_every(250) |> Enum.each(&Repo.insert_all(Message, &1))
    answer.(winner, false, if(winner == "b", do: 0.19, else: 0.07))
  end

  defp past_campaign(days_ago, name, list, body, now, price) do
    start = now |> DateTime.add(-days_ago, :day) |> Map.put(:minute, 5) |> Map.put(:second, 0)
    campaign = Repo.insert!(%Campaign{account_id: list.account_id, name: name, body: body, list_id: list.id, status: "completed", rate_per_second: 10, started_at: start, finished_at: DateTime.add(start, 180), inserted_at: DateTime.add(start, -3600), updated_at: start})
    contacts = Repo.all(from(c in Contact, join: m in "list_members", on: m.contact_id == c.id, where: m.list_id == ^list.id, order_by: c.id), mine(list))

    rows =
      contacts
      |> Enum.with_index()
      |> Enum.map(fn {c, i} ->
        text = Template.render(body, Template.values(c))
        seg = Segments.count(text).segments
        sent = DateTime.add(start, div(i, 10))
        base = %{account_id: campaign.account_id, campaign_id: campaign.id, contact_id: c.id, direction: "outbound", kind: "campaign", body: text, segments: seg, attempts: 1, inserted_at: start, updated_at: sent, error: nil, sent_at: nil, delivered_at: nil, replied_at: nil, cost_micros: 0, carrier_id: nil}

        cond do
          c.status == "opted_out" -> %{base | attempts: 0} |> Map.merge(%{status: "skipped", error: "Opted out before the campaign started"})
          match?({:failed, _}, Simulator.fate(c.phone)) -> Map.merge(base, %{status: "failed", error: elem(Simulator.fate(c.phone), 1), sent_at: sent, cost_micros: seg * price, carrier_id: "SIM" <> Integer.to_string(c.id * 7919 + campaign.id, 16)})
          true -> Map.merge(base, %{status: "delivered", sent_at: sent, delivered_at: DateTime.add(sent, 2), cost_micros: seg * price, carrier_id: "SIM" <> Integer.to_string(c.id * 7919 + campaign.id, 16)})
        end
      end)

    rows |> Enum.chunk_every(250) |> Enum.each(&Repo.insert_all(Message, &1))

    delivered = Repo.all(from(m in Message, where: m.campaign_id == ^campaign.id and m.status == "delivered", select: {m.id, m.contact_id, m.delivered_at}), mine(campaign))

    for {mid, cid, at} <- delivered, :rand.uniform() < 0.075 do
      stop? = :rand.uniform() < 0.16
      at = DateTime.add(at, 30 + :rand.uniform(5400))
      text = if stop?, do: "STOP", else: Enum.random(@replies)
      if not stop?, do: Repo.update_all(from(m in Message, where: m.id == ^mid), [set: [replied_at: at]], mine(campaign))
      Repo.insert!(%Message{account_id: campaign.account_id, campaign_id: campaign.id, contact_id: cid, direction: "inbound", kind: "inbound", body: text, segments: 1, status: "received", inserted_at: at, updated_at: at})
      unread = if days_ago <= 3 and not stop? and :rand.uniform() < 0.5, do: 1, else: 0
      Repo.update_all(from(c in Contact, where: c.id == ^cid), [set: [last_inbound_at: at, unread: unread]], mine(campaign))

      if stop? do
        Repo.update_all(from(c in Contact, where: c.id == ^cid), [set: [status: "opted_out", opted_out_at: at, opt_out_source: "campaign:#{campaign.id}"]], mine(campaign))
        Repo.insert!(%Message{account_id: campaign.account_id, contact_id: cid, direction: "outbound", kind: "auto", body: Settings.defaults()["stop_reply"], segments: 1, status: "delivered", attempts: 1, sent_at: at, delivered_at: at, cost_micros: price, inserted_at: at, updated_at: at})
      end
    end
  end
end
