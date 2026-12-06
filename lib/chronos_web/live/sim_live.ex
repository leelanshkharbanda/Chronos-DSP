defmodule ChronosWeb.SimLive do
  @moduledoc """
  Live, browser-driven view of one propagation simulation session.

  Each connected browser owns a supervised `Chronos.SimServer`. The page pushes
  complete frames to two hooks: a canvas scene renderer and an ECharts telemetry
  panel.
  """

  use ChronosWeb, :live_view

  alias Phoenix.LiveView.JS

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

  @seed 7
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
           assign(socket,
             error: "Could not start the simulation: #{inspect(reason)}",
             running: false
           )}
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
            assign(socket, running: false, error: "Simulation error: #{reason}")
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

    {:noreply, assign(socket, sim: nil, sim_ref: nil, running: false, error: message)}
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
          {:noreply, assign(socket, error: "Simulation error: #{reason}")}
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

  def handle_event("undo", _params, socket) do
    case {socket.assigns.sim, socket.assigns.undo_stack} do
      {pid, [world | rest]} when is_pid(pid) ->
        case SimServer.update_world(pid, world) do
          :ok ->
            socket = assign(socket, undo_stack: rest)

            case safe_next_frame(pid) do
              {:ok, frame} ->
                {:noreply,
                 socket
                 |> put_frame(frame)
                 |> push_event("sim_frame", frame)
                 |> refresh_scene_dirty(world)}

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

  def handle_event("speed", %{"ms" => ms}, socket) when is_binary(ms) do
    with {value, ""} when value in @speed_values <- Integer.parse(ms) do
      if socket.assigns.sim, do: SimServer.set_tick_ms(socket.assigns.sim, value)
      {:noreply, assign(socket, speed_ms: value)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("noise", %{"value" => value}, socket) when is_binary(value) do
    with {noise, ""} when noise in @noise_values <- Float.parse(value) do
      if socket.assigns.sim, do: SimServer.set_noise_power(socket.assigns.sim, noise)
      {:noreply, assign(socket, noise_power: noise)}
    else
      _ -> {:noreply, socket}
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
      {:noreply, socket}
    end
  end

  # -- Editing panel (#35): every value is re-validated server-side ---------

  def handle_event("set_tx_power", %{"value" => value}, socket) when is_binary(value) do
    with {tx_power, ""} <- Integer.parse(value),
         {:ok, tx_power} <- ApiParams.validate_tx_power(tx_power) do
      if socket.assigns.sim, do: SimServer.set_tx_power(socket.assigns.sim, tx_power)

      {:noreply,
       assign(socket,
         tx_power: tx_power,
         panel: %{socket.assigns.panel | tx_power: tx_power}
       )}
    else
      _ -> {:noreply, socket}
    end
  end

  # Link-budget mode (#63): a render option, validated server-side. Invalid
  # values are rejected uniformly and leave the selection untouched.
  def handle_event("link_budget", %{"value" => value}, socket) when is_binary(value) do
    with {:ok, mode} <- ApiParams.validate_link_budget(value) do
      if socket.assigns.sim, do: SimServer.set_link_budget(socket.assigns.sim, mode)
      {:noreply, assign(socket, link_budget: mode)}
    else
      _ -> {:noreply, socket}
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
  # shared range. Invalid values are rejected uniformly and leave the
  # selection untouched. Higher rates resolve multipath delays into distinct
  # taps, but a fixed-length block then covers a shorter time span and the NIF
  # does proportionally more work per second of signal.
  def handle_event("sample_rate", %{"value" => value}, socket) when is_binary(value) do
    with {rate, ""} <- Float.parse(value),
         {:ok, rate} <- ApiParams.validate_sample_rate(rate) do
      if socket.assigns.sim, do: SimServer.set_sample_rate(socket.assigns.sim, rate)
      {:noreply, assign(socket, sample_rate: rate)}
    else
      _ -> {:noreply, socket}
    end
  end

  # Statistical TDL delay scale (#65): a render option on the statistical
  # scenario, validated server-side against the shared range. The scaling is
  # illustrative time scaling, not a calibration. Invalid values (or the event
  # outside the statistical scenario) leave the current scale untouched.
  def handle_event("delay_scale", %{"value" => value}, socket) when is_binary(value) do
    if socket.assigns.scenario == "statistical_tdl" do
      with {scale, ""} <- Float.parse(value),
           {:ok, scale} <- ApiParams.validate_delay_scale(scale) do
        if socket.assigns.sim, do: SimServer.set_delay_scale(socket.assigns.sim, scale)
        {:noreply, assign(socket, delay_scale: scale)}
      else
        _ -> {:noreply, socket}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("set_wall_attenuation", %{"id" => id, "value" => value}, socket)
      when is_binary(id) and is_binary(value) do
    apply_float_panel_edit(socket, value, &ApiParams.validate_attenuation/1, fn world, db ->
      PanelEdit.set_wall_attenuation(world, id, db)
    end)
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
    apply_float_panel_edit(socket, value, &ApiParams.validate_z/1, fn world, z ->
      PanelEdit.set_node_z(world, id, z)
    end)
  end

  def handle_event("set_wall_z", %{"id" => id, "value" => value}, socket)
      when is_binary(id) and is_binary(value) do
    apply_float_panel_edit(socket, value, &ApiParams.validate_z/1, fn world, z ->
      PanelEdit.set_wall_z(world, id, z)
    end)
  end

  def handle_event("set_wall_material", %{"id" => id, "value" => value}, socket)
      when is_binary(id) do
    case ApiParams.validate_material(value) do
      {:ok, material} ->
        apply_panel_edit(socket, fn world, _bounds ->
          PanelEdit.set_wall_material(world, id, material)
        end)

      {:error, _message} ->
        {:noreply, socket}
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
        <section class="panel scene-panel">
          <div class="panel-head">
            <div>
              <h2>Scene</h2>
              <p><%= scenario_name(@scenario) %></p>
            </div>
            <div class="scene-head-meta">
              <div class="segmented view-toggle" role="group" aria-label="Canvas view">
                <button
                  class={["segment", @view_mode == "top_down" && "is-active"]}
                  phx-click="view_mode"
                  phx-value-mode="top_down"
                  aria-pressed={to_string(@view_mode == "top_down")}
                  title="Top-down XY view"
                >
                  Top-down
                </button>
                <button
                  class={["segment", @view_mode == "isometric" && "is-active"]}
                  phx-click="view_mode"
                  phx-value-mode="isometric"
                  aria-pressed={to_string(@view_mode == "isometric")}
                  title="2:1 isometric view with painter's-algorithm depth sorting"
                >
                  Isometric
                </button>
                <button
                  class={["segment", @view_mode == "three_d" && "is-active"]}
                  phx-click="view_mode"
                  phx-value-mode="three_d"
                  aria-pressed={to_string(@view_mode == "three_d")}
                  title="Freely orbitable 3D view (WebGL2; falls back to Canvas 2D)"
                >
                  3D
                </button>
              </div>
              <span class="tick">tick <%= @frame.tick %></span>
            </div>
          </div>

          <div
            id="sim-canvas"
            class="scene-canvas"
            phx-hook="SimCanvas"
            phx-update="ignore"
            data-snap={@snap_to_grid}
            data-view={@view_mode}
          >
            <canvas aria-label={view_canvas_label(@view_mode)}></canvas>
          </div>

          <div
            id="sim-3d"
            class="scene-3d"
            phx-hook="ThreeScene"
            phx-update="ignore"
            data-view={@view_mode}
            hidden
          >
            <p class="scene-3d-hint" aria-hidden="true">
              Drag to orbit · scroll to zoom · right-drag to pan
            </p>
            <p class="scene-3d-loading" role="status" hidden>Loading 3D...</p>
            <button type="button" class="scene-3d-reset" hidden>Reset view</button>
            <p class="scene-3d-note" role="status" hidden></p>
          </div>

          <div class="legend">
            <span><i class="swatch tx"></i>Transmitter</span>
            <span><i class="swatch rx"></i>Receiver</span>
            <span><i class="swatch los"></i>Line of sight</span>
            <span><i class="swatch reflection"></i>Reflection</span>
            <span><i class="swatch wall"></i>Wall</span>
          </div>
        </section>

        <aside class="side">
          <section class="stats" aria-label="Link metrics">
            <div class="stat">
              <span>Paths</span>
              <strong><%= @frame.metrics.path_count %></strong>
            </div>
            <div class="stat">
              <span>BER</span>
              <strong><%= format_ber(@frame.metrics.ber) %></strong>
            </div>
            <div class="stat">
              <span>RX power</span>
              <strong>
                <%= rx_power_value(@frame.metrics) %><span class="stat-unit"><%= rx_power_unit(
                  @frame.metrics.link_budget_mode
                ) %></span>
              </strong>
            </div>
            <div class="stat">
              <span>Link budget</span>
              <span class="stat-chip"><%= link_budget_mode_label(
                @frame.metrics.link_budget_mode
              ) %></span>
            </div>
            <div class="stat">
              <span>FSPL</span>
              <strong><%= format_db(@frame.metrics.fspl_db) %> dB</strong>
            </div>
            <div class="stat">
              <span>Scene</span>
              <strong><%= length(@frame.nodes) %>n / <%= length(@frame.walls) %>w</strong>
            </div>
          </section>

          <section class="panel controls">
            <div class="panel-head compact">
              <h2>Controls</h2>
              <span class="muted"><%= speed_label(@speed_ms) %></span>
            </div>

            <div class="button-row">
              <button class="button primary" phx-click="toggle">
                <%= if @running, do: "Pause", else: "Play" %>
              </button>
              <button class="button" phx-click="step">Step</button>
              <button class="button ghost" phx-click="reset">Reset</button>
              <div
                class="export-control"
                phx-click-away={
                  @export_menu_open &&
                    (JS.push("close_export_menu") |> JS.focus(to: "#export-trigger"))
                }
              >
                <button
                  id="export-trigger"
                  class={["button ghost", @export_menu_open && "is-active"]}
                  phx-click="toggle_export_menu"
                  aria-expanded={to_string(@export_menu_open)}
                  title="Export CSV from the built-in scenario"
                >
                  Export CSV
                </button>
                <div
                  :if={@export_menu_open}
                  class="export-menu"
                  phx-window-keydown={
                    JS.push("close_export_menu") |> JS.focus(to: "#export-trigger")
                  }
                  phx-key="Escape"
                >
                  <a :for={link <- export_links(assigns)} href={link.href} download={link.file}>
                    <%= link.label %>
                  </a>
                  <p :if={@custom_world} class="export-note is-warning">
                    This world has been edited — export reflects the built-in
                    <%= scenario_name(@scenario) %> scenario, not your edits.
                  </p>
                  <p class="export-note">
                    CSV re-simulates the scenario at 0.1 s/tick with the live seed,
                    TX power and sample rate; noise is fixed by the export API (0.01).
                  </p>
                  <p :if={@scenario == "statistical_tdl"} class="export-note">
                    Export uses the default delay scale (1.0); the delay-scale
                    control is not an export parameter in this slice.
                  </p>
                </div>
              </div>
              <button
                class="button ghost"
                phx-click="undo"
                disabled={@undo_stack == []}
                title="Undo the last edit (Ctrl/Cmd+Z)"
              >
                Undo
              </button>
              <button
                class="button ghost"
                phx-click="revert_to_saved"
                disabled={not @scene_dirty}
                title="Restore the last saved/loaded snapshot"
              >
                Revert to saved
              </button>
              <button
                class={["button ghost", @snap_to_grid && "is-active"]}
                phx-click="toggle_snap"
                aria-pressed={to_string(@snap_to_grid)}
                title="Snap canvas drags to the drawn grid"
              >
                Snap grid
              </button>
            </div>

            <div class="control-group">
              <span class="control-label">Speed</span>
              <div class="segmented" role="group" aria-label="Speed">
                <button
                  :for={speed <- @speeds}
                  class={["segment", @speed_ms == speed.ms && "is-active"]}
                  phx-click="speed"
                  phx-value-ms={speed.ms}
                  aria-pressed={to_string(@speed_ms == speed.ms)}
                >
                  <%= speed.label %>
                </button>
              </div>
            </div>

            <div class="control-group">
              <span class="control-label">Noise</span>
              <div class="segmented" role="group" aria-label="Noise">
                <button
                  :for={noise <- @noise_levels}
                  class={["segment", @noise_power == noise.value && "is-active"]}
                  phx-click="noise"
                  phx-value-value={noise.value}
                  aria-pressed={to_string(@noise_power == noise.value)}
                >
                  <%= noise.label %>
                </button>
              </div>
            </div>

            <div class="control-group">
              <span class="control-label">Scenario</span>
              <div class="segmented wrap" role="group" aria-label="Scenario">
                <button
                  :for={scenario <- @scenarios}
                  class={["segment", @scenario == scenario.id && "is-active"]}
                  phx-click="scenario"
                  phx-value-id={scenario.id}
                  title={scenario.description}
                  aria-pressed={to_string(@scenario == scenario.id)}
                >
                  <%= scenario.name %>
                </button>
              </div>
            </div>

            <div :if={@scenario == "statistical_tdl"} class="control-group tdl-controls">
              <label class="control-label" for="delay-scale">Delay scale</label>
              <form class="slider-row" onsubmit="return false;">
                <input
                  type="number"
                  id="delay-scale"
                  name="value"
                  min={format_scale(elem(@delay_scale_range, 0))}
                  max={format_scale(elem(@delay_scale_range, 1))}
                  step="0.1"
                  value={format_scale(@delay_scale)}
                  phx-change="delay_scale"
                  phx-debounce="150"
                />
                <span class="slider-value">×<%= format_scale(@delay_scale) %></span>
              </form>
              <p id="tdl-readout" class="muted tdl-readout">
                <%= tdl_profile_label(@tdl_profile) %> profile · rms delay spread <%= format_ns(
                  @tdl_rms_delay_spread_ns * @delay_scale
                ) %> ns
              </p>
              <p class="muted tdl-note">Illustrative time scaling - not a calibration.</p>
            </div>

            <form class="control-group" onsubmit="return false;">
              <label class="control-label" for="sample-rate">Sample rate</label>
              <select id="sample-rate" name="value" phx-change="sample_rate">
                <option
                  :for={rate <- @sample_rates}
                  value={sample_rate_value(rate)}
                  selected={@sample_rate == rate}
                >
                  <%= sample_rate_label(rate) %>
                </option>
              </select>
              <p class="muted sample-rate-note">
                48 kHz is flat for indoor multipath (T_s &gt;&gt; delay spread);
                10/100 MHz resolve taps into distinct samples. Higher rates shorten
                each block's time span and cost more NIF work per second.
              </p>
            </form>

            <form class="control-group" onsubmit="return false;">
              <label class="control-label" for="link-budget">Link budget</label>
              <select id="link-budget" name="value" phx-change="link_budget">
                <option
                  :for={mode <- @link_budget_modes}
                  value={mode}
                  selected={@link_budget == mode}
                >
                  <%= link_budget_label(mode) %>
                </option>
              </select>
              <p class="muted link-budget-readout">
                TX <%= format_gain(@tx_gain_dbi) %> dBi · RX <%= format_gain(@rx_gain_dbi) %> dBi
                <%= if @frame.metrics.link_budget_mode == "absolute" do %>
                  · RX <%= format_db(Map.get(@frame.metrics, :received_power_dbm)) %> dBm · Noise <%= format_db(
                    Map.get(@frame.metrics, :noise_power_dbm)
                  ) %> dBm · SNR <%= format_db(Map.get(@frame.metrics, :snr_db)) %> dB
                <% end %>
              </p>
            </form>

            <div class="control-group antenna-gains">
              <span class="control-label">Antenna gains</span>
              <form class="slider-row" onsubmit="return false;">
                <label class="slider-label" for="tx-gain">TX</label>
                <input
                  type="range"
                  id="tx-gain"
                  name="value"
                  min={format_gain(elem(@antenna_gain_range, 0))}
                  max={format_gain(elem(@antenna_gain_range, 1))}
                  step="0.5"
                  value={@tx_gain_dbi}
                  disabled={@link_budget == :normalized}
                  phx-change="set_tx_gain"
                  phx-debounce="150"
                />
                <span class="slider-value"><%= format_gain(@tx_gain_dbi) %> dBi</span>
              </form>
              <form class="slider-row" onsubmit="return false;">
                <label class="slider-label" for="rx-gain">RX</label>
                <input
                  type="range"
                  id="rx-gain"
                  name="value"
                  min={format_gain(elem(@antenna_gain_range, 0))}
                  max={format_gain(elem(@antenna_gain_range, 1))}
                  step="0.5"
                  value={@rx_gain_dbi}
                  disabled={@link_budget == :normalized}
                  phx-change="set_rx_gain"
                  phx-debounce="150"
                />
                <span class="slider-value"><%= format_gain(@rx_gain_dbi) %> dBi</span>
              </form>
              <p class="muted antenna-gain-note">
                Gains apply in physical and absolute modes (Friis Gt/Gr) and are
                disabled in normalized mode, where the path model uses unit gain
                at one metre (1/d).
              </p>
            </div>
          </section>

          <section class="panel scenes-panel" aria-label="Saved scenes">
            <div class="panel-head compact">
              <h2>Scenes</h2>
              <span class="muted scene-count"><%= length(@scenes) %>/<%= @max_scenes %> scenes</span>
            </div>

            <span class={["scene-state", @scene_dirty && "is-dirty"]}>
              <span :if={@scene_dirty} class="dirty-dot" aria-hidden="true"></span>
              <%= if @scene_dirty, do: "Dirty — live world differs from the last snapshot", else: "Clean — matches the last saved/loaded snapshot" %>
            </span>

            <form id="scene-save" phx-submit="save_scene" class="scene-save-form">
              <input
                type="text"
                id="scene-name"
                name="name"
                value={@scene_name_input}
                phx-change="set_scene_name"
                phx-debounce="200"
                maxlength="64"
                placeholder="scene-name"
                aria-label="Scene name"
                autocomplete="off"
              />
              <button class="button primary" type="submit">Save scene</button>
            </form>

            <p
              :if={@scene_message}
              class={["banner", @scene_message.kind == :error && "banner-error", @scene_message.kind == :info && "banner-info"]}
              role={if @scene_message.kind == :error, do: "alert", else: "status"}
            >
              <%= @scene_message.text %>
            </p>

            <div class="control-group">
              <span class="control-label">Load a scene (replaces the current world)</span>
              <p :if={@scenes == []} class="muted empty-note">
                No saved scenes yet. Save the current world to create one.
              </p>
              <ul :if={@scenes != []} class="scene-list">
                <li :for={name <- @scenes} class="scene-row">
                  <button
                    class="button ghost scene-load"
                    phx-click="load_scene"
                    phx-value-name={name}
                    title={"Load #{name} — replaces the current world"}
                  >
                    <%= name %>
                  </button>
                  <button
                    class="button ghost small"
                    phx-click="delete_scene"
                    phx-value-name={name}
                    aria-label={"Delete #{name}"}
                    title={"Delete #{name}"}
                  >
                    Delete
                  </button>
                </li>
              </ul>
            </div>

            <p class="muted eviction-note">
              Capped at <%= @max_scenes %> scenes; when full, the oldest scene (by
              modification time) is evicted first. Scenes are ephemeral — they
              vanish on redeploy.
            </p>
          </section>

          <section class="panel edit-panel" aria-label="Scene editing">
            <div class="panel-head compact">
              <h2>Editing</h2>
              <span class="muted"><%= @panel.wall_count %>/<%= @panel.max_walls %> walls</span>
            </div>

            <div class="control-group">
              <label class="control-label" for="tx-power">TX power</label>
              <form class="slider-row" onsubmit="return false;">
                <input
                  type="range"
                  id="tx-power"
                  name="value"
                  min="0"
                  max="30"
                  step="1"
                  value={@panel.tx_power}
                  phx-change="set_tx_power"
                  phx-debounce="150"
                />
                <span class="slider-value"><%= @panel.tx_power %> dBm</span>
              </form>
            </div>

            <div class="control-group">
              <span class="control-label">Node height (z)</span>
              <form :for={node <- @panel.nodes} class="field-row" phx-value-id={node.id} onsubmit="return false;">
                <label for={"node-z-#{node.id}"}><%= node.id %></label>
                <input
                  type="number"
                  id={"node-z-#{node.id}"}
                  name="value"
                  min="-5"
                  max="5"
                  step="0.1"
                  value={format_z(node.z)}
                  phx-change="set_node_z"
                  phx-value-id={node.id}
                  phx-debounce="300"
                />
                <span class="muted">m</span>
              </form>
            </div>

            <div class="control-group">
              <div class="wall-head">
                <span class="control-label">Walls</span>
                <button
                  class="button ghost"
                  phx-click="add_wall"
                  disabled={@panel.wall_count >= @panel.max_walls}
                  title="Add a short default wall near the scene center"
                >
                  Add wall
                </button>
              </div>

              <p :if={@panel.walls == []} class="muted empty-note">
                No walls in this scene. Add one to edit its material and height.
              </p>

              <div :for={wall <- @panel.walls} class="wall-card" id={"wall-card-#{wall.id}"}>
                <div class="wall-card-head">
                  <strong><%= wall.id %></strong>
                  <button
                    class="button ghost small"
                    phx-click="remove_wall"
                    phx-value-id={wall.id}
                    title={"Remove #{wall.id}"}
                  >
                    Remove
                  </button>
                </div>

                <form class="field-row" phx-value-id={wall.id} onsubmit="return false;">
                  <label for={"wall-material-#{wall.id}"}>Material</label>
                  <select
                    id={"wall-material-#{wall.id}"}
                    name="value"
                    phx-change="set_wall_material"
                    phx-value-id={wall.id}
                  >
                    <option
                      :for={material <- @materials}
                      value={material.id}
                      selected={to_string(material.id) == wall.material}
                    >
                      <%= material.name %>
                    </option>
                  </select>
                </form>

                <form phx-value-id={wall.id} onsubmit="return false;">
                  <label class="checkbox-row" for={"wall-auto-#{wall.id}"}>
                    <input
                      type="checkbox"
                      id={"wall-auto-#{wall.id}"}
                      name="auto"
                      value="true"
                      checked={wall.auto}
                      phx-change="set_wall_auto"
                      phx-value-id={wall.id}
                    />
                    Auto (use material)
                  </label>
                </form>

                <form class="slider-row" phx-value-id={wall.id} onsubmit="return false;">
                  <input
                    type="range"
                    id={"wall-att-#{wall.id}"}
                    name="value"
                    min="0"
                    max="40"
                    step="0.5"
                    value={wall.display_attenuation}
                    disabled={wall.auto}
                    phx-change="set_wall_attenuation"
                    phx-value-id={wall.id}
                    phx-debounce="150"
                    aria-label={"#{wall.id} attenuation override"}
                  />
                  <span class="slider-value">
                            <%= if wall.auto, do: "auto · #{wall.material_reflection_db} dB", else: "#{wall.attenuation_db} dB" %>
                  </span>
                </form>

                <form class="field-row" phx-value-id={wall.id} onsubmit="return false;">
                  <label for={"wall-z-#{wall.id}"}>Height (z)</label>
                  <input
                    type="number"
                    id={"wall-z-#{wall.id}"}
                    name="value"
                    min="-5"
                    max="5"
                    step="0.1"
                    value={format_z(wall.z)}
                    phx-change="set_wall_z"
                    phx-value-id={wall.id}
                    phx-debounce="300"
                  />
                  <span class="muted">m</span>
                </form>
              </div>
            </div>
          </section>
          <section class="panel telemetry">
            <div class="panel-head compact">
              <h2>Telemetry</h2>
              <span class="muted">first receiver</span>
            </div>

            <div id="dsp-charts" phx-hook="DspCharts" phx-update="ignore" class="chart-grid">
              <figure class="chart-card">
                <figcaption>Constellation</figcaption>
                <div id="chart-constellation" class="chart"></div>
              </figure>
              <figure class="chart-card">
                <figcaption>Waveform</figcaption>
                <div id="chart-waveform" class="chart"></div>
              </figure>
              <figure class="chart-card">
                <figcaption>Spectrum</figcaption>
                <div id="chart-spectrum" class="chart"></div>
              </figure>
              <figure class="chart-card">
                <figcaption>BER history</figcaption>
                <div id="chart-ber" class="chart"></div>
              </figure>
            </div>
          </section>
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

  defp apply_float_panel_edit(socket, raw_value, validator, edit) do
    with {parsed, ""} <- Float.parse(raw_value),
         {:ok, value} <- validator.(parsed) do
      apply_panel_edit(socket, fn world, _bounds -> edit.(world, value) end)
    else
      _ -> {:noreply, socket}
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
  # out-of-range or non-numeric values, SimServer clamps as defence in depth,
  # and the next frame is pushed so the metrics agree with the readout even
  # while the simulation is paused.
  defp apply_antenna_gain(socket, key, raw_value, validator) do
    if socket.assigns.link_budget == :normalized do
      {:noreply, socket}
    else
      with {gain, ""} <- Float.parse(raw_value),
           {:ok, gain} <- validator.(gain) do
        socket = assign(socket, [{key, gain}])

        case socket.assigns.sim do
          nil ->
            {:noreply, socket}

          pid ->
            :ok = set_antenna_gain(pid, key, gain)

            case safe_current_frame(pid) do
              {:ok, frame} ->
                {:noreply, socket |> put_frame(frame) |> push_event("sim_frame", frame)}

              {:error, reason} ->
                {:noreply, assign(socket, error: "Simulation error: #{reason}")}
            end
        end
      else
        _ -> {:noreply, socket}
      end
    end
  end

  defp set_antenna_gain(pid, :tx_gain_dbi, gain), do: SimServer.set_tx_gain_dbi(pid, gain)
  defp set_antenna_gain(pid, :rx_gain_dbi, gain), do: SimServer.set_rx_gain_dbi(pid, gain)

  # One validated panel commit: fetch the live world, apply the pure edit,
  # then share the drag-commit path (undo push, world replace, re-render).
  defp apply_panel_edit(socket, edit) do
    case socket.assigns.sim do
      nil ->
        {:noreply, socket}

      pid ->
        with {:ok, world, bounds} <- safe_get_world(pid),
             {:ok, updated} <- edit.(world, bounds) do
          commit_world(socket, pid, world, updated)
        else
          {:error, reason} ->
            Logger.warning("Rejected panel edit: #{inspect(reason)}")
            {:noreply, socket}
        end
    end
  end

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

  defp put_scene_message(socket, kind, text) do
    assign(socket, scene_message: %{kind: kind, text: text})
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

  defp format_z(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: 1)
  end

  defp format_z(_value), do: "0.0"

  defp format_ber(value) when is_number(value) do
    :erlang.float_to_binary(value, decimals: 4)
  end

  defp format_ber(_value), do: "—"

  defp format_power(value) when is_number(value) do
    value
    |> :erlang.float_to_binary(decimals: 4)
  end

  defp format_power(_value), do: "—"

  # RX power readout (#72 craft pass): the unit follows the link-budget mode.
  # Absolute mode reports the aggregate dBm metric; physical (Friis) mode
  # reports the linear sample power in dB; normalized stays linear.
  defp rx_power_value(%{link_budget_mode: "absolute"} = metrics) do
    format_db(Map.get(metrics, :received_power_dbm))
  end

  defp rx_power_value(%{link_budget_mode: "physical"} = metrics) do
    format_db(linear_to_db(metrics.received_power))
  end

  defp rx_power_value(metrics), do: format_power(metrics.received_power)

  defp rx_power_unit("absolute"), do: "dBm"
  defp rx_power_unit("physical"), do: "dB"
  defp rx_power_unit(_mode), do: "linear"

  defp link_budget_mode_label("normalized"), do: "Normalized"
  defp link_budget_mode_label("physical"), do: "Physical"
  defp link_budget_mode_label("absolute"), do: "Absolute"
  defp link_budget_mode_label(mode), do: to_string(mode)

  defp linear_to_db(value) when is_number(value) and value > 0, do: 10 * :math.log10(value)
  defp linear_to_db(_value), do: nil

  defp format_db(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: 2)
  end

  defp format_db(_value), do: "—"

  defp format_gain(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: 1)
  end

  defp format_gain(_value), do: "—"

  defp format_scale(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, [:compact, decimals: 3])
  end

  defp format_scale(_value), do: "1.0"

  defp format_ns(value) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: 1)
  end

  defp tdl_profile_label(profile) do
    profile
    |> to_string()
    |> String.split("_")
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp link_budget_label(:normalized), do: "Normalized (1/d)"
  defp link_budget_label(:physical), do: "Physical (Friis)"
  defp link_budget_label(:absolute), do: "Absolute (dBm + noise)"
  defp link_budget_label(mode), do: to_string(mode)

  defp sample_rate_label(48_000.0), do: "48 kHz (default)"
  defp sample_rate_label(10_000_000.0), do: "10 MHz (high rate)"
  defp sample_rate_label(100_000_000.0), do: "100 MHz (high rate)"

  # Readable, exact option values: "48000.0" instead of HEEx's "4.8e4".
  defp sample_rate_value(rate) when is_number(rate) do
    :erlang.float_to_binary(rate * 1.0, [:compact, decimals: 6])
  end

  defp speed_label(ms) do
    Enum.find_value(@speeds, "#{ms} ms", fn speed -> if speed.ms == ms, do: speed.label end)
  end

  defp scenario_name(id) do
    Scenario.name(id)
  end

  defp scenario_description(id) do
    Enum.find_value(Scenario.list(), fn scenario ->
      if scenario.id == id, do: scenario.description
    end) || ""
  end

  # Canvas projection labels (#71, 3D in #72). Only "top_down", "isometric",
  # and "three_d" reach the assign; unknown values fall back to top-down.
  defp view_canvas_label("isometric"), do: "Isometric view of the simulated scene"
  defp view_canvas_label("three_d"), do: "3D view of the simulated scene"
  defp view_canvas_label(_mode), do: "Top-down view of the simulated scene"

  defp view_footer("isometric"), do: "Isometric view · 2:1 projection"
  defp view_footer("three_d"), do: "3D view · free orbit (WebGL2)"
  defp view_footer(_mode), do: "Top-down view · XY projection"
end
