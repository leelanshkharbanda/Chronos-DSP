defmodule ChronosWeb.SimLive do
  @moduledoc """
  Live, browser-driven view of one propagation simulation session.

  Each connected browser owns a supervised `Chronos.SimServer`. The page pushes
  complete frames to two hooks: a canvas scene renderer and an ECharts telemetry
  panel.
  """

  use ChronosWeb, :live_view

  import ChronosWeb.SimComponents

  require Logger

  alias Chronos.Channel.StatisticalTDL
  alias Chronos.DSP
  alias Chronos.Material
  alias Chronos.PanelEdit
  alias Chronos.Scenario
  alias Chronos.SceneEdit
  alias Chronos.SceneSnapshot
  alias Chronos.SceneStore
  alias Chronos.SimFrame
  alias Chronos.SimServer
  alias Chronos.SimSupervisor
  alias Chronos.World
  alias ChronosWeb.ApiParams

  @seed ApiParams.default_seed()
  @default_speed_ms 100
  @default_noise_power 0.01
  @default_tx_power ApiParams.default_tx_power()
  # Undo history depth (#37): pre-edit worlds, newest first; the oldest entry
  # drops once the stack exceeds the cap.
  @undo_depth 50

  @speeds [
    %{label: "0.5×", ms: 200},
    %{label: "1×", ms: 100},
    %{label: "2×", ms: 50},
    %{label: "5×", ms: 20}
  ]

  @noise_levels [
    %{label: "Off", value: 0.0},
    %{label: "Low", value: 0.01},
    %{label: "Medium", value: 0.05},
    %{label: "High", value: 0.15}
  ]

  @speed_values Enum.map(@speeds, & &1.ms)
  @noise_values Enum.map(@noise_levels, & &1.value)

  @impl true
  def mount(_params, _session, socket) do
    scenario = Scenario.default_id()
    link_budget = ApiParams.default_link_budget()
    delay_scale = StatisticalTDL.default_delay_scale()
    sample_rate = ApiParams.default_sample_rate()
    tx_gain_dbi = ApiParams.default_antenna_gain()
    rx_gain_dbi = ApiParams.default_antenna_gain()
    profile = Scenario.statistical_profile()

    initial_opts = [
      speed_ms: @default_speed_ms,
      noise_power: @default_noise_power,
      tx_power: @default_tx_power,
      link_budget: link_budget,
      tx_gain_dbi: tx_gain_dbi,
      rx_gain_dbi: rx_gain_dbi,
      delay_scale: delay_scale,
      sample_rate: sample_rate
    ]

    frame = build_frame(scenario, initial_opts)

    socket =
      assign(socket,
        frame: frame,
        scenario: scenario,
        scenarios: Scenario.list(),
        speed_ms: @default_speed_ms,
        speeds: @speeds,
        noise_power: @default_noise_power,
        noise_levels: @noise_levels,
        tx_power: @default_tx_power,
        link_budget: link_budget,
        link_budget_modes: ApiParams.link_budget_modes(),
        tx_gain_dbi: tx_gain_dbi,
        rx_gain_dbi: rx_gain_dbi,
        antenna_gain_range: ApiParams.antenna_gain_range(),
        sample_rate: sample_rate,
        sample_rates: ApiParams.sample_rate_presets(),
        delay_scale: delay_scale,
        delay_scale_range: ApiParams.delay_scale_range(),
        tdl_profile: profile,
        tdl_rms_delay_spread_ns: StatisticalTDL.rms_delay_spread_ns(profile),
        materials: Material.list(),
        panel: panel_view(frame, @default_tx_power),
        running: false,
        snap_to_grid: false,
        # Canvas projection (#71): top-down stays the default; the toggle
        # pushes the mode to the SimCanvas hook, which owns the drawing.
        view_mode: "top_down",
        sim: nil,
        sim_ref: nil,
        error: nil,
        # Per-field validation messages, keyed by field id ("tx_power",
        # "delay_scale", "node_z:tx1", ...). The same error channel as the
        # banner, narrowed to the field that rejected the input.
        field_errors: %{},
        nif_loaded: DSP.nif_loaded?(),
        # Scene save/load + dirty state (#36). The baseline starts at the
        # starting scenario world and is replaced on save/load/reset.
        scenes: scene_names(),
        max_scenes: SceneStore.max_scenes(),
        scene_name_input: "",
        scene_message: nil,
        scene_baseline: SceneSnapshot.from_world(Scenario.world(scenario)),
        scene_dirty: false,
        # Undo/reset + export (#37). `undo_stack` holds pre-edit worlds
        # (newest first, capped at @undo_depth); `saved_world` is the
        # restorable world behind the normalized dirty baseline (last
        # save/load/reset); `custom_world` mirrors SimServer's edited-world
        # flag for the export note; `export_menu_open` toggles the CSV menu.
        undo_stack: [],
        saved_world: Scenario.world(scenario),
        custom_world: false,
        export_menu_open: false
      )

    if connected?(socket) do
      case start_sim(scenario, initial_opts) do
        {:ok, pid} ->
          ref = Process.monitor(pid)
          send(self(), :tick)
          {:ok, assign(socket, sim: pid, sim_ref: ref, running: true)}

        {:error, reason} ->
          {:ok,
           socket
           |> put_error("Could not start the simulation: #{inspect(reason)}")
           |> assign(running: false)}
      end
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_info(:tick, socket) do
    socket =
      if socket.assigns.sim && socket.assigns.running do
        case safe_next_frame(socket.assigns.sim) do
          {:ok, frame} ->
            socket
            |> put_frame(frame)
            |> push_event("sim_frame", frame)

          {:error, reason} ->
            socket
            |> assign(running: false)
            |> put_error("Simulation error: #{reason}")
        end
      else
        socket
      end

    Process.send_after(self(), :tick, socket.assigns.speed_ms)
    {:noreply, socket}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{assigns: %{sim_ref: ref}} = socket) do
    message =
      case reason do
        :normal -> nil
        :shutdown -> nil
        {:shutdown, _} -> nil
        other -> "Simulation stopped: #{inspect(other)}"
      end

    socket = assign(socket, sim: nil, sim_ref: nil, running: false)
    {:noreply, if(message, do: put_error(socket, message), else: socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("toggle", _params, socket) do
    if socket.assigns.sim do
      {:noreply, assign(socket, running: !socket.assigns.running, error: nil)}
    else
      {:noreply, restart_simulation(socket, true)}
    end
  end

  def handle_event("step", _params, socket) do
    if socket.assigns.sim do
      case safe_next_frame(socket.assigns.sim) do
        {:ok, frame} ->
          {:noreply,
           socket
           |> put_frame(frame)
           |> push_event("sim_frame", frame)}

        {:error, reason} ->
          {:noreply, put_error(socket, "Simulation error: #{reason}")}
      end
    else
      {:noreply, restart_simulation(socket, socket.assigns.running)}
    end
  end

  def handle_event("reset", _params, socket) do
    {:noreply, reset_simulation(socket)}
  end

  # -- Undo/reset + export (#37) ---------------------------------------------
  # Undo-only for v1 (redo deferred). The stack holds pre-edit worlds pushed
  # by commit_world/4; popping one restores it through SimServer.update_world/2
  # and re-renders through the normal sim_frame flow. The Undo button and the
  # UndoKeys hook (Ctrl/Cmd+Z) push this same event.
  #
  # Undo re-renders with current_frame/1, NOT next_frame/1: advancing the
  # simulation would mutate the very world the panel describes, so the dirty
  # state would be derived from a world the user no longer sees. The dirty dot
  # is then re-derived from the world the simulation actually holds (below).

  def handle_event("undo", _params, socket) do
    case {socket.assigns.sim, socket.assigns.undo_stack} do
      {pid, [world | rest]} when is_pid(pid) ->
        case SimServer.update_world(pid, world) do
          :ok ->
            socket = assign(socket, undo_stack: rest)

            case safe_current_frame(pid) do
              {:ok, frame} ->
                {:noreply,
                 socket
                 |> put_frame(frame)
                 |> push_event("sim_frame", frame)
                 |> refresh_scene_dirty_from_sim(pid)}

              {:error, reason} ->
                {:noreply, assign(socket, error: "Simulation error: #{reason}")}
            end

          {:error, reason} ->
            Logger.warning("Undo failed: #{inspect(reason)}")
            {:noreply, socket}
        end

      _ ->
        {:noreply, socket}
    end
  end

  # "Revert to saved" restores the last saved/loaded snapshot — the restorable
  # `saved_world`, NOT the normalized dirty baseline (which has no velocities).
  # A no-op while clean: there is nothing to revert.
  def handle_event("revert_to_saved", _params, socket) do
    cond do
      is_nil(socket.assigns.sim) ->
        {:noreply, socket}

      not socket.assigns.scene_dirty ->
        {:noreply, socket}

      true ->
        revert_to_saved(socket, socket.assigns.sim, socket.assigns.saved_world)
    end
  end

  def handle_event("toggle_export_menu", _params, socket) do
    {:noreply, assign(socket, export_menu_open: !socket.assigns.export_menu_open)}
  end

  # Click-away and Escape close the export menu; the JS command that sends
  # this event also returns focus to the trigger.
  def handle_event("close_export_menu", _params, socket) do
    {:noreply, assign(socket, export_menu_open: false)}
  end

  def handle_event("toggle_snap", _params, socket) do
    enabled = !socket.assigns.snap_to_grid

    {:noreply,
     socket
     |> assign(snap_to_grid: enabled)
     |> push_event("snap_state", %{enabled: enabled})}
  end

  # Canvas projection toggle (#71, 3D in #72). The hooks are
  # phx-update="ignore", so the mode travels as a push_event after mount
  # (data-view seeds the first draw). "three_d" is a viewer only: the
  # ThreeScene hook gates on WebGL2 and keeps Canvas 2D as the fallback.
  def handle_event("view_mode", %{"mode" => mode}, socket)
      when mode in ["top_down", "isometric", "three_d"] do
    {:noreply,
     socket
     |> assign(view_mode: mode)
     |> push_event("view_mode", %{mode: mode})}
  end

  def handle_event("commit_geometry", params, socket) when is_map(params) do
    case socket.assigns.sim do
      nil -> {:noreply, socket}
      pid -> commit_geometry(pid, params, socket)
    end
  end

  # Speed/noise are segmented buttons over fixed option sets, not free numeric
  # fields: there is no range to clamp into and no field to annotate, so an
  # unsupported payload can only come from a tampered or stale client. It is
  # logged rather than swallowed, and the selection stays as it was.
  def handle_event("speed", %{"ms" => ms}, socket) when is_binary(ms) do
    with {value, ""} when value in @speed_values <- Integer.parse(ms) do
      if socket.assigns.sim, do: SimServer.set_tick_ms(socket.assigns.sim, value)
      {:noreply, assign(socket, speed_ms: value)}
    else
      _ ->
        Logger.warning("Ignoring unsupported speed value")
        {:noreply, socket}
    end
  end

  def handle_event("noise", %{"value" => value}, socket) when is_binary(value) do
    with {noise, ""} when noise in @noise_values <- Float.parse(value) do
      apply_render_option(socket, [noise_power: noise], &SimServer.set_noise_power(&1, noise))
    else
      _ ->
        Logger.warning("Ignoring unsupported noise level")
        {:noreply, socket}
    end
  end

  def handle_event("scenario", %{"id" => id}, socket) do
    if id in Scenario.ids() do
      socket =
        case socket.assigns.sim do
          nil ->
            apply_nil_sim_scenario(socket, id)

          pid ->
            :ok = SimServer.set_scenario(pid, id)

            case safe_next_frame(pid) do
              {:ok, frame} ->
                socket
                |> assign(scenario: id, custom_world: false)
                |> put_frame(frame)
                |> push_event("sim_frame", frame)
                |> set_scene_baseline(Scenario.world(id))

              {:error, reason} ->
                assign(socket,
                  scenario: id,
                  custom_world: false,
                  error: "Simulation error: #{reason}"
                )
            end
        end

      {:noreply, socket}
    else
      # A closed scenario list: unknown ids can only come from a stale or
      # tampered client, and there is no numeric range to clamp.
      Logger.warning("Ignoring unknown scenario id")
      {:noreply, socket}
    end
  end

  # -- Editing panel (#35): every value is re-validated server-side ---------

  def handle_event("set_tx_power", %{"value" => value}, socket) when is_binary(value) do
    case parse_clamped(
           value,
           ApiParams.tx_power_range(),
           &ApiParams.validate_tx_power/1,
           &Integer.parse/1
         ) do
      {:ok, tx_power, note} ->
        socket
        |> put_field_error("tx_power", note)
        |> apply_render_option(
          [tx_power: tx_power, panel: %{socket.assigns.panel | tx_power: tx_power}],
          &SimServer.set_tx_power(&1, tx_power)
        )

      {:error, message} ->
        {:noreply, put_field_error(socket, "tx_power", message)}
    end
  end

  # Link-budget mode (#63): a render option, validated server-side. There is no
  # numeric range to clamp (it is a closed enum), so an invalid value keeps the
  # current selection and only the validator's message is surfaced.
  def handle_event("link_budget", %{"value" => value}, socket) when is_binary(value) do
    case ApiParams.validate_link_budget(value) do
      {:ok, mode} ->
        apply_render_option(socket, [link_budget: mode], &SimServer.set_link_budget(&1, mode))

      {:error, message} ->
        {:noreply, put_field_error(socket, "link_budget", message)}
    end
  end

  # Antenna gains (#70): render options like link_budget, validated server-side
  # against the shared range. They only matter in physical/absolute mode (the
  # sliders are disabled in normalized mode) but are kept across mode switches.
  # A valid change re-renders immediately through SimServer so the frame
  # metrics and the slider readout agree even while paused.
  def handle_event("set_tx_gain", %{"value" => value}, socket) when is_binary(value),
    do: apply_antenna_gain(socket, :tx_gain_dbi, value, &ApiParams.validate_tx_gain/1)

  def handle_event("set_rx_gain", %{"value" => value}, socket) when is_binary(value),
    do: apply_antenna_gain(socket, :rx_gain_dbi, value, &ApiParams.validate_rx_gain/1)

  # Sample rate (#68): a render option, validated server-side against the
  # shared range. Out-of-range values clamp to the nearest supported rate and
  # the validator's message is shown next to the select. Higher rates resolve
  # multipath delays into distinct taps, but a fixed-length block then covers a
  # shorter time span and the NIF does proportionally more work per second of
  # signal.
  def handle_event("sample_rate", %{"value" => value}, socket) when is_binary(value) do
    case parse_clamped(value, ApiParams.sample_rate_range(), &ApiParams.validate_sample_rate/1) do
      {:ok, rate, note} ->
        socket
        |> put_field_error("sample_rate", note)
        |> apply_render_option([sample_rate: rate], &SimServer.set_sample_rate(&1, rate))

      {:error, message} ->
        {:noreply, put_field_error(socket, "sample_rate", message)}
    end
  end

  # Statistical TDL delay scale (#65): a render option on the statistical
  # scenario, validated server-side against the shared range. The scaling is
  # illustrative time scaling, not a calibration. Out-of-range values clamp to
  # the bound with the validator's message; the control only exists on the
  # statistical scenario, so an event arriving for another scenario is a stale
  # client message with no field to report on.
  def handle_event("delay_scale", %{"value" => value}, socket) when is_binary(value) do
    if socket.assigns.scenario == "statistical_tdl" do
      case parse_clamped(value, ApiParams.delay_scale_range(), &ApiParams.validate_delay_scale/1) do
        {:ok, scale, note} ->
          socket
          |> put_field_error("delay_scale", note)
          |> apply_render_option([delay_scale: scale], &SimServer.set_delay_scale(&1, scale))

        {:error, message} ->
          {:noreply, put_field_error(socket, "delay_scale", message)}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("set_wall_attenuation", %{"id" => id, "value" => value}, socket)
      when is_binary(id) and is_binary(value) do
    apply_float_panel_edit(
      socket,
      "wall_att-#{id}",
      value,
      ApiParams.attenuation_range(),
      &ApiParams.validate_attenuation/1,
      fn world, db -> PanelEdit.set_wall_attenuation(world, id, db) end
    )
  end

  # Auto checkbox: checked clears the override to nil (use the material);
  # unchecked seeds the override with the material's reflection loss so the
  # slider starts at the material's value. Unchecked checkboxes submit no
  # "auto" field, so a missing value means false.
  def handle_event("set_wall_auto", %{"id" => id} = params, socket) when is_binary(id) do
    auto? = Map.get(params, "auto", "false") in ["true", "on"]

    apply_panel_edit(socket, fn world, _bounds ->
      db = if auto?, do: nil, else: material_reflection_db(world, id)
      PanelEdit.set_wall_attenuation(world, id, db)
    end)
  end

  def handle_event("set_node_z", %{"id" => id, "value" => value}, socket)
      when is_binary(id) and is_binary(value) do
    apply_float_panel_edit(
      socket,
      "node_z-#{id}",
      value,
      ApiParams.z_range(),
      &ApiParams.validate_z/1,
      fn world, z -> PanelEdit.set_node_z(world, id, z) end
    )
  end

  def handle_event("set_wall_z", %{"id" => id, "value" => value}, socket)
      when is_binary(id) and is_binary(value) do
    apply_float_panel_edit(
      socket,
      "wall_z-#{id}",
      value,
      ApiParams.z_range(),
      &ApiParams.validate_z/1,
      fn world, z -> PanelEdit.set_wall_z(world, id, z) end
    )
  end

  # Material picker: a closed catalogue, so there is no numeric range to
  # clamp; an unknown id keeps the wall's material and surfaces the
  # validator's message on the wall's field row.
  def handle_event("set_wall_material", %{"id" => id, "value" => value}, socket)
      when is_binary(id) do
    case ApiParams.validate_material(value) do
      {:ok, material} ->
        apply_panel_edit(
          socket,
          fn world, _bounds ->
            PanelEdit.set_wall_material(world, id, material)
          end,
          "material-#{id}"
        )

      {:error, message} ->
        {:noreply, put_field_error(socket, "material-#{id}", message)}
    end
  end

  def handle_event("add_wall", _params, socket) do
    apply_panel_edit(socket, fn world, bounds -> PanelEdit.add_wall(world, bounds) end)
  end

  def handle_event("remove_wall", %{"id" => id}, socket) when is_binary(id) do
    apply_panel_edit(socket, fn world, _bounds -> PanelEdit.remove_wall(world, id) end)
  end

  # -- Scene save/load (#36) ------------------------------------------------
  # The LiveView is server-side, so it calls Chronos.SceneStore directly
  # rather than HTTP-looping through /api/scenes: same validation, caps and
  # oldest-first eviction, without a network round-trip to itself. The JSON
  # controllers remain the public API surface. Scene names are validated
  # server-side by SceneStore (traversal-safe, <= 64 chars); client input is
  # never trusted.

  def handle_event("set_scene_name", %{"name" => name}, socket) when is_binary(name) do
    {:noreply, assign(socket, scene_name_input: name)}
  end

  def handle_event("save_scene", params, socket) when is_map(params) do
    name =
      case Map.get(params, "name", socket.assigns.scene_name_input) do
        value when is_binary(value) -> String.trim(value)
        _other -> ""
      end

    case socket.assigns.sim do
      nil ->
        {:noreply,
         put_scene_message(socket, :error, "Start the simulation before saving a scene.")}

      pid ->
        case safe_get_world(pid) do
          {:ok, world, _bounds} ->
            save_world_scene(socket, world, name)

          {:error, reason} ->
            {:noreply, put_scene_message(socket, :error, "Could not read the world: #{reason}")}
        end
    end
  end

  def handle_event("load_scene", %{"name" => name}, socket) do
    cond do
      not is_binary(name) ->
        {:noreply, put_scene_message(socket, :error, scene_error_message(:invalid_name))}

      is_nil(socket.assigns.sim) ->
        {:noreply,
         put_scene_message(socket, :error, "Start the simulation before loading a scene.")}

      true ->
        load_world_scene(socket, socket.assigns.sim, name)
    end
  end

  def handle_event("delete_scene", %{"name" => name}, socket) do
    result = if is_binary(name), do: SceneStore.delete(name), else: {:error, :invalid_name}

    socket = assign(socket, scenes: scene_names())

    case result do
      :ok ->
        {:noreply, put_scene_message(socket, :info, "Deleted scene \"#{name}\".")}

      {:error, reason} ->
        {:noreply, put_scene_message(socket, :error, scene_error_message(reason, name))}
    end
  end

  # Last clause: malformed or unknown client events must not kill the session.
  # Log the event name only — never echo untrusted params — so template or
  # protocol mistakes remain visible instead of being silently swallowed.
  def handle_event(event, _params, socket) do
    Logger.warning("Ignoring unsupported or malformed LiveView event: #{inspect(event)}")
    {:noreply, socket}
  end

  @impl true
  def terminate(_reason, socket) do
    if pid = socket.assigns[:sim], do: SimSupervisor.stop_sim(pid)
    :ok
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main id="app-shell" class="shell" phx-hook="UndoKeys">
      <header class="topbar">
        <div class="brand">
          <span class="brand-mark" aria-hidden="true"></span>
          <div>
            <h1>Chronos-DSP</h1>
            <p>Real-time wireless propagation lab</p>
          </div>
        </div>
        <div class="topbar-right">
          <span class={["status", @running && "is-live"]}>
            <span class="status-dot" aria-hidden="true"></span>
            <%= if @running, do: "Live", else: "Paused" %>
          </span>
          <span class={["engine-badge", @nif_loaded && "is-native"]}>
            <%= if @nif_loaded, do: "Native NIF", else: "Reference fallback" %>
          </span>
        </div>
      </header>

      <p :if={@error} class="banner banner-error" role="alert"><%= @error %></p>

      <section class="workspace">
        <div class="workspace-main">
          <.scene_stage
            scenario={@scenario}
            view_mode={@view_mode}
            snap_to_grid={@snap_to_grid}
            tick={@frame.tick}
          />
          <.stats_strip frame={@frame} />
          <.telemetry_panel />
        </div>

        <aside class="side">
          <.controls_panel
            field_errors={@field_errors}
            running={@running}
            speed_ms={@speed_ms}
            speeds={@speeds}
            noise_power={@noise_power}
            noise_levels={@noise_levels}
            scenario={@scenario}
            scenarios={@scenarios}
            delay_scale={@delay_scale}
            delay_scale_range={@delay_scale_range}
            tdl_profile={@tdl_profile}
            tdl_rms_delay_spread_ns={@tdl_rms_delay_spread_ns}
            sample_rate={@sample_rate}
            sample_rates={@sample_rates}
            link_budget={@link_budget}
            link_budget_modes={@link_budget_modes}
            tx_gain_dbi={@tx_gain_dbi}
            rx_gain_dbi={@rx_gain_dbi}
            antenna_gain_range={@antenna_gain_range}
            frame={@frame}
            undo_stack={@undo_stack}
            scene_dirty={@scene_dirty}
            snap_to_grid={@snap_to_grid}
            custom_world={@custom_world}
            export_menu_open={@export_menu_open}
            export_links={export_links(assigns)}
          />
          <.scenes_panel
            scenes={@scenes}
            max_scenes={@max_scenes}
            scene_dirty={@scene_dirty}
            scene_name_input={@scene_name_input}
            scene_message={@scene_message}
          />
          <.editing_panel panel={@panel} materials={@materials} field_errors={@field_errors} />
        </aside>
      </section>

      <footer class="footer">
        <span><%= view_footer(@view_mode) %></span>
        <span><%= scenario_description(@scenario) %></span>
      </footer>
    </main>
    """
  end

  defp build_frame(scenario, opts) do
    scenario
    |> Scenario.world()
    |> SimFrame.from_world(
      [
        tick: 0,
        seed: @seed,
        bounds: Scenario.bounds(scenario),
        sample_rate: Keyword.fetch!(opts, :sample_rate),
        noise_power: Keyword.fetch!(opts, :noise_power),
        tx_power: Keyword.fetch!(opts, :tx_power),
        link_budget: Keyword.fetch!(opts, :link_budget),
        tx_gain_dbi: Keyword.fetch!(opts, :tx_gain_dbi),
        rx_gain_dbi: Keyword.fetch!(opts, :rx_gain_dbi),
        delay_scale: Keyword.fetch!(opts, :delay_scale)
      ] ++ Scenario.channel_opts(scenario)
    )
  end

  defp start_sim(scenario, opts) do
    SimSupervisor.start_sim(
      scenario: scenario,
      seed: @seed,
      tick_ms: Keyword.fetch!(opts, :speed_ms),
      noise_power: Keyword.fetch!(opts, :noise_power),
      tx_power: Keyword.fetch!(opts, :tx_power),
      link_budget: Keyword.fetch!(opts, :link_budget),
      tx_gain_dbi: Keyword.fetch!(opts, :tx_gain_dbi),
      rx_gain_dbi: Keyword.fetch!(opts, :rx_gain_dbi),
      delay_scale: Keyword.fetch!(opts, :delay_scale),
      sample_rate: Keyword.fetch!(opts, :sample_rate),
      owner: self()
    )
  end

  defp sim_opts(assigns) do
    [
      speed_ms: assigns.speed_ms,
      noise_power: assigns.noise_power,
      tx_power: assigns.tx_power,
      link_budget: assigns.link_budget,
      tx_gain_dbi: assigns.tx_gain_dbi,
      rx_gain_dbi: assigns.rx_gain_dbi,
      delay_scale: assigns.delay_scale,
      sample_rate: assigns.sample_rate
    ]
  end

  # Assigns a fresh frame and rebuilds the editing-panel view model from it
  # (the frame already carries every node/wall property the panel displays).
  defp put_frame(socket, frame) do
    assign(socket,
      frame: frame,
      panel: panel_view(frame, socket.assigns.tx_power),
      error: nil
    )
  end

  defp panel_view(frame, tx_power) do
    %{
      tx_power: tx_power,
      nodes:
        Enum.map(frame.nodes, fn node ->
          %{id: node.id, type: node.type, z: Enum.at(node.pos, 2)}
        end),
      walls: Enum.map(frame.walls, &panel_wall/1),
      wall_count: length(frame.walls),
      max_walls: PanelEdit.max_walls()
    }
  end

  defp panel_wall(wall) do
    material = Material.get(wall.material)
    zs = Enum.map(wall.vertices, &Enum.at(&1, 2))
    z = if zs == [], do: 0.0, else: Enum.sum(zs) / length(zs)

    %{
      id: wall.id,
      material: wall.material,
      auto: is_nil(wall.attenuation_db),
      attenuation_db: wall.attenuation_db,
      display_attenuation: wall.attenuation_db || material.reflection_loss_db,
      material_reflection_db: material.reflection_loss_db,
      z: z
    }
  end

  # Export CSV menu links (#37). The existing /api/export endpoints are
  # SCENARIO-based: they re-simulate the built-in scenario from tick 0 at
  # 0.1 s/tick, so an edited custom world cannot be expressed through them.
  # The links carry the live scenario/seed/tx_power/sample_rate and the current
  # tick; the menu warns when the world is custom and notes the API's fixed
  # noise power (0.01) and that sample rate follows the live setting.
  defp export_links(assigns) do
    base = %{
      "scenario" => assigns.scenario,
      "seed" => @seed,
      "tx_power" => assigns.tx_power,
      "sample_rate" => sample_rate_value(assigns.sample_rate),
      "link_budget" => assigns.link_budget,
      "tx_gain_dbi" => assigns.tx_gain_dbi,
      "rx_gain_dbi" => assigns.rx_gain_dbi
    }

    tick = assigns.frame.tick

    [
      %{
        label: "Metrics (current tick)",
        file: "metrics.csv",
        href:
          "/api/export/metrics?" <>
            URI.encode_query(Map.merge(base, %{"ticks" => tick, "version" => 2}))
      },
      %{
        label: "History (ticks 0–100)",
        file: "history.csv",
        href:
          "/api/export/history?" <>
            URI.encode_query(
              Map.merge(base, %{"from" => 0, "to" => 100, "step" => 1, "version" => 2})
            )
      },
      %{
        label: "Samples (current tick)",
        file: "samples.csv",
        href:
          "/api/export/samples?" <>
            URI.encode_query(Map.merge(base, %{"ticks" => tick, "limit" => 128}))
      }
    ]
  end

  defp apply_float_panel_edit(socket, field, raw_value, range, validator, edit) do
    case parse_clamped(raw_value, range, validator) do
      {:ok, value, note} ->
        apply_panel_edit(socket, fn world, _bounds -> edit.(world, value) end, field, note)

      {:error, message} ->
        {:noreply, put_field_error(socket, field, message)}
    end
  end

  # Parses a form string, validates it, and clamps an out-of-range number to
  # the bound. Returns `{:ok, value, note}` where `note` is the validator's own
  # message when the input had to be clamped (nil when it was accepted as-is),
  # or `{:error, message}` when the input is not a number at all. `parser` is
  # `Float.parse/1` by default; integer-only fields pass `Integer.parse/1`.
  defp parse_clamped(raw_value, range, validator, parser \\ &Float.parse/1) do
    case parser.(raw_value) do
      {parsed, ""} ->
        case validator.(parsed) do
          {:ok, value} -> {:ok, value, nil}
          {:error, message} -> {:ok, ApiParams.clamp(parsed, range), message}
        end

      _ ->
        case validator.(raw_value) do
          {:error, message} -> {:error, message}
          {:ok, _value} -> {:error, "invalid value"}
        end
    end
  end

  defp apply_nil_sim_scenario(socket, scenario_id) do
    frame = build_frame(scenario_id, sim_opts(socket.assigns))

    socket
    |> assign(scenario: scenario_id, custom_world: false)
    |> put_frame(frame)
    |> push_event("sim_frame", frame)
    |> set_scene_baseline(Scenario.world(scenario_id))
  end

  # One validated antenna-gain change (#70): the shared API validator rejects
  # out-of-range or non-numeric values, so an out-of-range gain clamps to the
  # shared bound with the validator's message next to the slider, SimServer
  # clamps as defence in depth, and the next frame is pushed so the metrics
  # agree with the readout even while the simulation is paused. In normalized
  # mode the sliders are disabled, so an event there is stale client state with
  # no field to report on.
  defp apply_antenna_gain(socket, key, raw_value, validator) do
    if socket.assigns.link_budget == :normalized do
      {:noreply, socket}
    else
      case parse_clamped(raw_value, ApiParams.antenna_gain_range(), validator) do
        {:ok, gain, note} ->
          socket
          |> put_field_error(Atom.to_string(key), note)
          |> apply_render_option([{key, gain}], &set_antenna_gain(&1, key, gain))

        {:error, message} ->
          {:noreply, put_field_error(socket, Atom.to_string(key), message)}
      end
    end
  end

  defp set_antenna_gain(pid, :tx_gain_dbi, gain), do: SimServer.set_tx_gain_dbi(pid, gain)
  defp set_antenna_gain(pid, :rx_gain_dbi, gain), do: SimServer.set_rx_gain_dbi(pid, gain)

  # One validated render-option change: keep the local assigns in sync, then
  # (with a live simulation) apply the option and push the re-rendered frame so
  # the canvas and readouts update immediately, including while paused.
  defp apply_render_option(socket, assigns, set) do
    socket = assign(socket, assigns)

    case socket.assigns.sim do
      nil ->
        {:noreply, socket}

      pid ->
        :ok = set.(pid)

        case safe_current_frame(pid) do
          {:ok, frame} ->
            {:noreply, socket |> put_frame(frame) |> push_event("sim_frame", frame)}

          {:error, reason} ->
            {:noreply, assign(socket, error: "Simulation error: #{reason}")}
        end
    end
  end

  # One validated panel commit: fetch the live world, apply the pure edit,
  # then share the drag-commit path (undo push, world replace, re-render). A
  # rejected edit (unknown id, invalid value) is reported on the originating
  # field when one is given, so the field row explains itself; on success the
  # field's message is replaced by `note` (the clamp note, or nil to clear it).
  defp apply_panel_edit(socket, edit, field \\ nil, note \\ nil) do
    case socket.assigns.sim do
      nil ->
        {:noreply, socket}

      pid ->
        with {:ok, world, bounds} <- safe_get_world(pid),
             {:ok, updated} <- edit.(world, bounds) do
          case commit_world(socket, pid, world, updated) do
            {:noreply, socket} -> {:noreply, put_field_error(socket, field, note)}
          end
        else
          {:error, reason} ->
            Logger.warning("Rejected panel edit: #{inspect(reason)}")
            {:noreply, put_panel_edit_error(socket, field, reason)}
        end
    end
  end

  # A rejected edit lands on its field when that field is still on screen.
  # An unknown entity has no row left to annotate, so it uses the banner.
  defp put_panel_edit_error(socket, _field, :unknown_entity) do
    put_error(socket, "That element no longer exists in the scene.")
  end

  defp put_panel_edit_error(socket, field, reason),
    do: put_field_error(socket, field, panel_edit_message(reason))

  defp panel_edit_message(:invalid_value), do: "value out of range"
  defp panel_edit_message(:invalid_payload), do: "malformed value"
  defp panel_edit_message(reason), do: "rejected: #{inspect(reason)}"

  # The material's own reflection loss for a wall id (used when the Auto
  # checkbox is unchecked to seed the override slider). Unknown ids fall back
  # to the default material; PanelEdit rejects the unknown id regardless.
  defp material_reflection_db(world, id) do
    case Enum.find(world.walls, fn {wall_id, _wall} -> to_string(wall_id) == id end) do
      {_id, wall} -> Material.for_wall(wall).reflection_loss_db
      nil -> Material.default().reflection_loss_db
    end
  end

  defp safe_next_frame(pid) do
    SimServer.next_frame(pid)
  catch
    :exit, reason ->
      Logger.warning("Simulation call failed: #{inspect(reason)}")
      {:error, "process unavailable"}
  end

  defp safe_current_frame(pid) do
    SimServer.current_frame(pid)
  catch
    :exit, reason ->
      Logger.warning("Simulation call failed: #{inspect(reason)}")
      {:error, "process unavailable"}
  end

  # One commit per drag release: validate server-side (bounds clamp, min wall
  # length, snap), then share the panel-commit path (undo push, world replace,
  # re-render).
  defp commit_geometry(pid, params, socket) do
    with {:ok, world, bounds} <- safe_get_world(pid),
         {:ok, updated} <-
           SceneEdit.apply(world, bounds, params,
             snap: socket.assigns.snap_to_grid,
             grid_step: params["grid_step"]
           ) do
      commit_world(socket, pid, world, updated)
    else
      {:error, reason} ->
        Logger.warning("Rejected geometry commit: #{inspect(reason)}")
        {:noreply, socket}
    end
  end

  # Shared world commit (#37): replace the world through SimServer, push the
  # PRE-EDIT world onto the undo stack (newest first, capped at @undo_depth —
  # the oldest entry drops beyond the cap), mark the session custom, then
  # re-render through the normal sim_frame flow and refresh the dirty dot.
  # Covers drag commits and every panel edit (sliders, z, material,
  # attenuation, add/remove wall). Undo pops the top back through
  # SimServer.update_world/2; redo is deferred.
  defp commit_world(socket, pid, pre_edit, updated) do
    case SimServer.update_world(pid, updated) do
      :ok ->
        socket =
          socket
          |> push_undo(pre_edit)
          |> assign(custom_world: true)

        case safe_next_frame(pid) do
          {:ok, frame} ->
            {:noreply,
             socket
             |> put_frame(frame)
             |> push_event("sim_frame", frame)
             |> refresh_scene_dirty(updated)}

          {:error, reason} ->
            {:noreply, assign(socket, error: "Simulation error: #{reason}")}
        end

      {:error, reason} ->
        Logger.warning("Rejected world update: #{inspect(reason)}")
        {:noreply, socket}
    end
  end

  defp push_undo(socket, world) do
    assign(socket, undo_stack: Enum.take([world | socket.assigns.undo_stack], @undo_depth))
  end

  defp safe_get_world(pid) do
    SimServer.get_world(pid)
  catch
    :exit, reason ->
      Logger.warning("Simulation call failed: #{inspect(reason)}")
      {:error, "process unavailable"}
  end

  # -- Scene save/load helpers (#36) ----------------------------------------

  defp scene_names, do: Enum.map(SceneStore.list(), & &1["name"])

  # Persists the current world under `name`. SceneStore.save overwrites a
  # same-named scene (refreshing its mtime) and enforces every cap. Eviction is
  # detected by diffing the scene-name set before/after (a different name
  # disappeared): overwriting at the cap is not misreported as an eviction, and
  # a total-byte-cap eviction below the count cap is still caught. On success
  # the dirty baseline becomes the saved world.
  defp save_world_scene(socket, world, name) do
    names_before = scene_names()

    case SceneStore.save(World.to_scene(world, name)) do
      :ok ->
        names_after = scene_names()
        evicted? = Enum.any?(names_before, fn n -> n != name and n not in names_after end)

        message =
          "Saved scene \"#{name}\"." <>
            if evicted? do
              " The oldest scene was evicted to make room (capped store)."
            else
              ""
            end

        {:noreply,
         socket
         |> set_scene_baseline(world)
         |> assign(scenes: scene_names(), scene_name_input: "")
         |> put_scene_message(:info, message)}

      {:error, reason} ->
        {:noreply, put_scene_message(socket, :error, scene_error_message(reason))}
    end
  end

  # Loads a stored scene and replaces the session world through
  # SimServer.update_world/2 (bounds recompute, custom stepping). The loaded
  # world becomes the dirty baseline + revert target and the undo history
  # clears (#37).
  defp load_world_scene(socket, pid, name) do
    with {:ok, scene} <- SceneStore.get(name),
         {:ok, world} <- SceneStore.scene_to_world(scene),
         :ok <- SimServer.update_world(pid, world) do
      case safe_next_frame(pid) do
        {:ok, frame} ->
          {:noreply,
           socket
           |> put_frame(frame)
           |> push_event("sim_frame", frame)
           |> set_scene_baseline(world)
           |> assign(custom_world: true)
           |> put_scene_message(
             :info,
             "Loaded scene \"#{name}\" — it replaced the current world."
           )}

        {:error, reason} ->
          {:noreply, assign(socket, error: "Simulation error: #{reason}")}
      end
    else
      {:error, reason} ->
        # The list may have changed under us (delete/eviction by another
        # session); refresh it alongside the error.
        {:noreply,
         socket
         |> assign(scenes: scene_names())
         |> put_scene_message(:error, scene_error_message(reason, name))}
    end
  end

  # Sets the dirty-state baseline to `world` (last save/load/reset), keeps the
  # restorable world for "Revert to saved" (#37) — the normalized snapshot has
  # no velocities and cannot be restored directly — clears the dirty dot, and
  # clears the undo history.
  defp set_scene_baseline(socket, world) do
    assign(socket,
      scene_baseline: SceneSnapshot.from_world(world),
      saved_world: world,
      scene_dirty: false,
      undo_stack: []
    )
  end

  # "Revert to saved" (#37): restore the last saved/loaded world through
  # SimServer.update_world/2, re-render, then re-baseline (which clears the
  # undo stack and the dirty dot). The session stays custom-stepped.
  defp revert_to_saved(socket, pid, world) do
    case SimServer.update_world(pid, world) do
      :ok ->
        case safe_next_frame(pid) do
          {:ok, frame} ->
            {:noreply,
             socket
             |> put_frame(frame)
             |> push_event("sim_frame", frame)
             |> set_scene_baseline(world)
             |> assign(custom_world: true)}

          {:error, reason} ->
            {:noreply, assign(socket, error: "Simulation error: #{reason}")}
        end

      {:error, reason} ->
        Logger.warning("Revert to saved failed: #{inspect(reason)}")
        {:noreply, socket}
    end
  end

  # Recomputes the dirty dot after an edit: normalized geometry (positions,
  # walls, material, attenuation, z — never tick/velocity noise) against the
  # baseline. Ticks do NOT recompute it; simulation motion is not an edit.
  defp refresh_scene_dirty(socket, world) do
    dirty? = SceneSnapshot.from_world(world) != socket.assigns.scene_baseline
    assign(socket, scene_dirty: dirty?)
  end

  # Same comparison, but against the world the simulation actually holds now
  # (used after undo, where the restored world is the source of truth). If the
  # world cannot be read the dirty dot keeps its previous value.
  defp refresh_scene_dirty_from_sim(socket, pid) do
    case safe_get_world(pid) do
      {:ok, world, _bounds} -> refresh_scene_dirty(socket, world)
      {:error, _reason} -> socket
    end
  end

  defp put_scene_message(socket, kind, text) do
    assign(socket, scene_message: %{kind: kind, text: text})
  end

  # The one error channel: the banner (`error`) and the per-field messages
  # (`field_errors`) are written together so a field never shows a message the
  # banner contradicts. `put_error/2` is for session-level failures that have
  # no field; `put_field_error/3` narrows the same channel to one field id,
  # with a nil message clearing it.
  defp put_error(socket, message) when is_binary(message) do
    assign(socket, error: message, field_errors: %{})
  end

  defp put_field_error(socket, nil, _message), do: socket

  defp put_field_error(socket, field, message) when is_binary(field) do
    field_errors =
      if message,
        do: Map.put(socket.assigns.field_errors, field, message),
        else: Map.delete(socket.assigns.field_errors, field)

    assign(socket, field_errors: field_errors)
  end

  # Uniform friendly messages for every SceneStore failure mode.
  defp scene_error_message(reason, name \\ nil)

  defp scene_error_message(:invalid_name, _name) do
    "Invalid scene name: use 1–64 lowercase letters, digits, \"-\" or \"_\"."
  end

  defp scene_error_message(:invalid_scene, name) when is_binary(name) do
    "Scene \"#{name}\" is invalid or too large to load."
  end

  defp scene_error_message(:invalid_scene, _name) do
    "This world is too large or invalid to save (64 KiB per scene, 1024 nodes/walls)."
  end

  defp scene_error_message(:not_found, name) when is_binary(name) do
    "Scene \"#{name}\" was not found — it may have been deleted or evicted."
  end

  defp scene_error_message(:not_found, _name), do: "Scene not found."

  defp scene_error_message(reason, _name) do
    "Scene storage error: #{inspect(reason)}."
  end

  defp reset_simulation(socket) do
    case socket.assigns.sim do
      nil ->
        apply_nil_sim_scenario(socket, socket.assigns.scenario)

      pid ->
        :ok = SimServer.reset(pid)

        case safe_next_frame(pid) do
          {:ok, frame} ->
            socket =
              socket
              |> put_frame(frame)
              |> push_event("sim_frame", frame)

            # Reset rewinds to the session's pre-edit world; the dirty
            # baseline follows it, the undo history clears, and the session
            # is scenario-stepped again (#37).
            case safe_get_world(pid) do
              {:ok, world, _bounds} ->
                socket
                |> set_scene_baseline(world)
                |> assign(custom_world: false)

              {:error, _reason} ->
                assign(socket, custom_world: false)
            end

          {:error, reason} ->
            assign(socket, error: "Simulation error: #{reason}")
        end
    end
  end

  defp restart_simulation(socket, running?) do
    if pid = socket.assigns.sim do
      SimSupervisor.stop_sim(pid)
      if ref = socket.assigns.sim_ref, do: Process.demonitor(ref, [:flush])
    end

    case start_sim(socket.assigns.scenario, sim_opts(socket.assigns)) do
      {:ok, pid} ->
        ref = Process.monitor(pid)

        case safe_next_frame(pid) do
          {:ok, frame} ->
            # A restarted session begins fresh from the scenario: re-baseline
            # (clears undo + dirty, resets the revert target) and mark it
            # scenario-stepped (#37).
            socket
            |> assign(sim: pid, sim_ref: ref, running: running?, custom_world: false)
            |> put_frame(frame)
            |> push_event("sim_frame", frame)
            |> set_scene_baseline(Scenario.world(socket.assigns.scenario))

          {:error, reason} ->
            assign(socket,
              sim: nil,
              sim_ref: nil,
              running: false,
              error: "Simulation error: #{reason}"
            )
        end

      {:error, reason} ->
        assign(socket,
          sim: nil,
          sim_ref: nil,
          running: false,
          error: "Could not start the simulation: #{inspect(reason)}"
        )
    end
  end
end
