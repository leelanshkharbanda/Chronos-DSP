defmodule Chronos.PlaybackCadence do
  @moduledoc false

  alias Chronos.Timestep

  @late_slack_ms 25
  @minimum_rest_ms 10
  @recovery_streak 3

  defstruct slow?: false, on_time: 0

  def next(%__MODULE__{} = cadence, due, started, completed) do
    period = Timestep.tick_ms()
    late? = started - due >= @late_slack_ms or completed - started >= period

    updated =
      cond do
        late? -> %__MODULE__{slow?: true}
        not cadence.slow? -> cadence
        cadence.on_time + 1 == @recovery_streak -> %__MODULE__{}
        true -> %{cadence | on_time: cadence.on_time + 1}
      end

    # The next attempt is based on when this attempt actually started, not on
    # a historical schedule. A slow render still leaves time for user input.
    {max(started + period, completed + @minimum_rest_ms), updated}
  end
end
