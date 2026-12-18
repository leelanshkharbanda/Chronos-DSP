defmodule Chronos.WaypointMotion do
  @moduledoc """
  Tick-indexed piecewise linear motion for an authored radio.
  Points belong to the checkpoint, not to a client-side animation.
  """

  alias Chronos.{Geometry, RunState, SceneEdit, Timestep}

  @type route :: [{non_neg_integer(), {float(), float(), float()}}]
  @max_points 13
  @max_duration 6000

  @doc "Validates the complete route, including its anchor at the edit tick."
  @spec validate(route()) :: :ok | {:error, :waypoints}
  def validate(points) when is_list(points) and length(points) in 2..@max_points do
    valid_points? =
      Enum.all?(points, fn
        {tick, {x, y, z}} when is_integer(tick) and tick >= 0 ->
          tick <= RunState.max_tick() and Enum.all?([x, y, z], &SceneEdit.in_range?/1)

        _ ->
          false
      end)

    if valid_points? do
      ticks = Enum.map(points, &elem(&1, 0))

      if Enum.sort(Enum.uniq(ticks)) == ticks and List.last(ticks) - hd(ticks) <= @max_duration,
        do: :ok,
        else: {:error, :waypoints}
    else
      {:error, :waypoints}
    end
  end

  def validate(_points), do: {:error, :waypoints}

  @doc "Interpolate an authored route at an exact tick and return metres and metres per second."
  @spec at(route(), non_neg_integer()) :: {tuple(), tuple()}
  def at([{start, pos} | _], tick) when tick <= start, do: {pos, {0.0, 0.0, 0.0}}
  def at([{_last, pos}], _tick), do: {pos, {0.0, 0.0, 0.0}}

  def at([{start, from}, {finish, to} | _], tick) when tick <= finish do
    duration = finish - start
    delta = Geometry.sub(to, from)

    pos =
      if tick == finish,
        do: to,
        else: Geometry.add(from, Geometry.scale(delta, (tick - start) / duration))

    {pos, Geometry.scale(delta, 1.0 / (duration * Timestep.dt_seconds()))}
  end

  def at([_first | remaining], tick), do: at(remaining, tick)
end
