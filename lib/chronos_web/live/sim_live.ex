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
  alias Chronos.RunState
  alias Chronos.Scenario
  alias Chronos.SceneEdit
  alias Chronos.SceneSnapshot
  alias Chronos.SimFrame
  alias Chronos.SimServer
  alias Chronos.SimSupervisor
  alias Chronos.Timestep
  alias Chronos.World
  alias ChronosWeb.ApiParams

  @seed ApiParams.default_seed()
  @default_noise_power 0.01
  @default_tx_power ApiParams.default_tx_power()
  # Undo history depth (#37): pre-edit worlds, newest first; the oldest entry
  # drops once the stack exceeds the cap.
  @undo_depth 50

  @noise_levels [
    %{label: "Off", value: 0.0},
    %{label: "Low", value: 0.01},
    %{label: "Medium", value: 0.05},
    %{label: "High", value: 0.15}
  ]

  @noise_values Enum.map(@noise_levels, & &1.value)

  @impl true
  def mount(_params, _session, socket) do
    scenario = Scenario.default_id()
    link_budget = ApiParams.default_link_budget()
    delay_scale = StatisticalTDL.default_delay_scale()
    sample_rate = ApiParams.default_sample_rate()
    carrier_freq_hz = ApiParams.default_carrier_freq()
    tx_gain_dbi = ApiParams.default_antenna_gain()
    rx_gain_dbi = ApiParams.default_antenna_gain()
    noise_figure_db = ApiParams.default_noise_figure_db()
    bandwidth_hz = ApiParams.default_bandwidth_hz()
    modulation = :qpsk

    initial_opts = [
      seed: @seed,
      noise_power: @default_noise_power,
      tx_power: @default_tx_power,
      link_budget: link_budget,
      tx_gain_dbi: tx_gain_dbi,
      rx_gain_dbi: rx_gain_dbi,
      delay_scale: delay_scale,
      sample_rate: sample_rate,
      carrier_freq_hz: carrier_freq_hz,
      noise_figure_db: noise_figure_db,
      bandwidth_hz: bandwidth_hz,
      cable_loss_db: ApiParams.default_cable_loss_db(),
      modulation: modulation
    ]

    initial_run_state = %RunState{
      scenario: scenario,
      seed: @seed,
      tx_power: @default_tx_power,
      link_budget: link_budget,
      tx_gain_dbi: tx_gain_dbi,
      rx_gain_dbi: rx_gain_dbi,
      sample_rate: sample_rate,
      carrier_freq_hz: carrier_freq_hz,
      noise_power: @default_noise_power,
      noise_figure_db: noise_figure_db,
      bandwidth_hz: bandwidth_hz,
      cable_loss_db: ApiParams.default_cable_loss_db(),
      modulation: modulation
    }

    frame = build_frame(scenario, initial_opts)

    socket =
      assign(socket,
        frame: frame,
        scenario: scenario,
        scenarios: Scenario.list(),
        tick_ms: Timestep.tick_ms(),
        noise_power: @default_noise_power,
        noise_levels: @noise_levels,
        tx_power: @default_tx_power,
        link_budget: link_budget,
        link_budget_modes: ApiParams.link_budget_modes(),
        modulation: modulation,
        modulation_schemes: ApiParams.modulation_schemes(),
        tx_gain_dbi: tx_gain_dbi,
        rx_gain_dbi: rx_gain_dbi,
        antenna_gain_range: ApiParams.antenna_gain_range(),
        sample_rate: sample_rate,
        carrier_freq_hz: carrier_freq_hz,
        carrier_freqs: ApiParams.carrier_freq_presets(),
        sample_rates: ApiParams.sample_rate_presets(),
        materials: Material.list(),
        panel: panel_view(frame, @default_tx_power, carrier_freq_hz),
        seed: @seed,
        noise_figure_db: noise_figure_db,
        bandwidth_hz: bandwidth_hz,
        cable_loss_db: ApiParams.default_cable_loss_db(),
        running: false,
        # Canvas projection: 3D is the default; the toggle pushes the mode
        # to the hooks, which own the drawing.
        view_mode: "three_d",
        show_first_run_cue: true,
        sim: nil,
        sim_ref: nil,
        error: nil,
        # Per-field validation messages, keyed by field id ("tx_power",
        # "delay_scale", "node_z:tx1", ...). The same error channel as the
        # banner, narrowed to the field that rejected the input.
        field_errors: %{},
        nif_loaded: DSP.nif_loaded?(),
        # Dirty state (#36/#37). The baseline starts at the starting scenario
        # world and is replaced on restore/reset/import.
        scene_baseline: SceneSnapshot.from_world(Scenario.world(scenario)),
        scene_dirty: false,
        baseline: nil,
        # Undo/reset + export (#37). `undo_stack` holds pre-edit
        # %{world, bounds, keep_bounds} snapshots (newest first, capped at
        # @undo_depth); `saved_world` is the
        # restorable world behind the normalized dirty baseline (last
        # save/load/reset).
        undo_stack: [],
        saved_world: Scenario.world(scenario),
        run_state: initial_run_state,
        share_url: share_url_for(initial_run_state),
        config_text: RunState.to_text(initial_run_state),
        config_input: ""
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

    Process.send_after(self(), :tick, Timestep.tick_ms())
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
  def handle_params(params, _url, socket) do
    case RunState.from_query(params) do
      {:ok, state} ->
        {:noreply, apply_run_state(socket, state)}

      {:error, reason} ->
        {:noreply, put_field_error(socket, "config", "Invalid URL parameters: #{reason}")}
    end
  end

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

  def handle_event("pin_baseline", _params, socket) do
    {:noreply, assign(socket, baseline: baseline_snapshot(socket.assigns.frame.metrics))}
  end

  def handle_event("clear_baseline", _params, socket) do
    {:noreply, assign(socket, baseline: nil)}
  end

  # -- Undo/reset + export (#37) ---------------------------------------------
  # Undo-only for v1 (redo deferred). The stack holds pre-edit snapshots
  # pushed by commit_world/4; popping one restores it through
  # SimServer.update_world/3 — with `keep_bounds: true` when the undone edit
  # pinned the survey bounds, so the original bounds come back exactly
  # instead of a fresh bounds-from-geometry recompute — and re-renders through
  # the normal sim_frame flow. The Undo button and the
  # UndoKeys hook (Ctrl/Cmd+Z) push this same event.
  #
  # Undo re-renders with current_frame/1, NOT next_frame/1: advancing the
  # simulation would mutate the very world the panel describes, so the dirty
  # state would be derived from a world the user no longer sees. The dirty dot
  # is then re-derived from the world the simulation actually holds (below).

  def handle_event("undo", _params, socket) do
    case {socket.assigns.sim, socket.assigns.undo_stack} do
      {pid, [%{world: world, keep_bounds: keep_bounds?} | rest]} when is_pid(pid) ->
        # A snapshot whose edit kept the survey bounds (template, add/remove
        # TX) restores with keep_bounds so the ORIGINAL bounds are preserved
        # exactly; every other snapshot recomputes bounds from geometry as
        # before.
        undo_opts = if keep_bounds?, do: [keep_bounds: true], else: []

        case SimServer.update_world(pid, world, undo_opts) do
          :ok ->
            socket = assign(socket, undo_stack: rest) |> sync_run_state(world)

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

  # Canvas projection toggle (#71, 3D in #72). The hooks are
  # phx-update="ignore", so the mode travels as a push_event after mount
  # (data-view seeds the first draw). "three_d" is a viewer only: the
  # ThreeScene hook gates on WebGL2 and keeps Canvas 2D as the fallback.
  def handle_event("view_mode", %{"mode" => mode}, socket)
      when mode in ["top_down", "three_d"] do
    {:noreply,
     socket
     |> assign(view_mode: mode, show_first_run_cue: false)
     |> push_event("view_mode", %{mode: mode})}
  end

  def handle_event("dismiss_first_run_cue", _params, socket) do
    {:noreply, assign(socket, show_first_run_cue: false)}
  end

  def handle_event("commit_geometry", params, socket) when is_map(params) do
    case socket.assigns.sim do
      nil -> {:noreply, socket}
      pid -> commit_geometry(pid, params, socket)
    end
  end

  # Noise is a segmented button over a fixed option set, not a free numeric
  # field: there is no range to clamp into and no field to annotate, so an
  # unsupported payload can only come from a tampered or stale client. It is
  # logged rather than swallowed, and the selection stays as it was.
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
                |> assign(scenario: id)
                |> put_frame(frame)
                |> push_event("sim_frame", frame)
                |> set_scene_baseline(Scenario.world(id))
                |> sync_run_state(nil)

              {:error, reason} ->
                sync_run_state(
                  assign(socket,
                    scenario: id,
                    error: "Simulation error: #{reason}"
                  )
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

  def handle_event("modulation", %{"value" => value}, socket) when is_binary(value) do
    case ApiParams.validate_modulation(value) do
      {:ok, scheme} ->
        apply_render_option(socket, [modulation: scheme], &SimServer.set_modulation(&1, scheme))

      {:error, message} ->
        {:noreply, put_field_error(socket, "modulation", message)}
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

  def handle_event("set_carrier_freq", %{"value" => value}, socket) when is_binary(value) do
    with {hz, ""} <- Integer.parse(value),
         {:ok, hz} <- ApiParams.validate_carrier_freq(hz) do
      apply_render_option(socket, [carrier_freq_hz: hz], &SimServer.set_carrier_freq(&1, hz))
    else
      _ ->
        {:noreply,
         put_field_error(
           socket,
           "carrier_freq_hz",
           "must be one of 915 MHz, 2.4 GHz, 5.8 GHz, 28 GHz, or 60 GHz"
         )}
    end
  end

  # Channel bandwidth: a render option, validated server-side against the
  # shared range. Out-of-range values clamp to the nearest bound and the
  # validator's message is shown next to the select.
  def handle_event("bandwidth_hz", %{"value" => value}, socket) when is_binary(value) do
    case parse_clamped(value, ApiParams.bandwidth_range(), &ApiParams.validate_bandwidth/1) do
      {:ok, bw, note} ->
        socket
        |> put_field_error("bandwidth_hz", note)
        |> apply_render_option([bandwidth_hz: bw], &SimServer.set_bandwidth_hz(&1, bw))

      {:error, message} ->
        {:noreply, put_field_error(socket, "bandwidth_hz", message)}
    end
  end

  # Cable/feeder loss: a render option, validated server-side against the
  # shared cable-loss range. Out-of-range values clamp to the nearest bound
  # and the validator's message is shown next to the slider.
  def handle_event("cable_loss_db", %{"value" => value}, socket) when is_binary(value) do
    case parse_clamped(value, ApiParams.cable_loss_range(), &ApiParams.validate_cable_loss/1) do
      {:ok, loss, note} ->
        {:noreply, updated_socket} =
          socket
          |> put_field_error("cable_loss_db", note)
          |> apply_render_option([cable_loss_db: loss], &SimServer.set_cable_loss_db(&1, loss))

        {:noreply,
         push_patch(updated_socket, to: updated_socket.assigns.share_url, replace: true)}

      {:error, message} ->
        {:noreply, put_field_error(socket, "cable_loss_db", message)}
    end
  end

  # Receiver noise figure: a render option, validated server-side against the
  # shared noise-figure range. Out-of-range values clamp to the nearest bound
  # and the validator's message is shown next to the slider.
  def handle_event("noise_figure_db", %{"value" => value}, socket) when is_binary(value) do
    case parse_clamped(
           value,
           ApiParams.noise_figure_range(),
           &ApiParams.validate_noise_figure/1
         ) do
      {:ok, nf, note} ->
        {:noreply, updated_socket} =
          socket
          |> put_field_error("noise_figure_db", note)
          |> apply_render_option([noise_figure_db: nf], &SimServer.set_noise_figure_db(&1, nf))

        {:noreply,
         push_patch(updated_socket, to: updated_socket.assigns.share_url, replace: true)}

      {:error, message} ->
        {:noreply, put_field_error(socket, "noise_figure_db", message)}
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

  # Interactive 2D wall drawing: a drawn wall commits in ONE undoable step
  # through the same apply_panel_edit/commit_world path as add_wall, so ⌘Z
  # removes it. SceneEdit.add_wall_at/4 returns {world, id}; unwrap to the
  # {world} shape apply_panel_edit expects.
  def handle_event("add_wall_at", %{"p1" => p1, "p2" => p2} = params, socket) do
    apply_panel_edit(socket, fn world, bounds ->
      opts =
        case Map.get(params, "material") do
          material when is_binary(material) -> [bounds: bounds, material: material]
          _ -> [bounds: bounds]
        end

      case SceneEdit.add_wall_at(world, p1, p2, opts) do
        {:ok, updated, _wall_id} -> {:ok, updated}
        {:error, reason} -> {:error, reason}
      end
    end)
  end

  def handle_event("add_wall_at", _params, socket) do
    Logger.warning("Ignoring malformed add_wall_at event")
    {:noreply, socket}
  end

  def handle_event("remove_wall", %{"id" => id}, socket) when is_binary(id) do
    apply_panel_edit(socket, fn world, _bounds -> PanelEdit.remove_wall(world, id) end)
  end

  def handle_event("clear_walls", _params, socket) do
    case apply_panel_edit(socket, fn world, _bounds -> PanelEdit.clear_walls(world) end) do
      {:noreply, updated_socket}
      when updated_socket.assigns.panel.wall_count == 0 and
             socket.assigns.panel.wall_count > 0 ->
        {:noreply, push_event(updated_socket, "chronos_toast", %{message: "Walls cleared"})}

      other ->
        other
    end
  end

  # Multi-AP editing: add/remove transmitters (access points) through the same
  # undoable panel-commit path as walls. The toast only fires when the TX
  # count actually moved, so a rejected edit (cap/min) stays quiet.
  def handle_event("add_tx", _params, socket) do
    case apply_panel_edit(
           socket,
           fn world, bounds -> PanelEdit.add_tx(world, bounds) end,
           nil,
           nil,
           keep_bounds: true
         ) do
      {:noreply, updated_socket}
      when updated_socket.assigns.panel.tx_count > socket.assigns.panel.tx_count ->
        {:noreply, push_event(updated_socket, "chronos_toast", %{message: "Access point added"})}

      other ->
        other
    end
  end

  def handle_event("remove_tx", %{"id" => id}, socket) when is_binary(id) do
    case apply_panel_edit(
           socket,
           fn world, _bounds -> PanelEdit.remove_tx(world, id) end,
           nil,
           nil,
           keep_bounds: true
         ) do
      {:noreply, updated_socket}
      when updated_socket.assigns.panel.tx_count < socket.assigns.panel.tx_count ->
        {:noreply,
         push_event(updated_socket, "chronos_toast", %{message: "Access point removed"})}

      other ->
        other
    end
  end

  # Floorplan templates (v2.0.0): replace all walls with a Room/Corridor/
  # Office layout fitted inside the current bounds, in one undoable step
  # (keep_bounds keeps the survey bounds fixed). Like clear_walls/add_tx, the
  # toast only fires when the edit actually committed — a commit pushes an
  # undo snapshot, so comparing the stack length against the incoming socket
  # gates out the nil-sim and rejected-edit no-ops. Unknown names are logged
  # and ignored.
  def handle_event("apply_template", %{"template" => template}, socket)
      when is_binary(template) and template in ["room", "corridor", "office"] do
    label = %{"room" => "Room", "corridor" => "Corridor", "office" => "Office"}[template]

    case apply_panel_edit(
           socket,
           fn world, bounds ->
             case PanelEdit.apply_template(world, bounds, template) do
               {:ok, updated, _label} -> {:ok, updated}
               {:error, reason} -> {:error, reason}
             end
           end,
           nil,
           nil,
           keep_bounds: true
         ) do
      {:noreply, updated_socket} ->
        committed? =
          is_pid(Map.get(socket.assigns, :sim)) and
            Map.get(updated_socket.assigns, :undo_stack) != Map.get(socket.assigns, :undo_stack)

        if committed? do
          {:noreply,
           push_event(updated_socket, "chronos_toast", %{message: "Applied #{label} layout"})}
        else
          {:noreply, updated_socket}
        end
    end
  end

  def handle_event("apply_template", %{"template" => template}, socket)
      when is_binary(template) do
    Logger.warning("Ignoring unknown floorplan template: #{inspect(template)}")
    {:noreply, socket}
  end

  # -- URL share + plain-text config (F2/F3) --------------------------------
  # Copying the share URL patches the canonical URL (handle_params then
  # re-validates it; an unchanged state is a no-op there) and pushes the URL
  # to the clipboard hook. Importing a config decodes through the same
  # RunState schema as the URL, applies it (restarting SimServer when it
  # changed), and patches the URL to match.

  def handle_event("copy_share_url", _params, socket) do
    url = socket.assigns.share_url

    {:noreply,
     socket
     |> push_patch(to: url)
     |> push_event("copy_share_url", %{url: url})}
  end

  def handle_event("import_config", %{"config" => text}, socket) when is_binary(text) do
    case RunState.from_text(text) do
      {:ok, state} ->
        socket = apply_run_state(socket, state)
        {:noreply, push_patch(socket, to: socket.assigns.share_url)}

      {:error, reason} ->
        {:noreply, put_field_error(socket, "config", "Invalid config: #{reason}")}
    end
  end

  def handle_event("import_config", _params, socket) do
    {:noreply, put_field_error(socket, "config", "Invalid config: config must be text")}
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
          <span class="brand-mark" aria-hidden="true">
            <svg
              width="16"
              height="16"
              viewBox="0 0 16 16"
              fill="none"
              stroke="currentColor"
              stroke-width="1.5"
              stroke-linecap="round"
              stroke-linejoin="round"
            >
              <circle cx="4" cy="8" r="1.5" fill="currentColor" stroke="none" />
              <path d="M7 5.2 A4 4 0 0 1 7 10.8" />
              <path d="M9.8 3 A7 7 0 0 1 9.8 13" />
              <circle cx="13" cy="8" r="1.25" fill="currentColor" stroke="none" />
            </svg>
          </span>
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
          <button type="button" class="button ghost small topbar-cmd-btn" data-lab-menu aria-expanded="false" title="Guided RF lab experiments">RF Labs</button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="snapshot-png" title="Save stage PNG snapshot">PNG</button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="copy-scene-json" title="Copy scene JSON to clipboard">JSON</button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="export-report" title="Download Markdown RF engineering report">Report</button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="command-palette" title="Command palette (Cmd/Ctrl+K)">Commands <kbd>⌘K</kbd></button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="shortcuts" title="Keyboard shortcuts (?)">?</button>
        </div>
      </header>

      <p :if={@error} class="banner banner-error" role="alert"><%= @error %></p>

      <section class="workspace">
        <div class="workspace-main">
          <.scene_stage
            scenario={@scenario}
            view_mode={@view_mode}
            show_first_run_cue={@show_first_run_cue}
            tick={@frame.tick}
            frame={@frame}
          />
          <.stats_strip frame={@frame} baseline={@baseline} />
          <div class="dock-splitter" data-splitter="dock" role="separator" aria-orientation="horizontal" tabindex="0" aria-label="Resize telemetry dock" title="Drag to resize · double-click to reset"></div>
          <.telemetry_panel />
        </div>

        <div class="rail-splitter" data-splitter="rail" role="separator" aria-orientation="vertical" tabindex="0" aria-label="Resize inspector" title="Drag to resize · double-click to reset"></div>
        <aside class="side" id="inspector-rail">
          <div class="rail-tabs" role="tablist" aria-label="Inspector">
            <button type="button" role="tab" class="rail-tab is-active" data-rail-tab="controls" aria-selected="true">Controls</button>
            <button type="button" role="tab" class="rail-tab" data-rail-tab="scene" aria-selected="false">Scene &amp; Walls</button>
            <button type="button" role="tab" class="rail-tab" data-rail-tab="share" aria-selected="false">Config</button>
          </div>
          <div class="rail-page" data-rail-page="controls">
          <.controls_panel
            field_errors={@field_errors}
            running={@running}
            noise_power={@noise_power}
            noise_levels={@noise_levels}
            scenario={@scenario}
            scenarios={@scenarios}
            sample_rate={@sample_rate}
            sample_rates={@sample_rates}
            carrier_freq_hz={@carrier_freq_hz}
            carrier_freqs={@carrier_freqs}
            bandwidth_hz={@bandwidth_hz}
            link_budget={@link_budget}
            link_budget_modes={@link_budget_modes}
            modulation={@modulation}
            modulation_schemes={@modulation_schemes}
            tx_gain_dbi={@tx_gain_dbi}
            rx_gain_dbi={@rx_gain_dbi}
            cable_loss_db={@cable_loss_db}
            noise_figure_db={@noise_figure_db}
            antenna_gain_range={@antenna_gain_range}
            frame={@frame}
            baseline={@baseline}
            undo_stack={@undo_stack}
            scene_dirty={@scene_dirty}
          />
          </div>
          <div class="rail-page" data-rail-page="share">
          <.config_panel
            share_url={@share_url}
            config_text={@config_text}
            config_input={@config_input}
            field_errors={@field_errors}
          />
          </div>
          <div class="rail-page" data-rail-page="scene">
          <.editing_panel panel={@panel} materials={@materials} field_errors={@field_errors} />
          </div>
        </aside>
      </section>

      <footer class="footer">
        <span><%= view_footer(@view_mode) %></span>
        <span><%= scenario_description(@scenario) %></span>
      </footer>
    </main>
    """
  end

  defp baseline_snapshot(metrics) do
    received_power = Map.get(metrics, :received_power)

    coherent_dbm =
      if is_number(received_power) and received_power > 0,
        do: 10.0 + 10.0 * :math.log10(received_power)

    %{
      ber: Map.get(metrics, :ber),
      rx_power_dbm: Map.get(metrics, :rx_power_dbm) || coherent_dbm,
      snr_db: Map.get(metrics, :snr_db),
      path_count: Map.get(metrics, :path_count),
      received_power: received_power
    }
  end

  defp build_frame(scenario, opts) do
    world = Keyword.get(opts, :world) || Scenario.world(scenario)

    world
    |> SimFrame.from_world(
      [
        tick: 0,
        seed: Keyword.get(opts, :seed, @seed),
        bounds: frame_bounds(opts, scenario),
        sample_rate: Keyword.fetch!(opts, :sample_rate),
        carrier_freq_hz: Keyword.get(opts, :carrier_freq_hz, ApiParams.default_carrier_freq()),
        noise_power: Keyword.fetch!(opts, :noise_power),
        tx_power: Keyword.fetch!(opts, :tx_power),
        link_budget: Keyword.fetch!(opts, :link_budget),
        modulation: Keyword.get(opts, :modulation, :qpsk),
        tx_gain_dbi: Keyword.fetch!(opts, :tx_gain_dbi),
        rx_gain_dbi: Keyword.fetch!(opts, :rx_gain_dbi),
        delay_scale: Keyword.fetch!(opts, :delay_scale),
        noise_figure_db: Keyword.fetch!(opts, :noise_figure_db),
        bandwidth_hz: Keyword.fetch!(opts, :bandwidth_hz),
        cable_loss_db: Keyword.get(opts, :cable_loss_db, ApiParams.default_cable_loss_db())
      ] ++ Scenario.channel_opts(scenario)
    )
  end

  defp start_sim(scenario, opts) do
    SimSupervisor.start_sim(
      scenario: scenario,
      seed: Keyword.get(opts, :seed, @seed),
      noise_power: Keyword.fetch!(opts, :noise_power),
      tx_power: Keyword.fetch!(opts, :tx_power),
      link_budget: Keyword.fetch!(opts, :link_budget),
      modulation: Keyword.get(opts, :modulation, :qpsk),
      tx_gain_dbi: Keyword.fetch!(opts, :tx_gain_dbi),
      rx_gain_dbi: Keyword.fetch!(opts, :rx_gain_dbi),
      delay_scale: Keyword.fetch!(opts, :delay_scale),
      sample_rate: Keyword.fetch!(opts, :sample_rate),
      carrier_freq_hz: Keyword.get(opts, :carrier_freq_hz, ApiParams.default_carrier_freq()),
      noise_figure_db: Keyword.get(opts, :noise_figure_db, ApiParams.default_noise_figure_db()),
      bandwidth_hz: Keyword.get(opts, :bandwidth_hz, ApiParams.default_bandwidth_hz()),
      cable_loss_db: Keyword.get(opts, :cable_loss_db, ApiParams.default_cable_loss_db()),
      world: Keyword.get(opts, :world),
      owner: self()
    )
  end

  defp sim_opts(assigns) do
    [
      seed: Map.get(assigns, :seed, @seed),
      noise_power: assigns.noise_power,
      tx_power: assigns.tx_power,
      link_budget: assigns.link_budget,
      modulation: Map.get(assigns, :modulation, :qpsk),
      tx_gain_dbi: assigns.tx_gain_dbi,
      rx_gain_dbi: assigns.rx_gain_dbi,
      delay_scale: StatisticalTDL.default_delay_scale(),
      sample_rate: assigns.sample_rate,
      carrier_freq_hz: Map.get(assigns, :carrier_freq_hz, ApiParams.default_carrier_freq()),
      noise_figure_db: Map.get(assigns, :noise_figure_db, ApiParams.default_noise_figure_db()),
      bandwidth_hz: Map.get(assigns, :bandwidth_hz, ApiParams.default_bandwidth_hz()),
      cable_loss_db: Map.get(assigns, :cable_loss_db, ApiParams.default_cable_loss_db())
    ]
  end

  # Assigns a fresh frame and rebuilds the editing-panel view model from it
  # (the frame already carries every node/wall property the panel displays).
  defp put_frame(socket, frame) do
    assign(socket,
      frame: frame,
      panel: panel_view(frame, socket.assigns.tx_power, socket.assigns[:carrier_freq_hz]),
      error: nil
    )
  end

  defp panel_view(frame, tx_power, carrier_freq_hz) do
    freq_hz = carrier_freq_hz || Chronos.Channel.Physics.default_carrier_freq_hz()

    %{
      tx_power: tx_power,
      nodes:
        Enum.map(frame.nodes, fn node ->
          %{id: node.id, type: node.type, z: Enum.at(node.pos, 2)}
        end),
      walls: Enum.map(frame.walls, &panel_wall(&1, freq_hz)),
      wall_count: length(frame.walls),
      max_walls: PanelEdit.max_walls(),
      tx_count: Enum.count(frame.nodes, &(&1.type == "tx" or &1.type == :tx)),
      max_txs: PanelEdit.max_txs()
    }
  end

  defp panel_wall(wall, carrier_freq_hz) do
    material = Material.get(wall.material)
    zs = Enum.map(wall.vertices, &Enum.at(&1, 2))
    z = if zs == [], do: 0.0, else: Enum.sum(zs) / length(zs)
    length_m = wall_length_m(wall.vertices)

    transmission_loss_db =
      Float.round(Material.transmission_loss_db(wall, carrier_freq_hz) * 1.0, 1)

    %{
      id: wall.id,
      material: wall.material,
      auto: is_nil(wall.attenuation_db),
      attenuation_db: wall.attenuation_db,
      display_attenuation: wall.attenuation_db || material.reflection_loss_db,
      material_reflection_db: material.reflection_loss_db,
      z: z,
      length_m: length_m,
      transmission_loss_db: transmission_loss_db
    }
  end

  # XY Euclidean length as the maximum pairwise distance between all valid
  # vertices; independent of vertex order (an imported wall may start with a
  # vertical edge {x, y, -1}, {x, y, 1}). Returns 0.0 when fewer than two
  # finite XY points. Frames carry vertices as lists, world walls as tuples,
  # so both shapes are accepted. Walls have ~4 vertices, so O(n^2) is fine.
  defp wall_length_m(vertices) when is_list(vertices) do
    points =
      Enum.flat_map(vertices, fn
        {x, y, _} -> finite_xy_point(x, y)
        [x, y | _] -> finite_xy_point(x, y)
        _ -> []
      end)

    case points do
      [_single] ->
        0.0

      [] ->
        0.0

      _ ->
        distances =
          for {{x1, y1}, i} <- Enum.with_index(points),
              {{x2, y2}, j} <- Enum.with_index(points),
              j > i do
            wall_length_distance(x1, y1, x2, y2)
          end

        Enum.max(distances, &>=/2, fn -> 0.0 end)
    end
  end

  defp wall_length_m(_vertices), do: 0.0

  defp finite_xy_point(x, y) when is_number(x) and is_number(y) do
    if Chronos.Channel.Physics.finite?(x) and Chronos.Channel.Physics.finite?(y) do
      [{x, y}]
    else
      []
    end
  end

  defp finite_xy_point(_x, _y), do: []

  defp wall_length_distance(x1, y1, x2, y2) do
    if Chronos.Channel.Physics.finite?(x1) and Chronos.Channel.Physics.finite?(y1) and
         Chronos.Channel.Physics.finite?(x2) and Chronos.Channel.Physics.finite?(y2) do
      dx = x2 - x1
      dy = y2 - y1
      distance = :math.sqrt(dx * dx + dy * dy)
      if Chronos.Channel.Physics.finite?(distance), do: Float.round(distance * 1.0, 2), else: 0.0
    else
      0.0
    end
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
    |> assign(scenario: scenario_id)
    |> put_frame(frame)
    |> push_event("sim_frame", frame)
    |> set_scene_baseline(Scenario.world(scenario_id))
    |> sync_run_state(nil)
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
    socket = socket |> assign(assigns) |> sync_run_state()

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
  defp apply_panel_edit(socket, edit, field \\ nil, note \\ nil, opts \\ []) do
    case socket.assigns.sim do
      nil ->
        {:noreply, socket}

      pid ->
        with {:ok, world, bounds} <- safe_get_world(pid),
             {:ok, updated} <- edit.(world, bounds) do
          case commit_world(socket, pid, world, updated, opts, bounds) do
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

  defp put_panel_edit_error(socket, _field, :wall_cap_reached) do
    put_error(socket, "Wall limit reached — remove a wall to add another.")
  end

  defp put_panel_edit_error(socket, _field, :tx_cap_reached) do
    put_error(socket, "Access point limit reached — remove an AP to add another.")
  end

  defp put_panel_edit_error(socket, _field, :min_tx) do
    put_error(socket, "At least one access point must remain in the scene.")
  end

  defp put_panel_edit_error(socket, field, reason),
    do: put_field_error(socket, field, panel_edit_message(reason))

  defp panel_edit_message(:invalid_value), do: "value out of range"
  defp panel_edit_message(:invalid_payload), do: "malformed value"
  defp panel_edit_message(:too_short), do: "wall too short"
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
             snap: false,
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
  # PRE-EDIT snapshot `%{world, bounds, keep_bounds}` onto the undo stack
  # (newest first, capped at @undo_depth — the oldest entry drops beyond the
  # cap), mark the session custom, then re-render through the normal sim_frame
  # flow and refresh the dirty dot. The `keep_bounds` flag records whether the
  # edit pinned the survey bounds (`keep_bounds: true` opts), so an undo of
  # such an edit restores the ORIGINAL bounds exactly instead of recomputing
  # them from geometry (which would shrink to the template interior).
  # Covers drag commits and every panel edit (sliders, z, material,
  # attenuation, add/remove wall). Undo pops the top back through
  # SimServer.update_world/3; redo is deferred.
  defp commit_world(socket, pid, pre_edit, updated, opts \\ [], bounds \\ nil) do
    case SimServer.update_world(pid, updated, opts) do
      :ok ->
        socket =
          socket
          |> push_undo(%{
            world: pre_edit,
            bounds: bounds,
            keep_bounds: Keyword.get(opts, :keep_bounds, false)
          })
          |> assign(show_first_run_cue: false)
          |> sync_run_state(updated)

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

  defp push_undo(socket, snapshot) do
    assign(socket, undo_stack: Enum.take([snapshot | socket.assigns.undo_stack], @undo_depth))
  end

  defp safe_get_world(pid) do
    SimServer.get_world(pid)
  catch
    :exit, reason ->
      Logger.warning("Simulation call failed: #{inspect(reason)}")
      {:error, "process unavailable"}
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
             |> assign(show_first_run_cue: false)
             |> sync_run_state(world)}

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
                |> sync_run_state(world)

              {:error, _reason} ->
                sync_run_state(socket)
            end

          {:error, reason} ->
            assign(socket, error: "Simulation error: #{reason}")
        end
    end
  end

  defp frame_bounds(opts, scenario) do
    case Keyword.get(opts, :world) do
      %World{} = world -> Chronos.Scene.bounds(world)
      _other -> Scenario.bounds(scenario)
    end
  end

  # -- RunState (URL F2 + plain-text config F3) --------------------------------
  # The canonical run state lives in the `run_state` assign alongside the
  # scalar assigns it mirrors. `share_url`/`config_text` are derived from it
  # on every sync (scenario/option/world/undo/reset/restore), so the URL,
  # the share field and the export textarea can never drift apart.

  defp canonical_run_state(%RunState{} = state) do
    if state.world && state.world == Scenario.world(state.scenario) do
      %{state | world: nil}
    else
      state
    end
  end

  defp share_url_for(%RunState{} = state) do
    case RunState.to_query(state) do
      query when map_size(query) == 0 -> "/"
      query -> "/?" <> URI.encode_query(query)
    end
  end

  defp build_run_state(socket, world) do
    assigns = socket.assigns

    canonical_run_state(%RunState{
      scenario: Map.get(assigns, :scenario, Scenario.default_id()),
      seed: Map.get(assigns, :seed, @seed),
      tx_power: Map.get(assigns, :tx_power, @default_tx_power),
      link_budget: Map.get(assigns, :link_budget, ApiParams.default_link_budget()),
      modulation: Map.get(assigns, :modulation, :qpsk),
      tx_gain_dbi: Map.get(assigns, :tx_gain_dbi, ApiParams.default_antenna_gain()),
      rx_gain_dbi: Map.get(assigns, :rx_gain_dbi, ApiParams.default_antenna_gain()),
      sample_rate: Map.get(assigns, :sample_rate, ApiParams.default_sample_rate()),
      carrier_freq_hz: Map.get(assigns, :carrier_freq_hz, ApiParams.default_carrier_freq()),
      noise_power: Map.get(assigns, :noise_power, @default_noise_power),
      noise_figure_db: Map.get(assigns, :noise_figure_db, ApiParams.default_noise_figure_db()),
      bandwidth_hz: Map.get(assigns, :bandwidth_hz, ApiParams.default_bandwidth_hz()),
      cable_loss_db: Map.get(assigns, :cable_loss_db, ApiParams.default_cable_loss_db()),
      world: world
    })
  end

  defp sync_run_state(socket) do
    world =
      case Map.get(socket.assigns, :run_state) do
        %RunState{world: world} -> world
        _other -> nil
      end

    sync_run_state(socket, world)
  end

  defp sync_run_state(socket, world) do
    state = build_run_state(socket, world)

    assign(socket,
      run_state: state,
      share_url: share_url_for(state),
      config_text: RunState.to_text(state),
      config_input: ""
    )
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

  defp run_state_opts(%RunState{} = state) do
    [
      seed: state.seed,
      noise_power: state.noise_power,
      tx_power: state.tx_power,
      link_budget: state.link_budget,
      modulation: Map.get(state, :modulation, :qpsk),
      tx_gain_dbi: state.tx_gain_dbi,
      rx_gain_dbi: state.rx_gain_dbi,
      delay_scale: StatisticalTDL.default_delay_scale(),
      sample_rate: state.sample_rate,
      carrier_freq_hz: state.carrier_freq_hz,
      noise_figure_db: state.noise_figure_db,
      bandwidth_hz: state.bandwidth_hz,
      cable_loss_db: state.cable_loss_db,
      world: state.world
    ]
  end

  # Applies a decoded RunState (URL params or imported config): assigns the
  # scalar options, then restarts SimServer when the canonical state changed
  # (or rebuilds the frame when no sim is running). An unchanged state (the
  # handle_params echo of our own push_patch) only re-syncs the share assigns.
  defp apply_run_state(socket, %RunState{} = decoded) do
    state = canonical_run_state(decoded)
    current = Map.get(socket.assigns, :run_state)

    changed? =
      is_nil(current) or
        RunState.to_query(canonical_run_state(current)) != RunState.to_query(state)

    socket =
      socket
      |> put_field_error("config", nil)
      |> assign(
        scenario: state.scenario,
        seed: state.seed,
        tx_power: state.tx_power,
        link_budget: state.link_budget,
        modulation: Map.get(state, :modulation, :qpsk),
        tx_gain_dbi: state.tx_gain_dbi,
        rx_gain_dbi: state.rx_gain_dbi,
        sample_rate: state.sample_rate,
        carrier_freq_hz: state.carrier_freq_hz,
        noise_power: state.noise_power,
        noise_figure_db: state.noise_figure_db,
        bandwidth_hz: state.bandwidth_hz,
        cable_loss_db: state.cable_loss_db,
        panel: %{socket.assigns.panel | tx_power: state.tx_power}
      )
      |> sync_run_state(state.world)

    if changed?, do: restart_with_run_state(socket, state), else: socket
  end

  defp restart_with_run_state(socket, %RunState{} = state) do
    effective_world = state.world || Scenario.world(state.scenario)

    case socket.assigns.sim do
      nil ->
        frame = build_frame(state.scenario, run_state_opts(state))

        socket
        |> put_frame(frame)
        |> push_event("sim_frame", frame)
        |> set_scene_baseline(effective_world)

      pid ->
        SimSupervisor.stop_sim(pid)
        if ref = socket.assigns.sim_ref, do: Process.demonitor(ref, [:flush])

        case start_sim(state.scenario, run_state_opts(state)) do
          {:ok, new_pid} ->
            ref = Process.monitor(new_pid)
            socket = assign(socket, sim: new_pid, sim_ref: ref)

            case safe_current_frame(new_pid) do
              {:ok, frame} ->
                socket
                |> put_frame(frame)
                |> push_event("sim_frame", frame)
                |> set_scene_baseline(effective_world)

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
            |> assign(sim: pid, sim_ref: ref, running: running?)
            |> put_frame(frame)
            |> push_event("sim_frame", frame)
            |> set_scene_baseline(Scenario.world(socket.assigns.scenario))
            |> sync_run_state(nil)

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
