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

  alias Chronos.DSP
  alias Chronos.FloorReference
  alias Chronos.Material
  alias Chronos.PanelEdit
  alias Chronos.PlaybackCadence
  alias Chronos.Project
  alias Chronos.Project.Case, as: ProjectCase
  alias Chronos.RunState
  alias Chronos.Scenario
  alias Chronos.SceneEdit
  alias Chronos.SceneSnapshot
  alias Chronos.SimFrame
  alias Chronos.SimServer
  alias Chronos.SimSupervisor
  alias Chronos.SpatialProbe
  alias Chronos.Timestep
  alias Chronos.World
  alias ChronosWeb.ApiParams
  alias Chronos.TeachingLabs
  alias ChronosWeb.TeachingLabPanel
  alias ChronosWeb.BenchComparison
  alias ChronosWeb.FloorReferenceControls
  alias ChronosWeb.LocalProjects
  alias ChronosWeb.LocalProjects.Panel, as: LocalProjectPanel
  alias ChronosWeb.{RFBench, RFConfiguration}
  alias ChronosWeb.SpatialControls
  alias ChronosWeb.WorldAuthoring

  # Undo history depth (#37): pre-edit worlds, newest first; the oldest entry
  # drops once the stack exceeds the cap.
  @undo_depth 50
  @wall_lab_path "/studio/labs/one-wall"

  @noise_levels [
    %{label: "Off", value: 0.0},
    %{label: "Low", value: 0.01},
    %{label: "Medium", value: 0.05},
    %{label: "High", value: 0.15}
  ]

  @noise_values Enum.map(@noise_levels, & &1.value)

  @impl true
  def mount(params, session, socket) do
    case studio_start(socket.assigns.live_action, params, session) do
      {:ok, context} ->
        mount_studio(socket, context, session)

      {:error, _not_available} ->
        lab? = socket.assigns.live_action == :teaching_lab

        destination =
          cond do
            lab? -> "/studio/labs"
            LocalProjects.enabled?(session) -> "/studio/projects"
            true -> "/studio"
          end

        message =
          if lab?,
            do: "This saved lab could not be opened.",
            else: "This local project could not be opened."

        {:ok,
         socket
         |> put_flash(:error, message)
         |> redirect(to: destination)}
    end
  end

  defp mount_studio(socket, context, session) do
    initial_run_state = context.settings
    teaching = Map.get(context, :teaching)
    guided? = socket.assigns.live_action == :wall_lab
    bench_workspace? = guided? || is_map(teaching) || is_map(context.local_session)
    frame = opening_frame(context)

    socket =
      socket
      |> assign_run_settings(initial_run_state)
      |> assign(
        frame: frame,
        frame_revision: nil,
        scenarios: Scenario.list(),
        tick_ms: Timestep.tick_ms(),
        noise_levels: @noise_levels,
        link_budget_modes: ApiParams.link_budget_modes(),
        modulation_schemes: ApiParams.modulation_schemes(),
        antenna_gain_range: ApiParams.antenna_gain_range(),
        carrier_freqs: ApiParams.carrier_freq_presets(),
        sample_rates: ApiParams.sample_rate_presets(),
        materials: Material.list(),
        panel: panel_view(frame, initial_run_state.tx_power, initial_run_state.carrier_freq_hz),
        running: false,
        playback_cadence: %PlaybackCadence{},
        # Canvas projection: 3D is the default; the toggle pushes the mode
        # to the hooks, which own the drawing.
        view_mode: "three_d",
        show_first_run_cue: !bench_workspace?,
        show_wall_guide: guided?,
        teaching: teaching,
        show_teaching_guide: is_map(teaching),
        bench_workspace: bench_workspace?,
        authored_world:
          is_struct(initial_run_state.world, World) ||
            (context.item != nil && context.item.checkpoint.baseline_custom_world),
        local_project_session: context.local_session,
        local_project_draft: context.draft,
        local_project_ready: false,
        local_projects_enabled: LocalProjects.enabled?(session),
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
        scene_dirty: false,
        baseline: nil,
        bench_comparison: nil,
        bench_comparing: false,
        bench_inspection_revision: nil,
        rf_draft: nil,
        rf_case: nil,
        rf_revision: nil,
        rf_dirty: false,
        rf_problem: nil,
        undo_stack: [],
        redo_stack: [],
        world_edit_selection: nil,
        floor_reference: nil,
        run_state: initial_run_state,
        share_url: share_url_for(initial_run_state),
        config_text: RunState.to_text(initial_run_state),
        config_export_error: nil,
        config_input: "",
        local_patch_params: nil,
        spatial_config: %{mode: "legacy", receiver: nil, serving: nil, policy: nil},
        spatial_revision: nil,
        spatial_timeline_id: nil,
        spatial_walking: false,
        spatial_error: nil
      )

    if connected?(socket) do
      case start_opening(context, frame) do
        {:ok, pid, opened_frame} ->
          ref = Process.monitor(pid)
          schedule_playback(System.monotonic_time(:millisecond) + Timestep.tick_ms())

          {:ok,
           socket
           |> assign(
             sim: pid,
             sim_ref: ref,
             running: !bench_workspace?,
             local_project_ready: is_map(context.local_session)
           )
           |> put_frame(opened_frame)
           |> set_scene_baseline()
           |> push_start_frame(opened_frame)
           |> restore_rf_case(context.item)}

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

  defp studio_start(:teaching_lab, %{"lab_id" => id} = params, _session) do
    with {:ok, context} <- TeachingLabs.select(id, params["view"]),
         {:ok, json} <- TeachingLabs.export(context, :json) do
      item = %{context.item | receiver_id: context.run["receiver"]}

      {:ok,
       %{
         settings: item.settings,
         item: item,
         draft: nil,
         local_session: nil,
         teaching: %{context: context, result: json |> IO.iodata_to_binary() |> Jason.decode!()}
       }}
    end
  end

  defp studio_start(:local_project, params, session) do
    with {:ok, %{draft: draft, case: item}} <- LocalProjects.load(params, session) do
      {:ok, %{settings: item.settings, item: item, draft: draft, local_session: session}}
    end
  end

  defp studio_start(:local_project_new, params, session) do
    if LocalProjects.enabled?(session) do
      settings =
        if params["world"] == "blank" do
          %{RunState.new() | world: World.new(), bounds: SceneEdit.authoring_bounds()}
        else
          RunState.new()
        end

      {:ok, %{settings: settings, item: nil, draft: nil, local_session: session}}
    else
      {:error, :not_authorized}
    end
  end

  defp studio_start(action, _params, _session) do
    settings = if action == :wall_lab, do: wall_lab_settings(), else: RunState.new()
    {:ok, %{settings: settings, item: nil, draft: nil, local_session: nil}}
  end

  defp opening_frame(%{item: nil, settings: settings}),
    do: build_frame(settings.scenario, RunState.session_opts(settings))

  defp opening_frame(%{item: item}) do
    checkpoint = item.checkpoint
    settings = %{item.settings | world: checkpoint.world, bounds: checkpoint.bounds}
    opts = Keyword.put(RunState.session_opts(settings), :receiver_id, receiver_for(item))
    build_frame(settings.scenario, opts)
  end

  defp start_opening(%{item: nil, settings: settings}, frame) do
    with {:ok, pid} <- start_sim(settings.scenario, RunState.session_opts(settings)),
         do: {:ok, pid, frame}
  end

  defp start_opening(%{item: item}, _frame), do: start_stored_case(item)

  defp receiver_for(%ProjectCase{} = item) do
    Enum.find_value(World.nodes_by_type(item.checkpoint.world, :rx), fn node ->
      if to_string(node.id) == item.receiver_id, do: node.id
    end)
  end

  @impl true
  def handle_info({:playback_tick, due}, socket) do
    started = System.monotonic_time(:millisecond)
    socket = play_one_frame(socket)
    completed = System.monotonic_time(:millisecond)

    if socket.assigns.running do
      {next, cadence} =
        PlaybackCadence.next(socket.assigns.playback_cadence, due, started, completed)

      schedule_playback(next)
      {:noreply, assign(socket, playback_cadence: cadence)}
    else
      schedule_playback(completed + Timestep.tick_ms())
      {:noreply, assign(socket, playback_cadence: %PlaybackCadence{})}
    end
  end

  def handle_info(:tick, socket), do: {:noreply, play_one_frame(socket)}

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{assigns: %{sim_ref: ref}} = socket) do
    message =
      case reason do
        :normal -> nil
        :shutdown -> nil
        {:shutdown, _} -> nil
        other -> "Simulation stopped: #{inspect(other)}"
      end

    socket =
      socket
      |> assign(sim: nil, sim_ref: nil, running: false)
      |> push_event("bench_measurement_stale", %{})

    {:noreply, if(message, do: put_error(socket, message), else: socket)}
  end

  def handle_info(
        {LocalProjectPanel, :autosave, token},
        %{assigns: %{local_project_ready: true}} = socket
      ) do
    send_update(LocalProjectPanel, id: "local-project", autosave: token)
    {:noreply, socket}
  end

  def handle_info(
        {LocalProjectPanel, :open_case, %ProjectCase{} = item},
        %{assigns: %{local_project_session: session, local_project_ready: true}} = socket
      ) do
    with true <- LocalProjects.enabled?(session),
         {:ok, pid, frame} <- start_stored_case(item) do
      if old = socket.assigns.sim, do: SimSupervisor.stop_sim(old)
      if ref = socket.assigns.sim_ref, do: Process.demonitor(ref, [:flush])

      next =
        socket
        |> assign_run_settings(item.settings)
        |> assign(
          sim: pid,
          sim_ref: Process.monitor(pid),
          running: false,
          baseline: nil,
          bench_comparison: nil,
          bench_comparing: false,
          bench_inspection_revision: nil,
          authored_world: item.checkpoint.baseline_custom_world
        )
        |> put_frame(frame)
        |> set_scene_baseline()
        |> push_event("baseline_cleared", %{})
        |> push_start_frame(frame)
        |> sync_selected_run_state()
        |> restore_rf_case(item)

      send_update(LocalProjectPanel, id: "local-project", opened_case: item.id)
      {:noreply, next}
    else
      _reason ->
        send_update(LocalProjectPanel, id: "local-project", case_error: true)
        {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp schedule_playback(due) do
    Process.send_after(self(), {:playback_tick, due}, due, abs: true)
  end

  defp play_one_frame(%{assigns: %{sim: sim, running: true}} = socket) when is_pid(sim) do
    case safe_step(sim) do
      {:ok, frame} ->
        socket
        |> put_frame(frame)
        |> push_studio_frame(frame, "advance")

      {:error, reason} ->
        socket
        |> assign(running: false)
        |> put_error("Simulation error: #{reason}")
    end
  end

  defp play_one_frame(socket), do: socket

  @impl true
  def handle_params(_params, _url, %{assigns: %{local_project_session: session}} = socket)
      when is_map(session),
      do: {:noreply, socket}

  def handle_params(_params, _url, %{assigns: %{live_action: :teaching_lab}} = socket),
    do: {:noreply, socket}

  def handle_params(params, _url, %{assigns: %{live_action: :wall_lab}} = socket)
      when map_size(params) == 0 do
    {:noreply, socket |> assign(running: false) |> apply_run_state(wall_lab_settings(), true)}
  end

  def handle_params(params, _url, socket) do
    local_patch? = socket.assigns.local_patch_params == params
    socket = assign(socket, local_patch_params: nil)

    case RunState.from_query(params) do
      {:ok, _state} when local_patch? ->
        {:noreply, socket}

      {:ok, state} ->
        selected? = Map.has_key?(params, "settings_version")
        socket = if selected?, do: assign(socket, running: false), else: socket
        {:noreply, apply_run_state(socket, state, selected?)}

      {:error, reason} ->
        {:noreply, put_field_error(socket, "config", "Invalid URL parameters: #{reason}")}
    end
  end

  @impl true
  def handle_event("toggle", _params, socket) do
    if socket.assigns.sim do
      paused? = socket.assigns.running
      socket = assign(socket, running: !paused?, error: nil, playback_cadence: %PlaybackCadence{})
      {:noreply, if(paused?, do: sync_selected_run_state(socket), else: socket)}
    else
      {:noreply, restart_simulation(socket, true)}
    end
  end

  def handle_event("step", _params, socket) do
    if socket.assigns.sim do
      case safe_step(socket.assigns.sim) do
        {:ok, frame} ->
          {:noreply,
           socket
           |> put_frame(frame)
           |> push_studio_frame(frame, "advance")
           |> sync_selected_run_state()}

        {:error, reason} ->
          {:noreply, put_error(socket, "Simulation error: #{reason}")}
      end
    else
      socket = restart_simulation(socket, socket.assigns.running)
      if socket.assigns.sim, do: handle_event("step", %{}, socket), else: {:noreply, socket}
    end
  end

  def handle_event("reset", _params, socket) do
    {:noreply, LocalProjects.note_edit(socket, reset_simulation(socket))}
  end

  def handle_event("pin_baseline", params, socket) do
    if rf_stale?(socket.assigns) do
      {:noreply,
       put_error(
         socket,
         "Measure the current RF settings before pinning, or use the raw scene preview instead."
       )}
    else
      pin_baseline(params, socket)
    end
  end

  def handle_event("rf_bind", _, %{assigns: %{bench_workspace: true}} = socket) do
    draft =
      RFConfiguration.bind(
        socket.assigns.frame.nodes,
        state_from_assigns(socket.assigns),
        socket.assigns.rf_draft
      )

    {:noreply,
     socket
     |> assign(rf_draft: draft, rf_dirty: true, rf_problem: nil)
     |> push_event("bench_focus", %{target: "rf-source-mode"})}
  end

  def handle_event("rf_clear", _, %{assigns: %{bench_workspace: true}} = socket) do
    next =
      socket
      |> restore_rf_case(nil)
      |> push_event("bench_focus", %{target: "rf-bind"})

    {:noreply, if(socket.assigns.rf_case, do: LocalProjects.note_edit(socket, next), else: next)}
  end

  def handle_event("rf_settings_change", params, %{assigns: %{rf_draft: %{} = draft}} = socket) do
    next = RFConfiguration.update(draft, params)

    if next == draft do
      {:noreply, socket}
    else
      {:noreply, assign(socket, rf_draft: next, rf_dirty: true, rf_problem: nil)}
    end
  end

  def handle_event("rf_measure", params, %{assigns: %{rf_draft: %{} = draft}} = socket) do
    draft = RFConfiguration.update(draft, params)
    selected = socket.assigns

    result =
      with :ok <- rf_measurement_allowed(selected, params, draft),
           {:ok, document} <- RFConfiguration.document(draft),
           {:ok, item} <- LocalProjects.capture(selected.sim, draft.receiver, document),
           true <- item.settings.tick == selected.frame.tick do
        {:ok, item}
      else
        false -> RFConfiguration.invalid("problem", "The stage tick changed. Measure again.")
        {:error, %Project.Error{} = error} -> {:error, RFConfiguration.input_error(error, draft)}
        {:error, _} = error -> error
      end

    case result do
      {:ok, item} ->
        if selected.local_project_ready && LocalProjects.enabled?(selected.local_project_session),
          do: send_update(LocalProjectPanel, id: "local-project", edited_case: item)

        {:noreply,
         socket
         |> restore_rf_case(item)
         |> push_event("bench_focus", %{target: "rf-reading-title"})}

      {:error, problem} ->
        {:noreply,
         socket
         |> assign(rf_draft: draft, rf_dirty: true, rf_problem: problem)
         |> push_event("bench_focus", %{target: "rf-" <> problem.control})}
    end
  end

  def handle_event("rf_measure", _, socket), do: {:noreply, socket}
  def handle_event("rf_settings_change", _, socket), do: {:noreply, socket}
  def handle_event("rf_bind", _, socket), do: {:noreply, socket}
  def handle_event("rf_clear", _, socket), do: {:noreply, socket}

  def handle_event("toggle_teaching_guide", _params, socket) do
    {:noreply, update(socket, :show_teaching_guide, &(!&1))}
  end

  def handle_event("toggle_wall_guide", _params, socket) do
    {:noreply, update(socket, :show_wall_guide, &(!&1))}
  end

  def handle_event("clear_baseline", _params, socket) do
    {:noreply,
     socket
     |> assign(baseline: nil, bench_comparison: nil, bench_comparing: false)
     |> push_event("baseline_cleared", %{})}
  end

  def handle_event("bench_compare", _params, %{assigns: %{bench_workspace: true}} = socket) do
    cond do
      socket.assigns.running ->
        {:noreply, put_error(socket, "Pause before comparing frames.")}

      socket.assigns.bench_comparison &&
          socket.assigns.bench_inspection_revision == socket.assigns.frame_revision ->
        {:noreply,
         socket
         |> assign(bench_comparing: true)
         |> push_event("bench_comparison_opened", %{
           reused: true,
           frame_revision: socket.assigns.frame_revision
         })}

      true ->
        with %{bench_case: %{} = baseline} <- socket.assigns.baseline,
             %{} = variant <- maybe_bench_case(socket) do
          {:noreply,
           socket
           |> assign(
             bench_comparison: %{baseline: baseline, variant: variant},
             bench_comparing: true
           )
           |> push_event("bench_comparison_opened", %{
             reused: false,
             frame_revision: socket.assigns.frame_revision
           })}
        else
          _missing ->
            {:noreply, put_error(socket, "Pin a frame with a receiver before comparing.")}
        end
    end
  end

  def handle_event("bench_close_compare", _params, socket) do
    {:noreply,
     socket |> assign(bench_comparing: false) |> push_event("bench_comparison_closed", %{})}
  end

  def handle_event(
        "bench_open_case",
        _params,
        %{assigns: %{local_project_session: session}} = socket
      )
      when is_map(session),
      do: {:noreply, socket}

  def handle_event(
        "bench_open_case",
        %{"side" => side},
        %{assigns: %{bench_comparing: true, bench_comparison: %{} = comparison}} = socket
      )
      when side in ["baseline", "variant"] do
    selected = if side == "baseline", do: comparison.baseline, else: comparison.variant

    case start_bench_case(selected) do
      {:ok, pid, frame} ->
        SimSupervisor.stop_sim(socket.assigns.sim)
        if socket.assigns.sim_ref, do: Process.demonitor(socket.assigns.sim_ref, [:flush])

        next =
          socket
          |> assign_run_settings(selected.settings)
          |> assign(
            sim: pid,
            sim_ref: Process.monitor(pid),
            running: false,
            view_mode: selected.view_mode,
            authored_world: selected.checkpoint.baseline_custom_world,
            undo_stack: selected.undo_stack,
            redo_stack: selected.redo_stack,
            world_edit_selection: selected.world_edit_selection,
            scene_dirty: selected.scene_dirty,
            bench_comparing: false
          )
          |> put_frame(frame)
          |> push_event("view_mode", %{mode: selected.view_mode})
          |> put_floor_reference(selected.checkpoint.world.floor_reference)
          |> push_start_frame(frame)
          |> sync_selected_run_state()
          |> restore_rf_case(selected.rf_case)
          |> push_event("bench_case_opened", %{side: side})

        {:noreply, assign(next, bench_inspection_revision: next.assigns.frame_revision)}

      {:error, _reason} ->
        {:noreply,
         put_error(socket, "Could not reopen this frame. The current session was kept.")}
    end
  end

  def handle_event("undo", _params, socket), do: restore_edit(socket, :undo_stack, :redo_stack)
  def handle_event("redo", _params, socket), do: restore_edit(socket, :redo_stack, :undo_stack)

  def handle_event("world_select", %{"selection" => key}, socket)
      when is_binary(key) and byte_size(key) <= 256 do
    {:noreply, assign(socket, world_edit_selection: key)}
  end

  def handle_event("world_edit", params, socket) when is_map(params) do
    with pid when is_pid(pid) <- socket.assigns.sim,
         {:ok, snapshot} <- safe_snapshot(pid),
         {:ok, updated} <-
           WorldAuthoring.apply_edit(
             snapshot.world,
             params,
             snapshot.tick,
             is_map(socket.assigns.local_project_session)
           ) do
      commit_world(put_field_error(socket, "world_edit", nil), pid, snapshot, updated, [])
    else
      {:error, reason} ->
        {:noreply, put_field_error(socket, "world_edit", WorldAuthoring.error(reason))}

      _unavailable ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "floor_reference",
        params,
        %{assigns: %{local_project_session: session}} = socket
      )
      when is_map(session) do
    with true <- LocalProjects.enabled?(session),
         {:ok, reference} <- FloorReference.load(params) do
      edit_floor_reference(socket, reference)
    else
      _ ->
        {:noreply,
         put_field_error(
           socket,
           "floor_reference",
           "Choose a valid PNG or JPEG and two different pixels. Check the measured distance and anchor."
         )}
    end
  end

  def handle_event(
        "remove_floor_reference",
        _,
        %{assigns: %{local_project_session: session}} = socket
      )
      when is_map(session) do
    if LocalProjects.enabled?(session),
      do: edit_floor_reference(socket, nil),
      else: {:noreply, socket}
  end

  def handle_event("revert_to_saved", _params, socket) do
    case socket.assigns do
      %{sim: pid, scene_dirty: true} when is_pid(pid) ->
        revert_to_saved(socket, pid)

      _ ->
        {:noreply, socket}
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

  def handle_event("spatial_config", params, socket) do
    with {:ok, {world, opts}} <- spatial_selected(socket),
         {:ok, receiver} <- SpatialProbe.resolve_receiver(world, params["receiver"]),
         {:ok, policy} <-
           SpatialProbe.studio_policy(world, params["mode"], params["serving"], opts) do
      config = %{
        mode: params["mode"],
        receiver: to_string(receiver.id),
        serving: params["serving"],
        policy: policy
      }

      {:noreply,
       socket
       |> assign(spatial_config: config, spatial_error: nil)
       |> push_studio_frame(socket.assigns.frame)}
    else
      {:error, reason} -> {:noreply, assign(socket, spatial_error: spatial_error(reason))}
    end
  end

  def handle_event("spatial_walk_recording", %{"recording" => recording}, socket)
      when is_boolean(recording),
      do: {:noreply, assign(socket, spatial_walking: recording)}

  def handle_event("spatial_probe", params, socket) do
    response =
      with false <- socket.assigns.running,
           true <- params["revision"] == to_string(socket.assigns.spatial_revision),
           {:ok, point} <- spatial_point(params),
           {:ok, {world, opts}} <- spatial_selected(socket),
           config = socket.assigns.spatial_config,
           {:ok, result} <-
             SpatialProbe.render(world, config.receiver, point, config.policy, opts) do
        %{result: result, frame_revision: socket.assigns.spatial_revision}
      else
        {:error, reason} -> %{error: spatial_error(reason)}
        _ -> %{error: "The selected frame changed. Pause and calculate again."}
      end

    {:noreply, push_event(socket, "spatial_probe_result", response)}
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
            :ok = SimServer.set_scenario(pid, id, reset_channel?: true)

            case safe_current_frame(pid) do
              {:ok, frame} ->
                socket
                |> assign_scenario_settings(id)
                |> put_frame(frame)
                |> push_start_frame(frame)
                |> set_scene_baseline()
                |> sync_run_state(nil)
                |> then(&LocalProjects.note_edit(socket, &1))

              {:error, reason} ->
                sync_run_state(
                  socket
                  |> assign_scenario_settings(id)
                  |> assign(error: "Simulation error: #{reason}")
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
         patch_run_state_url(updated_socket, studio_patch_url(updated_socket), replace: true)}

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
         patch_run_state_url(updated_socket, studio_patch_url(updated_socket), replace: true)}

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

  def handle_event("add_wall", %{"source" => "wall-guide"}, socket) do
    {:noreply, updated} = handle_event("add_wall", %{}, socket)

    next =
      if length(updated.assigns.frame.walls) > length(socket.assigns.frame.walls),
        do: push_event(updated, "bench_focus", %{target: "wall-lab-compare"}),
        else: updated

    {:noreply, next}
  end

  def handle_event("add_wall", _params, socket) do
    apply_panel_edit(
      socket,
      fn world, bounds -> PanelEdit.add_wall(world, bounds) end,
      nil,
      nil,
      keep_bounds: true
    )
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
  # Copy and import patch the canonical URL without applying their own
  # navigation a second time. Opening the resulting link independently
  # pauses on its selected frame, even when that frame is the default.

  def handle_event(
        "copy_share_url",
        _params,
        %{assigns: %{local_project_session: session}} = socket
      )
      when is_map(session),
      do: {:noreply, put_error(socket, "Use the portable project export to replay this case.")}

  def handle_event("copy_share_url", _params, socket) do
    socket = sync_selected_run_state(socket)

    case socket.assigns.share_url do
      "" ->
        {:noreply, socket}

      url ->
        {:noreply,
         socket
         |> patch_run_state_url(studio_patch_url(socket))
         |> push_event("copy_share_url", %{url: url})}
    end
  end

  def handle_event(
        "import_config",
        _params,
        %{assigns: %{local_project_session: session}} = socket
      )
      when is_map(session),
      do:
        {:noreply,
         put_error(socket, "Import a portable project from Projects to open different settings.")}

  def handle_event("import_config", %{"config" => text}, socket) when is_binary(text) do
    case RunState.from_text(text) do
      {:ok, state} ->
        socket = socket |> assign(running: false) |> apply_run_state(state, true)
        {:noreply, patch_run_state_url(socket, studio_patch_url(socket))}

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
    <main id="app-shell" class={["shell", @bench_workspace && "measurement-shell"]} data-authored-world={if(is_map(@local_project_session), do: "true", else: "false")} phx-hook="UndoKeys">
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
            <h1><%= if @bench_workspace, do: "Chronos Studio", else: "Chronos-DSP" %></h1>
            <p><%= if @bench_workspace, do: "Measurement bench", else: "Real-time wireless propagation lab" %></p>
          </div>
        </div>
        <div class="topbar-right">
          <a :if={!@bench_workspace || @bench_comparing} class="button ghost small" href="/studio">Start</a>
          <span
            id="playback-status"
            class={["status", @running && "is-live"]}
            role="status"
          >
            <span class="status-dot" aria-hidden="true"></span>
            <%= cond do %>
              <% @running && @playback_cadence.slow? -> %>Live · running slower
              <% @running -> %>Live
              <% !@sim && @error -> %>Stopped
              <% true -> %>Paused
            <% end %>
          </span>
          <span
            class={["engine-badge", @nif_loaded && "is-native"]}
            title={if @nif_loaded, do: "Native Rust signal renderer", else: "Elixir reference renderer"}
          >
            <%= cond do %>
              <% !@nif_loaded && @bench_workspace -> %>Reference engine
              <% !@nif_loaded -> %>Reference fallback
              <% @bench_workspace -> %>Native engine
              <% true -> %>Native NIF
            <% end %>
          </span>
          <a id="bench-saved-labs" class="button ghost small" href="/studio/labs">Saved labs</a>
          <button type="button" class="button ghost small topbar-cmd-btn" data-lab-menu aria-expanded="false" title="Quick RF scenarios (not saved cases)">RF presets</button>
          <details :if={@bench_workspace} class="bench-exports">
            <summary class="button ghost small">Export</summary>
            <div>
              <button type="button" class="button ghost small" data-action="snapshot-png">Stage PNG</button>
              <button type="button" class="button ghost small" data-action="copy-scene-json">Copy scene JSON</button>
              <button type="button" class="button ghost small" data-action="export-report"><%= if @rf_case, do: "Raw preview report", else: "RF report" %></button>
            </div>
          </details>
          <button :if={!@bench_workspace} type="button" class="button ghost small topbar-cmd-btn" data-action="snapshot-png" title="Save stage PNG snapshot">PNG</button>
          <button :if={!@bench_workspace} type="button" class="button ghost small topbar-cmd-btn" data-action="copy-scene-json" title="Copy scene JSON to clipboard">JSON</button>
          <button :if={!@bench_workspace} type="button" class="button ghost small topbar-cmd-btn" data-action="export-report" title="Download Markdown RF engineering report">Report</button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="command-palette" title="Command palette (Cmd/Ctrl+K)">Commands <kbd>⌘K</kbd></button>
          <button type="button" class="button ghost small topbar-cmd-btn" data-action="shortcuts" title="Keyboard shortcuts (?)">?</button>
        </div>
      </header>

      <p :if={@error} class="banner banner-error" role="alert"><%= @error %></p>
      <p :if={@rf_case} id="rf-stage-preview" class="teaching-lab-preview">
        Stage and ordinary plots: raw geometry preview. Open RF Experiment for the separate measurement.
      </p>
      <p :if={@teaching && @teaching.context.run["experiment"] && !@show_teaching_guide} class="teaching-lab-preview">
        Live raw preview. Reopen the guide for the saved experiment policy and evidence.
      </p>
      <.live_component
        :if={@local_project_session && (@local_project_ready || @local_project_draft)}
        module={LocalProjectPanel}
        id="local-project"
        draft={@local_project_draft}
        session={@local_project_session}
        sim={@sim}
        rf_stale={rf_stale?(assigns)}
        rf_case={@rf_case}
      />

      <.transport_controls
        :if={@bench_workspace && !@bench_comparing}
        bench
        allow_revert={!@local_project_session}
        tick={@frame.tick}
        running={@running}
        frame_revision={@frame_revision}
        baseline={@baseline}
        undo_stack={@undo_stack}
        scene_dirty={@scene_dirty}
      >
        <:actions>
          <button
            id="bench-open-compare"
            type="button"
            class="button ghost small"
            phx-click="bench_compare"
            disabled={@running || is_nil(@baseline) || @bench_comparing}
          >
            Compare
          </button>
          <button id="bench-inspector-toggle" type="button" class="button ghost small" aria-controls="inspector-rail">
            Properties
          </button>
          <button
            :if={@live_action == :wall_lab}
            id="bench-guide-toggle"
            type="button"
            class="button ghost small"
            phx-click="toggle_wall_guide"
            aria-controls="wall-lab-guide"
            aria-expanded={to_string(@show_wall_guide)}
          >
            Guide
          </button>
          <button
            :if={@teaching}
            id="teaching-guide-toggle"
            type="button"
            class="button ghost small"
            phx-click="toggle_teaching_guide"
            aria-controls="teaching-lab-guide"
            aria-expanded={to_string(@show_teaching_guide)}
          >
            Guide
          </button>
        </:actions>
      </.transport_controls>

      <BenchComparison.panel
        :if={@bench_comparing}
        comparison={@bench_comparison}
        returnable={!@local_project_session}
      />

      <section class="workspace" hidden={@bench_comparing}>
        <nav :if={@bench_workspace} class="bench-spine" aria-label="Workbench cases">
          <a href={if @local_projects_enabled, do: "/studio/projects", else: "/studio"} aria-label={if @local_projects_enabled, do: "Projects", else: "Studio start"}>
            <span aria-hidden="true">←</span> <span class="bench-spine-label"><%= if @local_projects_enabled, do: "Projects", else: "Studio start" %></span>
          </a>
          <h2 class="bench-spine-label">Case</h2>
          <p aria-label={"Active case: " <> bench_case_name(@frame, @scenario, @authored_world)}>
            <span class="bench-case-mark">V</span> <span class="bench-spine-label"><%= bench_case_name(@frame, @scenario, @authored_world) %></span>
          </p>
          <p :if={@baseline} aria-label={"Pinned: " <> bench_case_name(@baseline.frame, @baseline.run_state.scenario, @baseline.authored_world)}>
            <span class="bench-case-mark is-pinned">B</span>
            <span class="bench-spine-label"><%= bench_case_name(@baseline.frame, @baseline.run_state.scenario, @baseline.authored_world) %> · t<%= @baseline.frame.tick %></span>
          </p>
        </nav>
        <div class="workspace-main">
          <.scene_stage
            authored_world={@authored_world}
            scenario={@scenario}
            view_mode={@view_mode}
            show_first_run_cue={@show_first_run_cue}
            show_tick={!@bench_workspace}
            tick={@frame.tick}
            frame={@frame}
          >
            <:caption :if={@live_action == :wall_lab}>
              <section
                id="wall-lab-guide"
                class="studio-lab-intro"
                aria-labelledby="wall-lab-title"
                aria-hidden={to_string(!@show_wall_guide)}
                inert={!@show_wall_guide}
              >
                <h2 id="wall-lab-title">One wall, same tick</h2>
                <%= cond do %>
                  <% @running -> %>
                    <p>Pause the clock to compare a fixed frame.</p>
                    <button id="wall-lab-pause" type="button" class="button small" phx-click="toggle">Pause</button>
                  <% !@baseline -> %>
                    <p>Start with a pinned frame. Adding a wall should be the only change.</p>
                    <button
                      id="wall-lab-pin"
                      type="button"
                      class="button primary small"
                      phx-click="pin_baseline"
                      phx-value-frame_revision={@frame_revision}
                    >
                      Pin baseline for this lab
                    </button>
                  <% @frame.walls == [] -> %>
                    <p>Add the default concrete wall at x = 0.70 m.</p>
                    <button id="wall-lab-add" type="button" class="button primary small" phx-click="add_wall" phx-value-source="wall-guide">Add concrete wall</button>
                  <% true -> %>
                    <p>Read the transmission and diffraction paths. Undo restores the original geometry at this tick.</p>
                    <div class="bench-guide-actions">
                      <button id="wall-lab-undo" type="button" class="button small" phx-click="undo" disabled={@undo_stack == []}>Undo wall</button>
                      <button id="wall-lab-compare" type="button" class="button primary small" phx-click="bench_compare">Compare</button>
                    </div>
                <% end %>
              </section>
            </:caption>
            <:caption :if={@teaching}>
              <TeachingLabPanel.guide
                context={@teaching.context}
                result={@teaching.result}
                shown={@show_teaching_guide}
              />
            </:caption>
          </.scene_stage>
          <.stats_strip frame={@frame} baseline={@baseline} compact={@bench_workspace} />
          <div
            id="bench-dock-splitter"
            class="dock-splitter"
            data-splitter="dock"
            role="separator"
            aria-orientation="horizontal"
            aria-controls="evidence-dock"
            tabindex="0"
            aria-label="Resize evidence dock"
            title={if @bench_workspace, do: "Arrow keys or drag to resize · Enter to collapse or restore", else: "Arrow keys or drag to resize · Double-click to reset"}
          ></div>
          <.telemetry_panel />
        </div>

        <div class="rail-splitter" data-splitter="rail" role="separator" aria-orientation="vertical" tabindex="0" aria-label="Resize inspector" title="Drag to resize · double-click to reset"></div>
        <aside class="side" id="inspector-rail" aria-label="Properties">
          <div :if={@bench_workspace} class="bench-inspector-heading">
            <h2>Properties</h2>
            <button id="bench-inspector-close" type="button" class="button ghost small">Close</button>
          </div>
          <div class="rail-tabs" role="tablist" aria-label="Inspector">
            <button type="button" role="tab" class="rail-tab is-active" id="rail-tab-controls" aria-controls="rail-panel-controls" data-rail-tab="controls" aria-selected="true" tabindex="0">Controls</button>
            <button type="button" role="tab" class="rail-tab" id="rail-tab-scene" aria-controls="rail-panel-scene" data-rail-tab="scene" aria-selected="false" tabindex="-1">Scene &amp; Walls</button>
            <button :if={@bench_workspace} type="button" role="tab" class="rail-tab" id="rail-tab-rf" aria-controls="rail-panel-rf" data-rail-tab="rf" aria-selected="false" tabindex="-1">RF Experiment</button>
            <button :if={!@local_project_session} type="button" role="tab" class="rail-tab" id="rail-tab-share" aria-controls="rail-panel-share" data-rail-tab="share" aria-selected="false" tabindex="-1">Config</button>
          </div>
          <div id="rail-panel-controls" class="rail-page" data-rail-page="controls" role="tabpanel" aria-labelledby="rail-tab-controls">
          <.controls_panel
            field_errors={@field_errors}
            running={@running}
            show_transport={!@bench_workspace}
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
            frame_revision={@frame_revision}
            baseline={@baseline}
            undo_stack={@undo_stack}
            scene_dirty={@scene_dirty}
          />
          </div>
          <div :if={@bench_workspace} id="rail-panel-rf" class="rail-page" data-rail-page="rf" role="tabpanel" aria-labelledby="rail-tab-rf" hidden>
            <RFBench.controls
              draft={@rf_draft}
              case={@rf_case}
              problem={@rf_problem}
              bound={@rf_draft && RFConfiguration.bound?(@rf_draft, @frame.nodes) || false}
              stale={rf_stale?(assigns)}
              running={@running}
              tick={@frame.tick}
              revision={@frame_revision}
            />
          </div>
          <div :if={!@local_project_session} id="rail-panel-share" class="rail-page" data-rail-page="share" role="tabpanel" aria-labelledby="rail-tab-share" hidden>
          <.config_panel
            share_url={@share_url}
            config_text={@config_text}
            config_export_error={@config_export_error}
            config_input={@config_input}
            field_errors={@field_errors}
          />
          </div>
          <div id="rail-panel-scene" class="rail-page" data-rail-page="scene" role="tabpanel" aria-labelledby="rail-tab-scene" hidden>
          <WorldAuthoring.controls
            frame={@frame}
            selection={@world_edit_selection}
            materials={@materials}
            error={@field_errors["world_edit"]}
            can_undo={@undo_stack != []}
            can_redo={@redo_stack != []}
            blank_link={@local_projects_enabled}
            motion_enabled={is_map(@local_project_session)}
          />
          <FloorReferenceControls.controls
            :if={@local_project_session}
            reference={@floor_reference}
            error={@field_errors["floor_reference"]}
          />
          <.editing_panel panel={@panel} materials={@materials} field_errors={@field_errors} />
          <SpatialControls.controls
            nodes={@frame.nodes}
            config={@spatial_config}
            revision={@spatial_revision}
            error={@spatial_error}
            running={@running}
          />
          </div>
        </aside>
      </section>

      <footer class="footer">
        <span><%= view_footer(@view_mode) %></span>
        <span>
          <%= cond do %>
            <% @authored_world -> %>Authored project world
            <% @live_action == :wall_lab -> %><%= bench_case_name(@frame, @scenario, @authored_world) %>
            <% true -> %><%= scenario_description(@scenario) %>
          <% end %>
        </span>
      </footer>
    </main>
    """
  end

  defp pin_baseline(params, socket) do
    revision = socket.assigns.frame_revision
    tick = socket.assigns.frame.tick

    case pin_request(params, revision) do
      {:changed, requested} ->
        {:noreply, push_event(socket, "baseline_pin_rejected", %{frame_revision: requested})}

      :current ->
        case safe_snapshot(socket.assigns.sim) do
          {:ok, %{tick: ^tick} = snapshot} ->
            baseline =
              socket.assigns.frame
              |> baseline_snapshot(snapshot, selected_run_state(socket, snapshot))
              |> Map.put(:frame_revision, revision)
              |> Map.put(:authored_world, socket.assigns.authored_world)
              |> Map.put(:bench_case, maybe_bench_case(socket))

            if socket.assigns.local_project_ready &&
                 LocalProjects.enabled?(socket.assigns.local_project_session) do
              case get_in(baseline, [:bench_case, :rf_case]) do
                %ProjectCase{experiment_evidence: %{}} = item ->
                  send_update(LocalProjectPanel, id: "local-project", pinned_rf_case: item)

                _preview ->
                  :ok
              end
            end

            {:noreply,
             socket
             |> assign(baseline: baseline, bench_comparison: nil, bench_inspection_revision: nil)
             |> push_event("baseline_pinned", %{
               frame_revision: revision,
               tick: tick,
               case_name:
                 if(socket.assigns.bench_workspace,
                   do:
                     bench_case_name(
                       socket.assigns.frame,
                       socket.assigns.scenario,
                       socket.assigns.authored_world
                     )
                 )
             })}

          _not_current ->
            {:noreply, put_error(socket, "Could not pin the current frame.")}
        end
    end
  end

  defp restore_rf_case(socket, %ProjectCase{experiment: %{} = _} = item) do
    assign(socket,
      rf_case: item,
      rf_draft: RFConfiguration.restore(item),
      rf_revision: socket.assigns.frame_revision,
      rf_dirty: false,
      rf_problem: nil
    )
  end

  defp restore_rf_case(socket, _),
    do:
      assign(socket,
        rf_case: nil,
        rf_draft: nil,
        rf_revision: nil,
        rf_dirty: false,
        rf_problem: nil
      )

  defp rf_stale?(assigns) do
    assigns.rf_dirty or
      (!is_nil(assigns.rf_case) and
         (assigns.running or assigns.rf_revision != assigns.frame_revision))
  end

  defp rf_measurement_allowed(assigns, params, draft) do
    cond do
      !assigns.bench_workspace or !is_pid(assigns.sim) ->
        RFConfiguration.invalid("problem", "Wait for the Measurement Bench to connect.")

      assigns.running ->
        RFConfiguration.invalid("problem", "Pause before measuring.")

      !Map.has_key?(params, "rf_revision") or
          pin_request(%{"frame_revision" => params["rf_revision"]}, assigns.frame_revision) !=
            :current ->
        RFConfiguration.invalid(
          "problem",
          "The stage frame changed. Review the current tick and measure again."
        )

      !RFConfiguration.bound?(draft, assigns.frame.nodes) ->
        RFConfiguration.invalid(
          "problem",
          "Scene radio IDs changed. Refresh the bindings and choose the receiver and serving transmitter."
        )

      true ->
        :ok
    end
  end

  defp maybe_bench_case(%{assigns: %{bench_workspace: true, sim: pid}} = socket)
       when is_pid(pid) do
    with {:ok, {settings, checkpoint, receiver, %{frame: frame}}} <-
           SimServer.capture_project(pid, socket.assigns.frame.metrics.rx_id),
         true <- frame == socket.assigns.frame,
         {:ok, scene_baseline} <- SimServer.scene_baseline(pid) do
      %{
        settings: settings,
        checkpoint: checkpoint,
        receiver: receiver,
        frame: frame,
        rf_case: if(rf_stale?(socket.assigns), do: nil, else: socket.assigns.rf_case),
        scene_baseline: scene_baseline,
        view_mode: socket.assigns.view_mode,
        undo_stack: socket.assigns.undo_stack,
        redo_stack: socket.assigns.redo_stack,
        world_edit_selection: socket.assigns.world_edit_selection,
        scene_dirty: socket.assigns.scene_dirty
      }
    else
      _missing -> nil
    end
  catch
    :exit, _reason -> nil
  end

  defp maybe_bench_case(_socket), do: nil

  defp start_stored_case(%ProjectCase{} = item) do
    with {:ok, pid} <-
           SimSupervisor.start_case(item.settings, item.checkpoint, receiver_for(item)) do
      checked_case_frame(pid)
    end
  end

  defp start_bench_case(selected) do
    with {:ok, pid} <-
           SimSupervisor.start_case(selected.settings, selected.checkpoint, selected.receiver,
             scene_baseline: selected.scene_baseline
           ) do
      checked_case_frame(pid)
    end
  end

  defp checked_case_frame(pid) do
    case safe_current_frame(pid) do
      {:ok, frame} ->
        {:ok, pid, frame}

      {:error, reason} ->
        SimSupervisor.stop_sim(pid)
        {:error, reason}
    end
  end

  defp bench_case_name(%{walls: []}, _scenario, true), do: "Authored world"

  defp bench_case_name(%{walls: []}, scenario, false),
    do: scenario |> String.replace("_", " ") |> String.capitalize()

  defp bench_case_name(%{walls: [%{material: material}]}, _scenario, _authored),
    do: String.capitalize(material) <> " wall"

  defp bench_case_name(%{walls: walls}, _scenario, _authored), do: "#{length(walls)} walls"

  defp wall_lab_settings do
    {:ok, settings} = RunState.resolve_settings(%{scenario: "open_field", tick: 7, seed: 1})
    %{settings | model_version: Chronos.Channel.Version.legacy()}
  end

  defp studio_patch_url(%{assigns: %{share_url: "/", live_action: :wall_lab}}),
    do: @wall_lab_path

  defp studio_patch_url(%{assigns: %{share_url: "/?" <> query, live_action: :wall_lab}}),
    do: @wall_lab_path <> "?" <> query

  defp studio_patch_url(socket), do: socket.assigns.share_url

  defp pin_request(%{"frame_revision" => requested}, current)
       when is_binary(requested) and byte_size(requested) <= 20 do
    case Integer.parse(requested) do
      {^current, ""} -> :current
      {revision, ""} -> {:changed, revision}
      _invalid -> {:changed, nil}
    end
  end

  defp pin_request(%{"frame_revision" => _invalid}, _current), do: {:changed, nil}
  defp pin_request(_legacy, _current), do: :current

  defp baseline_snapshot(frame, snapshot, run_state) do
    metrics = frame.metrics
    received_power = Map.get(metrics, :received_power)

    coherent_dbm =
      if is_number(received_power) and received_power > 0,
        do: 10.0 + 10.0 * :math.log10(received_power)

    %{
      frame: frame,
      world: snapshot.world,
      motion: snapshot.held_nodes,
      bounds: snapshot.bounds,
      run_state: run_state,
      ber: Map.get(metrics, :ber),
      rx_power_dbm: Map.get(metrics, :rx_power_dbm) || coherent_dbm,
      snr_db: Map.get(metrics, :snr_db),
      path_count: Map.get(metrics, :path_count),
      received_power: received_power
    }
  end

  defp build_frame(scenario, opts) do
    tick = Keyword.get(opts, :tick, 0)
    seed = Keyword.fetch!(opts, :seed)

    world =
      Keyword.get(opts, :world) ||
        Scenario.advance_ticks(Scenario.world(scenario), scenario, tick)

    render_opts =
      Scenario.channel_opts(scenario)
      |> Keyword.merge(opts)
      |> Keyword.merge(tick: tick, seed: seed, bounds: frame_bounds(opts, scenario))

    world
    |> SimFrame.from_world(render_opts)
    |> Map.put(:effective_seed, SimFrame.effective_seed(seed, tick))
    |> Map.put(:sample_rate, Keyword.fetch!(opts, :sample_rate))
  end

  defp start_sim(scenario, opts) do
    SimSupervisor.start_sim(Keyword.merge(opts, scenario: scenario, owner: self()))
  end

  defp sim_opts(assigns) do
    assigns
    |> state_from_assigns()
    |> RunState.render_opts()
  end

  # Assigns a fresh frame and rebuilds the editing-panel view model from it
  # (the frame already carries every node/wall property the panel displays).
  defp put_frame(socket, frame) do
    socket =
      assign(socket,
        frame: frame,
        panel: panel_view(frame, socket.assigns.tx_power, socket.assigns[:carrier_freq_hz]),
        error: nil
      )

    if RunState.replayable_tick?(frame.tick), do: socket, else: disable_config_export(socket)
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
    socket = assign_scenario_settings(socket, scenario_id)
    frame = build_frame(scenario_id, sim_opts(socket.assigns))

    socket
    |> put_frame(frame)
    |> push_start_frame(frame)
    |> set_scene_baseline()
    |> sync_run_state(nil)
  end

  defp assign_scenario_settings(socket, scenario_id) do
    settings = RunState.scenario_model_defaults(scenario_id)
    assign(socket, Map.merge(settings, %{scenario: scenario_id, authored_world: false}))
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
        {:noreply, sync_run_state(socket)}

      pid ->
        :ok = set.(pid)

        case safe_current_frame(pid) do
          {:ok, frame} ->
            next =
              socket |> put_frame(frame) |> push_studio_frame(frame) |> sync_selected_run_state()

            {:noreply, LocalProjects.note_edit(socket, next)}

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
        with {:ok, snapshot} <- safe_snapshot(pid),
             {:ok, updated} <- edit.(snapshot.world, snapshot.bounds) do
          case commit_world(socket, pid, snapshot, updated, opts) do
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

  defp safe_step(pid) do
    SimServer.step(pid)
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
    with {:ok, snapshot} <- safe_snapshot(pid),
         {:ok, updated} <-
           SceneEdit.apply(snapshot.world, snapshot.bounds, params,
             snap: false,
             grid_step: params["grid_step"],
             rectangular_endpoint: is_map(socket.assigns.local_project_session)
           ) do
      commit_world(socket, pid, snapshot, updated, [])
    else
      {:error, reason} ->
        Logger.warning("Rejected geometry commit: #{inspect(reason)}")
        {:noreply, socket}
    end
  end

  defp edit_floor_reference(socket, reference) do
    with pid when is_pid(pid) <- socket.assigns.sim,
         {:ok, snapshot} <- safe_snapshot(pid) do
      updated = %{snapshot.world | floor_reference: reference}

      commit_world(
        put_field_error(socket, "floor_reference", nil),
        pid,
        snapshot,
        updated,
        keep_bounds: true
      )
    else
      _unavailable -> {:noreply, socket}
    end
  end

  defp put_floor_reference(socket, reference) do
    if socket.assigns.floor_reference == reference do
      socket
    else
      presentation = if reference, do: FloorReference.presentation(reference)

      socket
      |> assign(floor_reference: reference)
      |> push_event("floor_reference", %{reference: presentation})
    end
  end

  defp restore_edit(socket, from, to) do
    case {socket.assigns.sim, Map.fetch!(socket.assigns, from)} do
      {pid, [target | rest]} when is_pid(pid) ->
        with {:ok, current} <- safe_snapshot(pid),
             {:ok, world} <- SimServer.restore_snapshot(pid, target),
             {:ok, frame} <- safe_current_frame(pid) do
          next =
            socket
            |> assign([
              {from, rest},
              {to, Enum.take([current | Map.fetch!(socket.assigns, to)], @undo_depth)}
            ])
            |> put_frame(frame)
            |> put_floor_reference(world.floor_reference)
            |> push_studio_frame(frame)
            |> sync_selected_run_state()
            |> refresh_scene_dirty(world)

          {:noreply, LocalProjects.note_edit(socket, next)}
        else
          {:error, reason} ->
            {:noreply, put_error(socket, "Could not restore the edit: #{inspect(reason)}")}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp commit_world(socket, _pid, %{world: world}, world, _opts), do: {:noreply, socket}

  defp commit_world(socket, pid, snapshot, updated, opts) do
    opts =
      if socket.assigns.authored_world && snapshot.bounds == SceneEdit.authoring_bounds(),
        do: Keyword.put_new(opts, :keep_bounds, true),
        else: opts

    with :ok <- SimServer.update_world(pid, updated, opts),
         {:ok, frame} <- safe_current_frame(pid) do
      next =
        socket
        |> push_undo(snapshot)
        |> assign(show_first_run_cue: false)
        |> put_frame(frame)
        |> put_floor_reference(updated.floor_reference)
        |> push_studio_frame(frame)
        |> sync_selected_run_state()
        |> refresh_scene_dirty(updated)

      {:noreply, LocalProjects.note_edit(socket, next)}
    else
      {:error, reason} ->
        {:noreply, put_error(socket, "Could not apply the edit: #{inspect(reason)}")}
    end
  end

  defp push_undo(socket, snapshot) do
    assign(socket,
      undo_stack: Enum.take([snapshot | socket.assigns.undo_stack], @undo_depth),
      redo_stack: []
    )
  end

  defp safe_snapshot(nil), do: {:error, "process unavailable"}

  defp safe_snapshot(pid) do
    SimServer.snapshot(pid)
  catch
    :exit, reason ->
      Logger.warning("Simulation call failed: #{inspect(reason)}")
      {:error, "process unavailable"}
  end

  defp set_scene_baseline(socket) do
    reference =
      case safe_snapshot(socket.assigns.sim) do
        {:ok, %{world: world}} -> world.floor_reference
        _ -> nil
      end

    socket
    |> assign(scene_dirty: false, undo_stack: [], redo_stack: [])
    |> put_floor_reference(reference)
  end

  defp push_studio_frame(socket, frame, clock_event \\ "refresh") do
    revision = System.unique_integer([:positive, :monotonic])
    state = state_from_assigns(socket.assigns)
    config = socket.assigns.spatial_config
    radio = frame.metrics.radio
    receiver = config.receiver || frame.metrics[:rx_id]
    walk = socket.assigns.spatial_walking && clock_event == "advance"

    {measurement, error} =
      if walk && (config.policy || receiver != frame.metrics[:rx_id]) do
        with {:ok, {world, opts}} <- spatial_selected(socket),
             {:ok, result} <- SpatialProbe.render(world, receiver, nil, config.policy, opts) do
          {result, nil}
        else
          {:error, reason} -> {nil, spatial_error(reason)}
        end
      else
        {nil, nil}
      end

    payload =
      Map.merge(frame, %{
        frame_revision: revision,
        sim_timeline_id: socket.assigns.spatial_timeline_id,
        sim_clock_event: clock_event,
        spatial_source_policy: config.policy,
        spatial_receiver_id: receiver,
        spatial_noise_power: state.noise_power,
        spatial_channel_model: radio.channel_model.name,
        spatial_model_revision: Chronos.Channel.Version.from_opts(RunState.render_opts(state)),
        spatial_run_seed: state.seed,
        spatial_scenario: state.scenario,
        spatial_observation: measurement,
        spatial_error: error
      })

    socket = if error, do: assign(socket, spatial_error: error), else: socket

    socket
    |> assign(frame_revision: revision, spatial_revision: revision)
    |> push_event("sim_frame", payload)
  end

  defp push_start_frame(socket, frame) do
    socket
    |> assign(spatial_timeline_id: System.unique_integer([:positive, :monotonic]))
    |> push_event("sim_history_reset", %{})
    |> push_studio_frame(frame)
  end

  defp spatial_selected(socket) do
    case socket.assigns.sim do
      pid when is_pid(pid) -> SimServer.spatial_selection(pid, socket.assigns.frame.tick)
      _ -> {:error, :stale_spatial_selection}
    end
  catch
    :exit, _ -> {:error, :stale_spatial_selection}
  end

  defp spatial_point(params) do
    case Enum.map(~w(x y z), fn coord ->
           case params[coord] do
             text when is_binary(text) -> Float.parse(text)
             n when is_number(n) -> {n, ""}
             _ -> :error
           end
         end) do
      [{x, ""}, {y, ""}, {z, ""}] -> {:ok, [x, y, z]}
      _ -> {:error, :invalid_point}
    end
  end

  defp spatial_error(%Chronos.SourcePolicy.Error{field: field, message: message}),
    do: field <> ": " <> message

  defp spatial_error(:point_outside_bounds),
    do: "Choose X and Y within the scene footprint and Z between −5 and 5 m."

  defp spatial_error(:unknown_receiver), do: "Choose a receiver that exists in this scene."
  defp spatial_error(:invalid_point), do: "Enter finite X, Y and Z coordinates."
  defp spatial_error(:stale_spatial_selection), do: "The selected tick changed. Try again."
  defp spatial_error(_), do: "The selected source policy or receiver cannot be measured."

  defp revert_to_saved(socket, pid) do
    with {:ok, snapshot} <- SimServer.scene_baseline(pid),
         {:ok, _world} <- SimServer.restore_snapshot(pid, snapshot),
         {:ok, frame} <- safe_current_frame(pid) do
      {:noreply,
       socket
       |> put_frame(frame)
       |> push_studio_frame(frame)
       |> set_scene_baseline()
       |> assign(show_first_run_cue: false)
       |> sync_selected_run_state()}
    else
      {:error, reason} ->
        {:noreply, put_error(socket, "Could not revert the scene: #{inspect(reason)}")}
    end
  end

  defp refresh_scene_dirty(socket, world) do
    case SimServer.scene_baseline(socket.assigns.sim) do
      {:ok, %{world: saved_world}} ->
        assign(socket,
          scene_dirty: SceneSnapshot.from_world(world) != SceneSnapshot.from_world(saved_world)
        )

      {:error, _reason} ->
        socket
    end
  end

  defp reset_simulation(socket) do
    case socket.assigns.sim do
      nil ->
        apply_nil_sim_scenario(socket, socket.assigns.scenario)

      pid ->
        :ok = SimServer.reset(pid)

        case safe_current_frame(pid) do
          {:ok, frame} ->
            socket
            |> put_frame(frame)
            |> push_start_frame(frame)
            |> set_scene_baseline()
            |> sync_selected_run_state()

          {:error, reason} ->
            assign(socket, error: "Simulation error: #{reason}")
        end
    end
  end

  defp frame_bounds(opts, scenario) do
    Keyword.get_lazy(opts, :bounds, fn ->
      case Keyword.get(opts, :world) do
        %World{} = world -> Chronos.Scene.bounds(world)
        _other -> Scenario.bounds(scenario)
      end
    end)
  end

  # -- RunState (URL F2 + plain-text config F3) --------------------------------
  # The canonical run state lives in the `run_state` assign alongside the
  # scalar assigns it mirrors. `share_url`/`config_text` are derived from it
  # on every sync (scenario/option/world/undo/reset/restore), so the URL,
  # the share field and the export textarea can never drift apart.

  defp canonical_run_state(%RunState{} = state) do
    if is_nil(state.bounds) && state.world && state.world == Scenario.world(state.scenario) do
      %{state | world: nil}
    else
      state
    end
  end

  defp patch_run_state_url(socket, url, opts \\ [])

  defp patch_run_state_url(%{assigns: %{local_project_session: session}} = socket, _url, _opts)
       when is_map(session), do: socket

  defp patch_run_state_url(%{assigns: %{live_action: :teaching_lab}} = socket, _url, _opts),
    do: socket

  defp patch_run_state_url(socket, url, opts) do
    params = URI.decode_query(URI.parse(url).query || "")
    socket |> assign(local_patch_params: params) |> push_patch(Keyword.put(opts, :to, url))
  end

  defp share_url_for(%RunState{} = state, selected? \\ false) do
    query = if selected?, do: RunState.to_selected_query(state), else: RunState.to_query(state)

    case query do
      query when map_size(query) == 0 -> "/"
      query -> "/?" <> URI.encode_query(query)
    end
  end

  defp build_run_state(socket, world, bounds \\ nil) do
    state = state_from_assigns(socket.assigns)
    canonical_run_state(%{state | tick: socket.assigns.frame.tick, world: world, bounds: bounds})
  end

  defp state_from_assigns(assigns) do
    keys = Map.keys(Map.from_struct(RunState.new())) -- [:tick, :world, :bounds]
    struct!(RunState, Map.take(assigns, keys))
  end

  defp assign_run_settings(socket, %RunState{} = state) do
    assigns = state |> Map.from_struct() |> Map.drop([:tick, :world, :bounds])
    assign(socket, assigns)
  end

  defp selected_run_state(socket, snapshot) do
    if snapshot.custom_world do
      bounds =
        if snapshot.bounds != Chronos.Scene.bounds(snapshot.world), do: snapshot.bounds

      build_run_state(socket, snapshot.world, bounds)
    else
      build_run_state(socket, nil)
    end
  end

  defp sync_selected_run_state(socket) do
    case safe_snapshot(socket.assigns.sim) do
      {:ok, snapshot} ->
        put_run_state(socket, selected_run_state(socket, snapshot), true)

      {:error, _reason} ->
        %{world: world, bounds: bounds} = socket.assigns.run_state
        put_run_state(socket, build_run_state(socket, world, bounds), true)
    end
  end

  defp sync_run_state(socket) do
    %{world: world, bounds: bounds} = socket.assigns.run_state
    put_run_state(socket, build_run_state(socket, world, bounds))
  end

  defp sync_run_state(socket, world) do
    put_run_state(socket, build_run_state(socket, world))
  end

  defp put_run_state(socket, state, selected? \\ false)

  defp put_run_state(%{assigns: %{local_project_session: session}} = socket, state, _selected?)
       when is_map(session),
       do: assign(socket, run_state: state, config_input: "")

  defp put_run_state(socket, state, selected?) do
    socket = assign(socket, run_state: state, config_input: "")

    if RunState.replayable_tick?(state.tick) do
      assign(socket,
        share_url: share_url_for(state, selected?),
        config_text: RunState.to_text(state),
        config_export_error: nil
      )
    else
      disable_config_export(socket)
    end
  end

  defp disable_config_export(socket) do
    assign(socket,
      share_url: "",
      config_text: "",
      config_export_error:
        "Share URL and config export only support ticks through #{RunState.max_tick()}. Reset or import a config to return to a supported tick."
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
    RunState.session_opts(state)
  end

  # Compare an import or URL against the selected frame, not the last export:
  # Play updates the former but intentionally does not rewrite the latter.
  defp apply_run_state(socket, %RunState{} = decoded, selected?) do
    state = canonical_run_state(decoded)

    current =
      case safe_snapshot(socket.assigns.sim) do
        {:ok, snapshot} ->
          selected_run_state(socket, snapshot)

        {:error, _reason} ->
          %{world: world, bounds: bounds} = socket.assigns.run_state
          build_run_state(socket, world, bounds)
      end

    changed? =
      current.tick != state.tick or RunState.to_query(current) != RunState.to_query(state)

    socket =
      socket
      |> put_field_error("config", nil)
      |> assign_run_settings(state)
      |> assign(panel: %{socket.assigns.panel | tx_power: state.tx_power})
      |> put_run_state(state, selected?)

    if changed?, do: restart_with_run_state(socket, state), else: socket
  end

  defp restart_with_run_state(socket, %RunState{} = state) do
    case socket.assigns.sim do
      nil ->
        frame = build_frame(state.scenario, run_state_opts(state))

        socket
        |> put_frame(frame)
        |> push_start_frame(frame)
        |> set_scene_baseline()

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
                |> push_start_frame(frame)
                |> set_scene_baseline()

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

        case safe_current_frame(pid) do
          {:ok, frame} ->
            # A restarted session begins fresh from the scenario: re-baseline
            # (clears undo + dirty, resets the revert target) and mark it
            # scenario-stepped (#37).
            socket
            |> assign(sim: pid, sim_ref: ref, running: running?)
            |> put_frame(frame)
            |> push_start_frame(frame)
            |> set_scene_baseline()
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
