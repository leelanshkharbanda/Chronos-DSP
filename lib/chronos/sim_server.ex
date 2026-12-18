defmodule Chronos.SimServer do
  @moduledoc """
  Owns one simulation session: world state, tick counter, and render options.

  Sessions are started under `Chronos.SimSupervisor` and stop automatically when
  the owning LiveView process exits.
  """

  use GenServer
  require Logger

  alias Chronos.Channel.Physics
  import Chronos.Geometry, only: [clamp: 3]
  alias Chronos.Channel.StatisticalTDL
  alias Chronos.Channel.Version
  alias Chronos.RunState
  alias Chronos.RunState.Options
  alias Chronos.SampleRate
  alias Chronos.Scenario
  alias Chronos.Scene
  alias Chronos.SimFrame
  alias Chronos.WaypointMotion
  alias Chronos.World

  @defaults RunState.new()
  @link_budget_modes Chronos.Channel.Physics.link_budget_modes()
  @antenna_gain_keys [:tx_gain_dbi, :rx_gain_dbi]
  @diffraction_models [:knife_edge, :utd]
  @channel_model_profiles Chronos.Channel.StatisticalTDL.profiles()
  @call_timeout 10_000
  @project_checkpoint_keys ~w(world bounds custom_world held_nodes initial_world initial_bounds initial_tick baseline_custom_world)a

  @doc "Starts a simulation process."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "Renders before advancing, so legacy streams still emit tick 0 first."
  @spec next_frame(pid()) :: {:ok, SimFrame.frame()} | {:error, term()}
  def next_frame(pid), do: GenServer.call(pid, :next_frame, @call_timeout)

  @doc "Renders the current frame without advancing the simulation clock."
  @spec current_frame(pid()) :: {:ok, SimFrame.frame()} | {:error, term()}
  def current_frame(pid), do: GenServer.call(pid, :current_frame, @call_timeout)

  @doc "Advances exactly one tick and renders the newly selected frame."
  @spec step(pid()) :: {:ok, map()} | {:error, term()}
  def step(pid), do: GenServer.call(pid, :step, @call_timeout)

  @type snapshot :: %{
          world: World.t(),
          bounds: Scene.bounds(),
          tick: non_neg_integer(),
          held_nodes: [term()],
          custom_world: boolean()
        }

  @doc "Reads one exact selected world and its effective render settings without advancing time."
  def spatial_selection(pid, expected_tick),
    do: GenServer.call(pid, {:spatial_selection, expected_tick}, @call_timeout)

  @doc "Captures the selected geometry, bounds and motion for session-local undo."
  @spec snapshot(pid()) :: {:ok, snapshot()}
  def snapshot(pid), do: GenServer.call(pid, :snapshot, @call_timeout)

  @doc "Restores the captured geometry and motion at the currently selected tick."
  @spec restore_snapshot(pid(), snapshot()) :: {:ok, World.t()} | {:error, :invalid_snapshot}
  def restore_snapshot(pid, snapshot),
    do: GenServer.call(pid, {:restore_snapshot, snapshot}, @call_timeout)

  @doc "Returns the unedited baseline projected to the selected tick."
  @spec scene_baseline(pid()) :: {:ok, snapshot()}
  def scene_baseline(pid), do: GenServer.call(pid, :scene_baseline, @call_timeout)

  @doc "Resets the world and tick counter."
  @spec reset(pid()) :: :ok
  def reset(pid), do: GenServer.call(pid, :reset, @call_timeout)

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
  Changes the modulation scheme (`:bpsk`, `:qpsk`, `:qam16`, or `:qam64`).

  A render option like `link_budget`: it selects the test block's
  modulation without touching the world, and survives `reset/1` and
  `set_scenario/2`. Any other value is rejected with
  `{:error, :invalid_value}`.
  """
  @spec set_modulation(pid(), Chronos.Modem.scheme() | :auto) :: :ok | {:error, :invalid_value}
  def set_modulation(pid, scheme),
    do: GenServer.call(pid, {:set_modulation, scheme}, @call_timeout)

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
  Changes the carrier frequency (multi-band preset).

  A render option like `sample_rate`: it survives `reset/1` and
  `set_scenario/2` without touching the world. The value must be one of
  `Chronos.Channel.Physics.carrier_freq_presets/0`; anything else is rejected
  with `{:error, :invalid_value}`.
  """
  @spec set_carrier_freq(pid(), pos_integer()) :: :ok | {:error, :invalid_value}
  def set_carrier_freq(pid, hz),
    do: GenServer.call(pid, {:set_carrier_freq, hz}, @call_timeout)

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

  @doc """
  Changes the channel bandwidth (receiver noise bandwidth in Hz).

  A render option like `sample_rate`: it survives `reset/1` and
  `set_scenario/2` without touching the world. Finite numbers are clamped
  to `Chronos.Channel.Physics.bandwidth_range/0` (1 Hz to 1 THz); anything
  else is rejected with `{:error, :invalid_value}`.
  """
  @spec set_bandwidth_hz(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_bandwidth_hz(pid, bandwidth_hz),
    do: GenServer.call(pid, {:set_bandwidth_hz, bandwidth_hz}, @call_timeout)

  @doc """
  Changes the receiver cable/feeder loss in dB.

  A render option like `bandwidth_hz`: it survives `reset/1` and
  `set_scenario/2` without touching the world. Finite numbers are clamped
  to `Chronos.Channel.Physics.cable_loss_range/0`; anything else is
  rejected with `{:error, :invalid_value}`.
  """
  @spec set_cable_loss_db(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_cable_loss_db(pid, loss),
    do: GenServer.call(pid, {:set_cable_loss_db, loss}, @call_timeout)

  @doc """
  Changes the receiver noise figure in dB.

  A render option like `bandwidth_hz`: it survives `reset/1` and
  `set_scenario/2` without touching the world. Finite numbers are clamped
  to `Chronos.Channel.Physics.noise_figure_range/0`; anything else is
  rejected with `{:error, :invalid_value}`.
  """
  @spec set_noise_figure_db(pid(), number()) :: :ok | {:error, :invalid_value}
  def set_noise_figure_db(pid, nf),
    do: GenServer.call(pid, {:set_noise_figure_db, nf}, @call_timeout)

  @doc "Switches to a built-in scenario and resets the tick counter."
  @spec set_scenario(pid(), Scenario.id(), keyword()) :: :ok
  def set_scenario(pid, scenario, opts \\ []),
    do: GenServer.call(pid, {:set_scenario, scenario, opts}, @call_timeout)

  @doc """
  Replaces the current world with an edited one (canvas drag commit, #34).

  Recomputes the viewport bounds from the new geometry via `Chronos.Scene.bounds/1`
  and marks the session as custom. `initial_world` is kept as the PRE-EDIT
  baseline captured at session start, so `reset/1` still rewinds to the world
  the session began with (slice #37 refines revert semantics).

  Editing only pins the node the edit actually moved: every other node keeps
  the scenario's kinematics (the orbit) on later ticks, so editing a wall or a
  second node never switches the whole world to linear velocity stepping. A
  session started from an explicit world has no scenario kinematics to keep
  and steps by velocity as before. `reset/1` clears held nodes.
  """
  @spec update_world(pid(), World.t(), keyword()) :: :ok | {:error, :invalid_world}
  def update_world(pid, world, opts \\ []),
    do: GenServer.call(pid, {:update_world, world, opts}, @call_timeout)

  @doc "Returns the current world and its viewport bounds (for drag validation)."
  @spec get_world(pid()) :: {:ok, World.t(), Scene.bounds()}
  def get_world(pid), do: GenServer.call(pid, :get_world, @call_timeout)

  @doc false
  def capture_project(pid, receiver_id),
    do: GenServer.call(pid, {:capture_project, receiver_id}, @call_timeout)

  @doc false
  def start_project(%RunState{} = settings, checkpoint, receiver_id),
    do: GenServer.start_link(__MODULE__, {:project, settings, checkpoint, receiver_id, self()})

  @doc false
  def start_batch_project(%RunState{} = settings, checkpoint, receiver_id),
    do: GenServer.start(__MODULE__, {:batch_project, settings, checkpoint, receiver_id, self()})

  @doc false
  def observe_project(pid, tick, receiver_id),
    do: GenServer.call(pid, {:observe_project, tick, receiver_id}, @call_timeout)

  @doc false
  def observe_world_project(pid, tick, receiver_id) do
    GenServer.call(pid, {:observe_world_project, tick, receiver_id}, @call_timeout)
  end

  @impl true
  def init({:batch_project, settings, checkpoint, receiver_id, owner}) do
    Process.flag(:priority, :low)
    init({:project, settings, checkpoint, receiver_id, owner})
  end

  def init({:studio_case, settings, checkpoint, receiver_id, owner, scene_baseline}) do
    {:ok, state} = init({:project, settings, checkpoint, receiver_id, owner})
    {:ok, if(scene_baseline, do: %{state | scene_baseline: scene_baseline}, else: state)}
  end

  def init({:project, settings, checkpoint, receiver_id, owner}) do
    opts =
      RunState.session_opts(%{settings | world: checkpoint.world}) ++
        [bounds: checkpoint.bounds, owner: owner]

    {:ok, state} = init(opts)

    selected =
      Map.merge(
        %{state | project_receiver: receiver_id},
        Map.take(checkpoint, @project_checkpoint_keys)
      )

    {:ok, put_scene_baseline(selected)}
  end

  def init(opts) do
    scenario = opts |> Keyword.get(:scenario, Scenario.default_id()) |> normalize_scenario()
    world_opt = Keyword.get(opts, :world)
    custom_world? = match?(%Chronos.World{}, world_opt)
    initial_world = if custom_world?, do: world_opt, else: Scenario.world(scenario)

    tick = Keyword.get(opts, :tick, 0)

    world =
      if custom_world?,
        do: initial_world,
        else: Scenario.advance_ticks(initial_world, scenario, tick)

    bounds =
      Keyword.get_lazy(opts, :bounds, fn ->
        if custom_world?, do: Scene.bounds(world), else: Scenario.bounds(scenario)
      end)

    state = %{
      tick: tick,
      initial_tick: if(custom_world?, do: tick, else: 0),
      seed: normalize_seed(Keyword.get(opts, :seed)),
      scenario: scenario,
      custom_world: custom_world?,
      baseline_custom_world: custom_world?,
      held_nodes: [],
      project_receiver: nil,
      world: world,
      initial_world: initial_world,
      bounds: bounds,
      initial_bounds: bounds,
      noise_power: clamp(Keyword.get(opts, :noise_power, @defaults.noise_power), 0.0, 1.0),
      tx_power: clamp(Keyword.get(opts, :tx_power, @defaults.tx_power), 0, 30),
      link_budget: normalize_link_budget(Keyword.get(opts, :link_budget, @defaults.link_budget)),
      tx_gain_dbi: normalize_antenna_gain(Keyword.get(opts, :tx_gain_dbi)),
      rx_gain_dbi: normalize_antenna_gain(Keyword.get(opts, :rx_gain_dbi)),
      delay_scale: normalize_delay_scale(Keyword.get(opts, :delay_scale)),
      carrier_freq_hz: normalize_carrier_freq(Keyword.get(opts, :carrier_freq_hz)),
      sample_rate: normalize_sample_rate(Keyword.get(opts, :sample_rate)),
      modulation: normalize_modulation(Keyword.get(opts, :modulation)),
      noise_figure_db:
        normalize_noise_term(
          Keyword.get(opts, :noise_figure_db),
          @defaults.noise_figure_db,
          Physics.noise_figure_range()
        ),
      bandwidth_hz:
        normalize_noise_term(
          Keyword.get(opts, :bandwidth_hz),
          @defaults.bandwidth_hz,
          Physics.bandwidth_range()
        ),
      cable_loss_db:
        normalize_noise_term(
          Keyword.get(opts, :cable_loss_db),
          @defaults.cable_loss_db,
          Physics.cable_loss_range()
        ),
      # Channel passthroughs (WebSocket subscribe parity with POST
      # /api/simulate): forwarded to every frame render. Defaults match
      # Chronos.Channel (geometric channel, 2 bounces, knife-edge
      # diffraction); the scenario's implied channel model still applies
      # unless the caller pinned one explicitly.
      model_version: Version.from_opts(opts),
      channel_model: normalize_channel_model(opts),
      max_bounces: normalize_max_bounces(Keyword.get(opts, :max_bounces)),
      diffraction_model: normalize_diffraction_model(Keyword.get(opts, :diffraction_model)),
      owner: Keyword.get(opts, :owner),
      started_at: System.monotonic_time()
    }

    if is_pid(state.owner), do: Process.monitor(state.owner)

    :telemetry.execute(
      [:chronos, :session, :start],
      %{system_time: System.system_time()},
      %{scenario: state.scenario, session: self(), custom_world: state.custom_world}
    )

    {:ok, put_scene_baseline(state)}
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
    {:reply, render_selected_frame(state), state}
  end

  def handle_call(:step, _from, state) do
    next = advance(state)

    case render_selected_frame(next) do
      {:ok, frame} -> {:reply, {:ok, frame}, next}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:spatial_selection, tick}, _from, state) do
    if tick == state.tick do
      {:reply, {:ok, {state.world, observation_opts(state, nil)}}, state}
    else
      {:reply, {:error, :stale_spatial_selection}, state}
    end
  end

  def handle_call(:snapshot, _from, state), do: {:reply, {:ok, capture(state)}, state}

  def handle_call(:scene_baseline, _from, state),
    do: {:reply, {:ok, state.scene_baseline}, state}

  def handle_call(
        {:restore_snapshot,
         %{
           tick: tick,
           world: %World{},
           bounds: %{},
           held_nodes: held_nodes,
           custom_world: custom?
         } = snapshot},
        _from,
        state
      )
      when is_integer(tick) and tick >= 0 and tick <= state.tick and is_list(held_nodes) and
             is_boolean(custom?) do
    projected = advance_to(capture(snapshot), motion_scenario(state), state.tick)
    {:reply, {:ok, projected.world}, Map.merge(state, projected)}
  end

  def handle_call({:restore_snapshot, _snapshot}, _from, state),
    do: {:reply, {:error, :invalid_snapshot}, state}

  def handle_call({:capture_project, requested}, _from, state) do
    reply =
      with {:ok, receiver} <- project_receiver(state, requested),
           {:ok, observation} <- render_observation(state, receiver) do
        opts = state |> effective_render_settings() |> RunState.render_opts()
        settings = struct!(RunState, [scenario: state.scenario] ++ opts)
        checkpoint = Map.take(state, @project_checkpoint_keys)
        {:ok, {settings, checkpoint, receiver, observation}}
      end

    {:reply, reply, state}
  end

  def handle_call({operation, tick, requested}, _from, state)
      when operation in [:observe_project, :observe_world_project] do
    if is_integer(tick) and tick >= state.tick and tick <= RunState.max_tick() do
      target = advance_session_to(state, tick)

      with {:ok, receiver} <- project_receiver(target, requested),
           {:ok, observation} <- project_observation(operation, target, receiver) do
        {:reply, {:ok, observation}, target}
      else
        error -> {:reply, error, state}
      end
    else
      {:reply, {:error, :invalid_tick}, state}
    end
  end

  def handle_call(:reset, _from, state) do
    reset = %{
      state
      | tick: state.initial_tick,
        world: state.initial_world,
        bounds: state.initial_bounds,
        custom_world: state.baseline_custom_world,
        held_nodes: [],
        project_receiver: receiver_if_present(state.initial_world, state.project_receiver)
    }

    {:reply, :ok, put_scene_baseline(reset)}
  end

  def handle_call({:update_world, %World{} = world, opts}, _from, state) do
    world = %{world | time_s: state.world.time_s}

    held_nodes =
      Enum.filter(state.held_nodes, &(World.node(state.world, &1) == World.node(world, &1)))

    dropped = if state.baseline_custom_world, do: nil, else: dropped_node(state.world, world)
    held_nodes = if is_nil(dropped), do: held_nodes, else: [dropped | held_nodes]

    # `keep_bounds: true` (add/remove AP) preserves the surveyed floor area
    # exactly: `add_tx` always places inside `state.bounds` and `remove_tx`
    # only removes a node, so recomputing bounds from geometry would only
    # shrink/expand the coverage grid between edits and make the coverage %
    # incomparable across adds/removes.
    bounds =
      if Keyword.get(opts, :keep_bounds, false),
        do: state.bounds,
        else: Scene.bounds(world)

    {:reply, :ok,
     %{
       state
       | world: world,
         bounds: bounds,
         custom_world: true,
         held_nodes: held_nodes
     }}
  end

  def handle_call({:update_world, _world, _opts}, _from, state) do
    {:reply, {:error, :invalid_world}, state}
  end

  def handle_call(:get_world, _from, state) do
    {:reply, {:ok, state.world, state.bounds}, state}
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

  def handle_call({:set_modulation, scheme}, _from, state)
      when scheme in [:auto, :bpsk, :qpsk, :qam16, :qam64] do
    {:reply, :ok, %{state | modulation: scheme}}
  end

  def handle_call({:set_modulation, _value}, _from, state) do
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

  def handle_call({:set_carrier_freq, hz}, _from, state) do
    if Physics.valid_carrier_freq_hz?(hz) do
      {:reply, :ok, %{state | carrier_freq_hz: hz}}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_bandwidth_hz, bandwidth_hz}, _from, state)
      when is_number(bandwidth_hz) do
    if Physics.finite?(bandwidth_hz) do
      {minimum, maximum} = Physics.bandwidth_range()
      bw = clamp(bandwidth_hz * 1.0, minimum, maximum)
      {:reply, :ok, %{state | bandwidth_hz: bw}}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_bandwidth_hz, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_cable_loss_db, loss}, _from, state) when is_number(loss) do
    if Physics.finite?(loss) do
      {minimum, maximum} = Physics.cable_loss_range()
      clamped = clamp(loss * 1.0, minimum, maximum)
      canonical = if clamped == 0.0, do: 0.0, else: clamped
      {:reply, :ok, %{state | cable_loss_db: canonical}}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_cable_loss_db, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_noise_figure_db, nf}, _from, state) when is_number(nf) do
    if Physics.finite?(nf) do
      {minimum, maximum} = Physics.noise_figure_range()
      clamped = clamp(nf * 1.0, minimum, maximum)
      canonical = if clamped == 0.0, do: 0.0, else: clamped
      {:reply, :ok, %{state | noise_figure_db: canonical}}
    else
      {:reply, {:error, :invalid_value}, state}
    end
  end

  def handle_call({:set_noise_figure_db, _value}, _from, state) do
    {:reply, {:error, :invalid_value}, state}
  end

  def handle_call({:set_scenario, scenario, opts}, _from, state) do
    scenario = normalize_scenario(scenario)
    world = Scenario.world(scenario)
    bounds = Scenario.bounds(scenario)

    state =
      if Keyword.get(opts, :reset_channel?, false) do
        settings = RunState.scenario_model_defaults(scenario)
        Map.merge(state, %{settings | channel_model: nil})
      else
        state
      end

    reset = %{
      state
      | scenario: scenario,
        custom_world: false,
        baseline_custom_world: false,
        project_receiver: nil,
        held_nodes: [],
        tick: 0,
        initial_tick: 0,
        world: world,
        initial_world: world,
        bounds: bounds,
        initial_bounds: bounds
    }

    {:reply, :ok, put_scene_baseline(reset)}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, owner, _reason}, %{owner: owner} = state) do
    {:stop, :normal, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp render_selected_frame(state) do
    with {:ok, frame} <- render_frame(state) do
      {:ok, Map.put(frame, :effective_seed, SimFrame.effective_seed(state.seed, state.tick))}
    end
  end

  defp render_frame(state) do
    receiver = receiver_if_present(state.world, state.project_receiver)

    with {:ok, observation} <- render_observation(state, receiver) do
      {:ok, Map.delete(observation.frame, :effective_seed)}
    end
  end

  defp project_observation(:observe_project, state, receiver),
    do: render_observation(state, receiver)

  defp project_observation(:observe_world_project, state, receiver),
    do: {:ok, {state.world, receiver, observation_opts(state, receiver)}}

  defp observation_opts(state, receiver) do
    [bounds: state.bounds, receiver_id: receiver] ++
      RunState.render_opts(effective_render_settings(state))
  end

  defp render_observation(state, receiver) do
    {frame, samples} = SimFrame.frame_and_samples(state.world, observation_opts(state, receiver))

    selected =
      frame
      |> Map.put(:sample_rate, state.sample_rate)
      |> Map.put(:effective_seed, SimFrame.effective_seed(state.seed, state.tick))

    {:ok, %{frame: selected, samples: samples}}
  rescue
    exception ->
      Logger.error(
        "Simulation frame failed: " <>
          Exception.format(:error, exception, __STACKTRACE__)
      )

      {:error, Exception.message(exception)}
  end

  defp effective_render_settings(state), do: Map.merge(state, Map.new(channel_opts(state)))

  defp project_receiver(state, requested) do
    requested = requested || state.project_receiver
    receivers = World.nodes_by_type(state.world, :rx) |> Enum.sort_by(&to_string(&1.id))

    case Enum.find(receivers, &(is_nil(requested) or to_string(&1.id) == to_string(requested))) do
      %World.Node{id: id} -> {:ok, id}
      nil -> {:error, :unknown_receiver}
    end
  end

  defp receiver_if_present(world, id) do
    case World.node(world, id) do
      %World.Node{type: :rx} -> id
      _ -> nil
    end
  end

  defp capture(snapshot),
    do: Map.take(snapshot, [:world, :bounds, :tick, :held_nodes, :custom_world])

  defp put_scene_baseline(state), do: Map.put(state, :scene_baseline, capture(state))

  defp motion_scenario(state), do: if(state.baseline_custom_world, do: nil, else: state.scenario)

  defp advance(state) do
    scenario = motion_scenario(state)
    selected = advance_snapshot(capture(state), scenario)
    baseline = advance_snapshot(state.scene_baseline, scenario)

    state
    |> Map.merge(selected)
    |> Map.put(:scene_baseline, baseline)
  end

  defp advance_snapshot(snapshot, scenario) do
    moved = Scenario.advance_tick(snapshot.world, scenario)

    world =
      Enum.reduce(snapshot.held_nodes, moved, fn id, world ->
        case World.node(snapshot.world, id) do
          %World.Node{} = node -> World.add_node(world, node)
          nil -> world
        end
      end)

    tick = snapshot.tick + 1

    world =
      Enum.reduce(snapshot.world.nodes, world, fn
        {_id, %World.Node{waypoints: [_ | _] = route} = node}, moved ->
          {pos, vel} = WaypointMotion.at(route, tick)
          World.add_node(moved, %{node | pos: pos, vel: vel})

        _, moved ->
          moved
      end)

    %{snapshot | tick: tick, world: world}
  end

  defp advance_session_to(%{tick: tick} = state, tick), do: state

  defp advance_session_to(state, tick), do: state |> advance() |> advance_session_to(tick)

  defp advance_to(%{tick: tick} = snapshot, _scenario, tick), do: snapshot

  defp advance_to(snapshot, scenario, tick),
    do: snapshot |> advance_snapshot(scenario) |> advance_to(scenario, tick)

  @doc false
  # The single node an edit dropped: its position changed and it was left with
  # zero velocity (the drag-commit semantics of `Chronos.SceneEdit`), so later
  # ticks must not move it off the pointer's drop point. Returns nil when the
  # edit touched no node (a wall/material/panel edit, which keeps every node on
  # its scenario kinematics), when several nodes changed (undo/load/snapshot
  # replaces), or when the moved node kept a non-zero velocity (an undo that
  # restores a node's kinematics must resume them, not pin it).
  @spec dropped_node(World.t(), World.t()) :: term() | nil
  def dropped_node(%World{} = before, %World{} = edited) do
    ids =
      MapSet.union(MapSet.new(Map.keys(before.nodes)), MapSet.new(Map.keys(edited.nodes)))

    changed =
      ids
      |> Enum.filter(fn id ->
        World.node(before, id) != World.node(edited, id)
      end)
      |> Enum.sort()

    case changed do
      [id] ->
        case World.node(edited, id) do
          # A zero velocity (either signed zero) means the pointer dropped it.
          %World.Node{vel: vel, waypoints: nil} -> if vel == {0.0, 0.0, 0.0}, do: id, else: nil
          %World.Node{} -> nil
          nil -> nil
        end

      _none_or_many ->
        nil
    end
  end

  defp normalize_scenario(scenario) do
    id = to_string(scenario)
    if id in Scenario.ids(), do: id, else: Scenario.default_id()
  end

  # The effective channel model for a session: an explicit `:channel_model`
  # start option wins; otherwise the scenario implies one
  # (`statistical_tdl` -> `{:statistical, :indoor_a}`, everything else
  # geometric), matching how POST /api/simulate appends
  # `Scenario.channel_opts/1` after its render opts.
  defp channel_opts(state) do
    case state.channel_model do
      nil ->
        Keyword.put_new(
          Scenario.channel_opts(state.scenario),
          :channel_model,
          @defaults.channel_model
        )

      model ->
        [channel_model: model]
    end
  end

  defp normalize_channel_model(opts) do
    case Keyword.fetch(opts, :channel_model) do
      {:ok, :geometric} ->
        :geometric

      {:ok, {:statistical, profile}} when profile in @channel_model_profiles ->
        {:statistical, profile}

      {:ok, _other} ->
        nil

      :error ->
        nil
    end
  end

  defp normalize_max_bounces(value) when is_integer(value) and value >= 1 and value <= 4,
    do: value

  defp normalize_max_bounces(_value), do: @defaults.max_bounces

  defp normalize_diffraction_model(model) when model in @diffraction_models, do: model
  defp normalize_diffraction_model(_model), do: @defaults.diffraction_model

  defp normalize_seed(value) do
    case Options.validate_seed_value(value) do
      {:ok, seed} -> seed
      {:error, _reason} -> @defaults.seed
    end
  end

  defp normalize_link_budget(mode) when mode in @link_budget_modes, do: mode
  defp normalize_link_budget(_mode), do: @defaults.link_budget

  # Like the other render options, an invalid start option falls back to the
  # default (0 dBi); runtime changes go through set_*_gain_dbi/2, which reject
  # them. Valid values are clamped to the shared interactive range.
  defp normalize_antenna_gain(value) do
    if is_number(value) and Physics.finite?(value) do
      {minimum, maximum} = Physics.antenna_gain_range()
      clamped = clamp(value * 1.0, minimum, maximum)
      if clamped == 0.0, do: 0.0, else: clamped
    else
      @defaults.tx_gain_dbi
    end
  end

  defp normalize_noise_term(value, default, {minimum, maximum}) when is_number(value) do
    if Physics.finite?(value) and value >= minimum and value <= maximum,
      do: value * 1.0,
      else: default
  end

  defp normalize_noise_term(_value, default, _range), do: default

  defp normalize_delay_scale(value) do
    if StatisticalTDL.valid_delay_scale?(value) do
      value * 1.0
    else
      @defaults.delay_scale
    end
  end

  defp normalize_carrier_freq(hz) do
    if Physics.valid_carrier_freq_hz?(hz), do: hz, else: @defaults.carrier_freq_hz
  end

  # Like the other render options, an invalid start option falls back to the
  # default; runtime changes go through set_sample_rate/2, which rejects them.
  defp normalize_sample_rate(value) do
    if SampleRate.valid?(value) do
      value * 1.0
    else
      @defaults.sample_rate
    end
  end

  defp normalize_modulation(scheme) when scheme in [:auto, :bpsk, :qpsk, :qam16, :qam64],
    do: scheme

  defp normalize_modulation(_scheme), do: @defaults.modulation
end
