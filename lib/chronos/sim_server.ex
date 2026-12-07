defmodule Chronos.SimServer do
  @moduledoc """
  Owns one simulation session: world state, tick counter, and render options.

  Sessions are started under `Chronos.SimSupervisor` and stop automatically when
  the owning LiveView process exits.
  """

  use GenServer
  require Logger

  alias Chronos.Channel.Physics
  alias Chronos.Channel.StatisticalTDL
  alias Chronos.SampleRate
  alias Chronos.Scenario
  alias Chronos.Scene
  alias Chronos.SimFrame
  alias Chronos.World

  @default_tick_ms 100
  @default_seed 7
  @default_noise_power 0.01
  @default_tx_power 10
  @default_link_budget Chronos.Channel.Physics.default_link_budget()
  @link_budget_modes Chronos.Channel.Physics.link_budget_modes()
  @antenna_gain_keys [:tx_gain_dbi, :rx_gain_dbi]
  @default_sample_rate SampleRate.default()
  @call_timeout 10_000

  @doc "Starts a simulation process."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "Renders the next frame and advances the simulation by one tick."
  @spec next_frame(pid()) :: {:ok, SimFrame.frame()} | {:error, term()}
  def next_frame(pid), do: GenServer.call(pid, :next_frame, @call_timeout)

  @doc "Renders the current frame without advancing the simulation clock."
  @spec current_frame(pid()) :: {:ok, SimFrame.frame()} | {:error, term()}
  def current_frame(pid), do: GenServer.call(pid, :current_frame, @call_timeout)

  @doc "Resets the world and tick counter."
  @spec reset(pid()) :: :ok
  def reset(pid), do: GenServer.call(pid, :reset, @call_timeout)

  @doc "Changes the tick interval in milliseconds (clamped to 20..2000)."
  @spec set_tick_ms(pid(), integer()) :: :ok | {:error, :invalid_value}
  def set_tick_ms(pid, tick_ms), do: GenServer.call(pid, {:set_tick_ms, tick_ms}, @call_timeout)

  @doc "Changes the noise power (clamped to 0.0..1.0)."
  @spec set_noise_power(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_noise_power(pid, noise_power) do
    GenServer.call(pid, {:set_noise_power, noise_power}, @call_timeout)
  end

  @doc """
  Changes the transmit power in dBm (integer, clamped to `0..30`).

  A render option like `noise_power`: it scales the rendered signal through
  the `:tx_power` channel opt (#33) without touching the world, and survives
  `reset/1` and `set_scenario/2`. Non-integers are rejected — the channel opt
  requires an integer (`ChronosWeb.ApiParams.validate_tx_power/1`).
  """
  @spec set_tx_power(pid(), integer()) :: :ok | {:error, :invalid_value}
  def set_tx_power(pid, tx_power),
    do: GenServer.call(pid, {:set_tx_power, tx_power}, @call_timeout)

  @doc """
  Changes the transmit antenna gain in dBi (clamped to
  `Chronos.Channel.Physics.antenna_gain_range/0`, `-10..30`).

  A render option like `link_budget`: it feeds the Friis `Gt` term without
  touching the world, and survives `reset/1` and `set_scenario/2`. Non-numbers
  and non-finite values are rejected with `{:error, :invalid_value}`.
  """
  @spec set_tx_gain_dbi(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_tx_gain_dbi(pid, gain),
    do: GenServer.call(pid, {:set_antenna_gain, :tx_gain_dbi, gain}, @call_timeout)

  @doc """
  Changes the receive antenna gain in dBi (clamped to
  `Chronos.Channel.Physics.antenna_gain_range/0`, `-10..30`).

  The receive counterpart to `set_tx_gain_dbi/2`: it feeds the Friis `Gr`
  term, survives `reset/1` and `set_scenario/2`, and rejects non-numbers and
  non-finite values with `{:error, :invalid_value}`.
  """
  @spec set_rx_gain_dbi(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_rx_gain_dbi(pid, gain),
    do: GenServer.call(pid, {:set_antenna_gain, :rx_gain_dbi, gain}, @call_timeout)

  @doc """
  Changes the link-budget mode (`:normalized`, `:physical`, or `:absolute`).

  A render option like `tx_power`: it selects the channel's Friis terms
  without touching the world, and survives `reset/1` and `set_scenario/2`.
  Any other value is rejected with `{:error, :invalid_value}`.
  """
  @spec set_link_budget(pid(), :normalized | :physical | :absolute) ::
          :ok | {:error, :invalid_value}
  def set_link_budget(pid, mode),
    do: GenServer.call(pid, {:set_link_budget, mode}, @call_timeout)

  @doc """
  Changes the statistical TDL delay scale.

  A render option like `link_budget`: it multiplies the profile's excess tap
  delays without touching the world, and survives `reset/1` and
  `set_scenario/2`. Values outside `Chronos.Channel.StatisticalTDL.delay_scale_range/0`
  (or non-numbers) are rejected with `{:error, :invalid_value}`. The scaling is
  illustrative, not a calibration.
  """
  @spec set_delay_scale(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_delay_scale(pid, delay_scale),
    do: GenServer.call(pid, {:set_delay_scale, delay_scale}, @call_timeout)

  @doc """
  Changes the render sample rate.

  A render option like `delay_scale`: it survives `reset/1` and
  `set_scenario/2` without touching the world. The rate must be a finite
  number in `Chronos.SampleRate.range/0` (1 kHz to 100 MHz); anything else is
  rejected with `{:error, :invalid_value}`. Higher rates resolve multipath
  delays into distinct taps but shorten the block's time span and cost more
  NIF work per second of signal.
  """
  @spec set_sample_rate(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_sample_rate(pid, sample_rate),
    do: GenServer.call(pid, {:set_sample_rate, sample_rate}, @call_timeout)

  @doc "Switches to a built-in scenario and resets the tick counter."
  @spec set_scenario(pid(), Scenario.id()) :: :ok
  def set_scenario(pid, scenario),
    do: GenServer.call(pid, {:set_scenario, scenario}, @call_timeout)

  @doc """
  Replaces the current world with an edited one (canvas drag commit, #34).

  Recomputes the viewport bounds from the new geometry via `Chronos.Scene.bounds/1`
  and marks the session as custom. `initial_world` is kept as the PRE-EDIT
  baseline captured at session start, so `reset/1` still rewinds to the world
  the session began with (slice #37 refines revert semantics).

  Once a world is edited, ticking uses `Chronos.World.step/2` (linear velocity)
  instead of the scenario kinematics, which would otherwise overwrite dragged
  positions every tick. `reset/1` restores the original stepping mode.
  """
  @spec update_world(pid(), World.t()) :: :ok | {:error, :invalid_world}
  def update_world(pid, world), do: GenServer.call(pid, {:update_world, world}, @call_timeout)

  @doc "Returns the current world and its viewport bounds (for drag validation)."
  @spec get_world(pid()) :: {:ok, World.t(), Scene.bounds()}
  def get_world(pid), do: GenServer.call(pid, :get_world, @call_timeout)

  @impl true
  def init(opts) do
    scenario = opts |> Keyword.get(:scenario, Scenario.default_id()) |> normalize_scenario()
    world_opt = Keyword.get(opts, :world)
    custom_world? = match?(%Chronos.World{}, world_opt)
    world = if custom_world?, do: world_opt, else: Scenario.world(scenario)

    bounds =
      Keyword.get_lazy(opts, :bounds, fn ->
        if custom_world?, do: Scene.bounds(world), else: Scenario.bounds(scenario)
      end)

    state = %{
      tick: 0,
      seed: Keyword.get(opts, :seed, @default_seed),
      scenario: scenario,
      custom_world: custom_world?,
      baseline_custom_world: custom_world?,
      world: world,
      initial_world: world,
      bounds: bounds,
      initial_bounds: bounds,
      tick_ms: clamp(Keyword.get(opts, :tick_ms, @default_tick_ms), 20, 2_000),
      noise_power: clamp(Keyword.get(opts, :noise_power, @default_noise_power), 0.0, 1.0),
      tx_power: clamp(Keyword.get(opts, :tx_power, @default_tx_power), 0, 30),
      link_budget: normalize_link_budget(Keyword.get(opts, :link_budget, @default_link_budget)),
      tx_gain_dbi: normalize_antenna_gain(Keyword.get(opts, :tx_gain_dbi)),
      rx_gain_dbi: normalize_antenna_gain(Keyword.get(opts, :rx_gain_dbi)),
      delay_scale: normalize_delay_scale(Keyword.get(opts, :delay_scale)),
      sample_rate: normalize_sample_rate(Keyword.get(opts, :sample_rate)),
      owner: Keyword.get(opts, :owner),
      started_at: System.monotonic_time()
    }

    if is_pid(state.owner), do: Process.monitor(state.owner)

    :telemetry.execute(
      [:chronos, :session, :start],
      %{system_time: System.system_time()},
      %{scenario: state.scenario, session: self(), custom_world: state.custom_world}
    )

    {:ok, state}
  end

  @impl true
  def terminate(_reason, state) do
    :telemetry.execute(
      [:chronos, :session, :stop],
      %{
        system_time: System.system_time(),
        duration: System.monotonic_time() - state.started_at
      },
      %{scenario: state.scenario, session: self()}
    )

    :ok
  end

  @impl true
  def handle_call(:next_frame, _from, state) do
    case render_frame(state) do
      {:ok, frame} ->
        {:reply, {:ok, frame}, advance(state)}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:current_frame, _from, state) do
    {:reply, render_frame(state), state}
  end

  def handle_call(:reset, _from, state) do
    world =
      if state.custom_world,
        do: state.initial_world,
        else: Scenario.world(state.scenario)

    {:reply, :ok,
     %{
       state
       | tick: 0,
         world: world,
         bounds: state.initial_bounds,
         custom_world: state.baseline_custom_world
     }}
  end

  def handle_call({:update_world, %World{} = world}, _from, state) do
    {:reply, :ok, %{state | world: world, bounds: Scene.bounds(world), custom_world: true}}
  end

  def handle_call({:update_world, _world}, _from, state) do
    {:reply, {:error, :invalid_world}, state}
  end

  def handle_call(:get_world, _from, state) do
    {:reply, {:ok, state.world, state.bounds}, state}
  end

  def handle_call({:set_tick_ms, tick_ms}, _from, state) when is_number(tick_ms) do
    {:reply, :ok, %{state | tick_ms: clamp(tick_ms, 20, 2_000)}}
  end

  def handle_call({:set_tick_ms, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_noise_power, noise_power}, _from, state) when is_number(noise_power) do
    {:reply, :ok, %{state | noise_power: clamp(noise_power, 0.0, 1.0)}}
  end

  def handle_call({:set_noise_power, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_tx_power, tx_power}, _from, state) when is_integer(tx_power) do
    {:reply, :ok, %{state | tx_power: clamp(tx_power, 0, 30)}}
  end

  def handle_call({:set_tx_power, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_link_budget, mode}, _from, state) when mode in @link_budget_modes do
    {:reply, :ok, %{state | link_budget: mode}}
  end

  def handle_call({:set_link_budget, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_antenna_gain, key, value}, _from, state)
      when key in @antenna_gain_keys do
    if is_number(value) and Physics.finite?(value) do
      {minimum, maximum} = Physics.antenna_gain_range()
      clamped = clamp(value * 1.0, minimum, maximum)
      canonical = if clamped == 0.0, do: 0.0, else: clamped
      {:reply, :ok, Map.put(state, key, canonical)}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_antenna_gain, _key, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_delay_scale, value}, _from, state) when is_number(value) do
    if StatisticalTDL.valid_delay_scale?(value) do
      {:reply, :ok, %{state | delay_scale: value * 1.0}}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_delay_scale, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_sample_rate, value}, _from, state) when is_number(value) do
    if SampleRate.valid?(value) do
      {:reply, :ok, %{state | sample_rate: value * 1.0}}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_sample_rate, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_scenario, scenario}, _from, state) do
    scenario = normalize_scenario(scenario)
    world = Scenario.world(scenario)
    bounds = Scenario.bounds(scenario)

    {:reply, :ok,
     %{
       state
       | scenario: scenario,
         custom_world: false,
         baseline_custom_world: false,
         tick: 0,
         world: world,
         initial_world: world,
         bounds: bounds,
         initial_bounds: bounds
     }}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state) do
    {:stop, :normal, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp render_frame(state) do
    frame =
      SimFrame.from_world(
        state.world,
        [
          tick: state.tick,
          seed: state.seed,
          bounds: state.bounds,
          sample_rate: state.sample_rate,
          noise_power: state.noise_power,
          tx_power: state.tx_power,
          link_budget: state.link_budget,
          tx_gain_dbi: state.tx_gain_dbi,
          rx_gain_dbi: state.rx_gain_dbi,
          delay_scale: state.delay_scale
        ] ++ Scenario.channel_opts(state.scenario)
      )

    {:ok, frame}
  rescue
    exception ->
      Logger.error(
        "Simulation frame failed: " <>
          Exception.format(:error, exception, __STACKTRACE__)
      )

      {:error, Exception.message(exception)}
  end

  defp advance(state) do
    dt = state.tick_ms / 1_000.0
    # Edited worlds step by node velocity only: scenario kinematics (the orbit)
    # would otherwise snap dragged nodes back to their scripted positions.
    world =
      if state.custom_world,
        do: World.step(state.world, dt),
        else: Scenario.step(state.world, state.scenario, dt)

    %{state | tick: state.tick + 1, world: world}
  end

  defp clamp(value, lower, upper), do: value |> max(lower) |> min(upper)

  defp normalize_scenario(scenario) do
    id = to_string(scenario)
    if id in Scenario.ids(), do: id, else: Scenario.default_id()
  end

  defp normalize_link_budget(mode) when mode in @link_budget_modes, do: mode
  defp normalize_link_budget(_mode), do: @default_link_budget

  # Like the other render options, an invalid start option falls back to the
  # default (0 dBi); runtime changes go through set_*_gain_dbi/2, which reject
  # them. Valid values are clamped to the shared interactive range.
  defp normalize_antenna_gain(value) do
    if is_number(value) and Physics.finite?(value) do
      {minimum, maximum} = Physics.antenna_gain_range()
      clamped = clamp(value * 1.0, minimum, maximum)
      if clamped == 0.0, do: 0.0, else: clamped
    else
      Physics.default_antenna_gain_dbi()
    end
  end

  defp normalize_delay_scale(value) do
    if StatisticalTDL.valid_delay_scale?(value) do
      value * 1.0
    else
      StatisticalTDL.default_delay_scale()
    end
  end

  # Like the other render options, an invalid start option falls back to the
  # default; runtime changes go through set_sample_rate/2, which rejects them.
  defp normalize_sample_rate(value) do
    if SampleRate.valid?(value) do
      value * 1.0
    else
      @default_sample_rate
    end
  end
end
