defmodule Chronos.TestHelpers do
  @moduledoc """
  Small helpers shared across test files: application-env save/restore,
  cross-cutting setup, and geometry assertions.
  """

  import ExUnit.Assertions

  @doc "Restores an application env value previously saved with `Application.fetch_env/2`."
  def restore_application_env(app, key, {:ok, value}), do: Application.put_env(app, key, value)
  def restore_application_env(app, key, :error), do: Application.delete_env(app, key)

  @doc """
  Saves the NIF-related application env and restores it when the test exits.

  Call from a `setup` block; returns `:ok`.
  """
  def restore_nif_env_on_exit do
    prev_require_nif = Application.get_env(:chronos, :require_nif, false)
    prev_nif_override = Application.get_env(:chronos, :nif_loaded_override)

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:chronos, :require_nif, prev_require_nif)

      if is_nil(prev_nif_override) do
        Application.delete_env(:chronos, :nif_loaded_override)
      else
        Application.put_env(:chronos, :nif_loaded_override, prev_nif_override)
      end
    end)

    :ok
  end

  @doc """
  Saves the rate-limit config, resets the buckets, and restores both on exit.

  Call from a `setup` block; returns `:ok`.
  """
  def reset_rate_limit_on_exit do
    original = Application.get_env(:chronos, :rate_limit)
    Chronos.RateLimit.reset()

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:chronos, :rate_limit, original)
      Chronos.RateLimit.reset()
    end)

    :ok
  end

  @doc """
  Asserts a point's x/y lie within 2-D bounds.

  Points and bounds may be lists or tuples (`[x, y, z]`, `{x, y, z}`,
  `%{min: [..], max: [..]}` or `%{min: {..}, max: {..}}`).
  """
  def assert_position_in_bounds(point, %{min: min, max: max}) do
    {x, y} = xy(point)
    {min_x, min_y} = xy(min)
    {max_x, max_y} = xy(max)

    assert x >= min_x and x <= max_x
    assert y >= min_y and y <= max_y
  end

  defp xy([x, y | _rest]), do: {x, y}
  defp xy({x, y}), do: {x, y}
  defp xy({x, y, _z}), do: {x, y}
end
