defmodule Chronos.Timestep do
  @moduledoc """
  The one simulation timestep.

  Chronos advances simulation time in fixed 0.1 s ticks (see `GLOSSARY.md`,
  "Tick"). The wall-clock interval between ticks is the same 100 ms: there is
  no multi-rate speed control, so a tick always advances 0.1 s of simulation
  time and always costs 100 ms of wall clock.

  This module is the single source of truth: `SimServer` steps worlds by
  `dt_seconds/0`, `SimLive` schedules ticks every `tick_ms/0`, and the export
  and JSON controllers step scenarios by the same `dt_seconds/0`.
  """

  @dt_seconds 0.1
  @tick_ms 100

  @doc "The simulated time advanced by one tick, in seconds (0.1)."
  @spec dt_seconds() :: float()
  def dt_seconds, do: @dt_seconds

  @doc "The wall-clock interval between ticks, in milliseconds (100)."
  @spec tick_ms() :: pos_integer()
  def tick_ms, do: @tick_ms

  @doc "Formats the stage readout for a tick: `tick N · t = X.XX s`."
  @spec readout(non_neg_integer()) :: String.t()
  def readout(tick) when is_integer(tick) and tick >= 0 do
    "tick #{tick} · t = #{:erlang.float_to_binary(tick * @dt_seconds, decimals: 2)} s"
  end
end
