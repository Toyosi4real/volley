defmodule Volley.TokenBucket do
  @moduledoc """
  A token bucket: `rate` tokens are added each second, up to one second's
  worth, and each message spends one. Pure data, so the clock is passed in
  and it can be tested without waiting. Amounts are kept as whole
  thousandths of a token, so nothing drifts over a long campaign.
  """

  defstruct [:rate, :milli, :at]

  def new(rate, now_ms) when is_integer(rate) and rate > 0 do
    # start empty, so a campaign never opens with a burst
    %__MODULE__{rate: rate, milli: 0, at: now_ms}
  end

  @doc "Takes up to `want` whole tokens. Returns `{taken, bucket}`."
  def take(%__MODULE__{} = b, want, now_ms) when want >= 0 do
    elapsed = max(0, now_ms - b.at)
    milli = min(b.rate * 1000, b.milli + elapsed * b.rate)
    taken = min(want, div(milli, 1000))
    {taken, %{b | milli: milli - taken * 1000, at: now_ms}}
  end

  @doc "Puts back tokens that were taken and not used."
  def give_back(%__MODULE__{} = b, n), do: %{b | milli: min(b.rate * 1000, b.milli + n * 1000)}

  @doc "Milliseconds until one whole token is available."
  def wait_ms(%__MODULE__{} = b) do
    if b.milli >= 1000, do: 0, else: div(1000 - b.milli + b.rate - 1, b.rate)
  end
end
