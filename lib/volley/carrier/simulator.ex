defmodule Volley.Carrier.Simulator do
  @moduledoc """
  A stand-in carrier, so the whole product works without an account or a
  cent spent. Nothing leaves the machine.

  It behaves like the real thing in the ways that matter to the engine: it
  takes a little time, it is sometimes too busy, delivery receipts arrive
  later, some numbers can never be reached, and a few people write back,
  some of them to say STOP.

  Whether a number is reachable is fixed by the number itself, so the same
  contact fails the same way every time, as a landline would.

  A message that asks a question draws replies more often than one that does
  not, as it tends to with real people, so an A/B test has something to find.
  """
  @behaviour Volley.Carrier

  @defaults [latency: {15, 60}, receipt_delay: {400, 2600}, transient_rate: 0.02, undeliverable_percent: 5, reply_rate: 0.06, question_boost: 2.5, stop_share: 0.2, reply_delay: {3000, 25_000}]

  @failures ["Unreachable: the handset is off or out of coverage", "Landline: this number cannot receive texts", "Blocked by the recipient's carrier as spam", "Unknown subscriber: the number is not in service"]

  @replies ["Yes please", "Thanks!", "Who is this?", "Can you call me tomorrow?", "How much is shipping?", "Interested, send me the link", "Not right now, maybe next month", "Is this still available?", "What time do you close?", "Great, thank you", "Do you have this in a large?", "Wrong number", "Ok", "Can I change my appointment?", "Sounds good 👍"]

  @impl true
  def label, do: "Simulator"

  @impl true
  def live?, do: false

  def config, do: Keyword.merge(@defaults, Application.get_env(:volley, __MODULE__, []))

  @impl true
  def send_sms(%{to: to, ref: ref} = message) do
    cfg = config()
    cfg = Keyword.put(cfg, :boost, if(String.contains?(Map.get(message, :body, ""), "?"), do: cfg[:question_boost], else: 1.0))
    pause(cfg[:latency])

    if :rand.uniform() < cfg[:transient_rate] do
      {:error, :transient, "The carrier is busy (503)"}
    else
      id = "SIM" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
      Task.Supervisor.start_child(Volley.TaskSupervisor, fn -> afterwards(to, ref, Map.get(message, :kind, "campaign"), cfg) end)
      {:ok, id}
    end
  end

  defp afterwards(to, ref, kind, cfg) do
    pause(cfg[:receipt_delay])

    case fate(to, cfg) do
      :delivered ->
        Volley.Messaging.record_status(ref, "delivered", nil)

        # Opt-outs come at the same rate whatever the message says; only real replies follow the wording.
        stop = cfg[:reply_rate] * cfg[:stop_share]
        reply = cfg[:reply_rate] * (1 - cfg[:stop_share]) * Keyword.get(cfg, :boost, 1.0)
        roll = :rand.uniform()

        if kind == "campaign" and roll < stop + reply do
          pause(cfg[:reply_delay])
          body = if roll < stop, do: Enum.random(["STOP", "Stop", "stop", "Unsubscribe", "STOP."]), else: Enum.random(@replies)
          # Nobody answers once the account, and the message with it, has been deleted.
          if scope = Volley.Messaging.scope_of(ref), do: Volley.Messaging.receive_inbound(scope, to, body)
        end

      {:failed, reason} ->
        Volley.Messaging.record_status(ref, "failed", reason)
    end
  end

  @doc "What becomes of a message to this number."
  def fate(phone, cfg \\ config()) do
    h = :erlang.phash2(phone, 10_000)

    if rem(h, 100) < cfg[:undeliverable_percent] do
      {:failed, Enum.at(@failures, rem(div(h, 100), length(@failures)))}
    else
      :delivered
    end
  end

  defp pause({lo, hi}) when hi > 0, do: Process.sleep(lo + :rand.uniform(max(hi - lo, 1)))
  defp pause(_), do: :ok
end
