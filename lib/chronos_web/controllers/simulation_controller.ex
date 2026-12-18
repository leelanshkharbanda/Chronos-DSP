defmodule ChronosWeb.SimulationController do
  @moduledoc "Stateless JSON reruns of built-in simulator scenarios."

  use Phoenix.Controller

  alias Chronos.{Channel, DSP, RunState, Scenario, SimFrame, Timestep}
  alias ChronosWeb.ApiParams
  alias ChronosWeb.ApiParams.JSONParser

  @legacy_max_tick 1_000_000

  @doc """
  Runs a built-in scenario from a JSON body. Version 1 inputs use studio
  defaults and return the effective settings with units. Unversioned calls
  retain the original endpoint's input, default, and response contracts.
  """
  @spec simulate(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def simulate(conn, params) do
    with :ok <- validate_content_type(conn),
         :ok <- validate_json(params),
         {:ok, state, profile} <- ApiParams.run_settings(params, :legacy_json, :json, []),
         {:ok, state} <- select_tick(state, params, profile) do
      render_simulation(conn, state, profile)
    else
      {:error, message} -> bad_request(conn, message)
    end
  end

  defp select_tick(state, _params, :studio), do: {:ok, state}

  defp select_tick(state, params, :legacy_json) do
    with {:ok, tick} <- validate_legacy_tick(params), do: {:ok, %{state | tick: tick}}
  end

  defp render_simulation(conn, state, profile) do
    starting_world = Scenario.world(state.scenario)

    world =
      case profile do
        :studio ->
          Scenario.advance_ticks(starting_world, state.scenario, state.tick)

        :legacy_json when state.tick > 0 ->
          Scenario.step(starting_world, state.scenario, Timestep.dt_seconds() * state.tick)

        :legacy_json ->
          starting_world
      end

    {metrics, dsp} = SimFrame.metrics_and_dsp(world, RunState.render_opts(state))
    payload = %{tick: state.tick, time_s: world.time_s, metrics: metrics, dsp: dsp}

    payload =
      if profile == :studio do
        Map.merge(payload, %{
          settings: RunState.effective_settings(state),
          effective_seed: SimFrame.effective_seed(state.seed, state.tick),
          model_version: Channel.model_version(),
          engine: DSP.provenance(metrics.radio.engine)
        })
      else
        %{payload | metrics: Map.delete(metrics, :dsp_path_set)}
      end

    json(conn, payload)
  end

  defp validate_content_type(conn) do
    if json_content_type?(conn) do
      :ok
    else
      {:error, "content type must be application/json"}
    end
  end

  defp json_content_type?(conn) do
    case get_req_header(conn, "content-type") do
      [content_type | _] ->
        case Plug.Conn.Utils.media_type(content_type) do
          {:ok, "application", "json", _params} -> true
          _other -> false
        end

      [] ->
        false
    end
  end

  defp validate_json(params) do
    if JSONParser.invalid?(params) do
      {:error, "malformed JSON body"}
    else
      :ok
    end
  end

  defp validate_legacy_tick(params) do
    case Map.fetch(params, "tick") do
      {:ok, tick} when is_integer(tick) and tick >= 0 and tick <= @legacy_max_tick ->
        {:ok, tick}

      {:ok, tick} when is_integer(tick) and tick > @legacy_max_tick ->
        {:error, "tick must be between 0 and #{@legacy_max_tick}"}

      :error ->
        {:error, "tick is required"}

      _other ->
        {:error, "tick must be a non-negative integer"}
    end
  end

  defp bad_request(conn, message) do
    conn
    |> put_status(:bad_request)
    |> json(%{error: message})
  end
end
