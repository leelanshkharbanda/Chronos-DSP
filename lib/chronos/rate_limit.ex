defmodule Chronos.RateLimit do
  @moduledoc """
  In-node rate limiter backed by Hammer's ETS store.

  The showcase is a single node (ADR 0001), so an ETS counter table is the
  whole storage story: no Redis, no extra infrastructure. The algorithm is
  `:fix_window_per_key` so each key's window starts at its first hit instead
  of a globally synchronized wall-clock boundary.

  The ETS table is named after this module. `Chronos.RateLimit` is started by
  `Chronos.Application` with a periodic cleanup pass; callers use `hit/3`
  through the generated Hammer API (see `ChronosWeb.RateLimitPlug`).
  """

  use Hammer, backend: :ets, algorithm: :fix_window_per_key

  @doc """
  Clears every counter. Test-only helper: the table is process-global, so
  tests that lower limits must start from a clean slate.
  """
  def reset do
    case :ets.whereis(__MODULE__) do
      :undefined -> :ok
      _table -> :ets.delete_all_objects(__MODULE__)
    end

    :ok
  end
end
