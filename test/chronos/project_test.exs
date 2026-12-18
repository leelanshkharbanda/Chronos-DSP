defmodule Chronos.ProjectTest do
  use ExUnit.Case, async: false

  alias Chronos.{DSP, PanelEdit, Project, RunState, SimServer, World}
  alias Chronos.Project.Error

  @example Path.expand("../../examples/projects/open-field-wall.chronos.json", __DIR__)

  setup do
    old_override = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case old_override do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)

    :ok
  end

  test "portable wall pair matches a paused studio edit at tick 7, native and reference" do
    native? = DSP.nif_loaded?()
    assert {:ok, %{project: project, sha256: sha256}} = Project.read_with_digest(@example)
    assert sha256 == :crypto.hash(:sha256, File.read!(@example)) |> Base.encode16(case: :lower)
    assert Project.schema_version() == 1
    assert project.active_variant == "concrete-wall"

    baseline = project.baseline
    assert [variant] = project.variants
    assert baseline.id == "baseline"
    assert variant.id == "concrete-wall"
    assert baseline.receiver_id == variant.receiver_id
    assert baseline.receiver_id == "rx1"
    assert baseline.settings === variant.settings
    assert baseline.settings.tick == 7
    assert baseline.settings.seed == 1
    assert baseline.settings.link_budget == :absolute
    assert baseline.settings.scenario == "open_field"
    assert baseline.checkpoint.world.walls == %{}
    assert baseline.checkpoint.world.time_s === 0.7
    assert baseline.checkpoint.world.nodes === variant.checkpoint.world.nodes

    assert Map.drop(baseline.checkpoint, [:world, :custom_world]) ===
             Map.drop(variant.checkpoint, [:world, :custom_world])

    refute baseline.checkpoint.custom_world
    assert variant.checkpoint.custom_world
    assert [%World.Wall{} = wall] = Map.values(variant.checkpoint.world.walls)

    assert wall.material == :concrete

    assert [{x, -0.5, -0.5}, {x, 0.5, -0.5}, {x, 0.5, 0.5}, {x, -0.5, 0.5}] =
             wall.vertices

    assert_in_delta x, 0.7, 1.0e-15
    assert Enum.map(baseline.expected["paths"], & &1["kind"]) == ["los"]
    assert Enum.map(variant.expected["paths"], & &1["kind"]) == ["diffraction", "transmission"]

    for backend <- if(native?, do: [:native, :reference], else: [:reference]) do
      Application.put_env(:chronos, :nif_loaded_override, backend == :native)
      assert Project.engine_provenance()["engine"] == to_string(backend)
      {:ok, source} = SimServer.start_link(RunState.session_opts(baseline.settings))
      assert {:ok, saved_baseline} = Project.capture(source, "baseline")
      compare_output(project, saved_baseline)
      assert {:ok, world, bounds} = SimServer.get_world(source)
      assert {:ok, edited} = PanelEdit.add_wall(world, bounds)
      assert :ok = SimServer.update_world(source, edited, keep_bounds: true)
      assert {:ok, saved_wall} = Project.capture(source, "concrete-wall")
      compare_output(project, saved_wall)
      Project.close_session(source)
    end
  end

  test "keeps moving v1 projects replayable and gives new cases the corrected propagation revision" do
    world =
      World.new()
      |> World.add_node(%World.Node{
        id: "tx",
        type: :tx,
        pos: {0.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })
      |> World.add_node(%World.Node{
        id: "rx",
        type: :rx,
        pos: {4.0, 0.0, 0.0},
        vel: {3.0, 0.0, 0.0}
      })

    opts = [world: world, link_budget: :normalized, sample_rate: 1_000.0, noise_power: 0.0]
    assert {:ok, legacy} = SimServer.start_link([model_version: "chronos-propagation-1"] ++ opts)
    assert {:ok, current} = SimServer.start_link(opts)
    on_exit(fn -> Enum.each([legacy, current], &Project.close_session/1) end)

    assert {:ok, legacy_case} = Project.capture(legacy, "legacy")
    assert {:ok, current_case} = Project.capture(current, "current")

    assert {:error, %Error{field: "variants"}} =
             Project.new(legacy_case, [current_case], "current")

    results =
      for {item, expected_version, expected_hz} <- [
            {legacy_case, "chronos-propagation-1", 24.01661485426695},
            {current_case, "chronos-propagation-2", -24.01661485426695}
          ] do
        assert {:ok, project} = Project.new(item, [%{item | id: "same-model"}], item.id)
        assert {:ok, encoded} = Project.encode(project)
        assert Jason.decode!(encoded)["model_version"] == expected_version
        assert {:ok, restored} = Project.decode(encoded)
        assert Project.model_version(restored) == expected_version
        assert {:ok, reopened} = Project.open_session(restored)
        assert {:ok, recaptured} = Project.capture(reopened, "recaptured")
        assert recaptured.settings.model_version == expected_version
        assert recaptured.expected == item.expected
        Project.close_session(reopened)

        assert {:ok, %{frame: frame, samples: samples}} = Project.render(restored)
        assert frame.model_version == expected_version
        assert [path] = frame.paths
        assert_in_delta path.doppler_hz, expected_hz, 1.0e-8

        result =
          Chronos.CLI.Result.new(restored, "test-digest", item, [
            %{frame: frame, samples: samples}
          ])

        assert result.model_version == expected_version
        assert result.model_version == hd(result.observations).frame.model_version
        samples
      end

    assert [legacy_samples, current_samples] = results
    refute legacy_samples == current_samples
  end

  test "the saved wall example retains v1 waveforms even though its moving receiver differs in v2" do
    assert {:ok, project} = Project.read(@example)
    assert Project.model_version(project) == "chronos-propagation-1"
    assert {:ok, encoded} = Project.encode(project)
    assert Jason.decode!(encoded) == Jason.decode!(File.read!(@example))

    [baseline, variant] =
      for item <- [project.baseline | project.variants] do
        %{item | settings: %{item.settings | model_version: "chronos-propagation-2"}}
      end

    assert {:ok, current} = Project.new(baseline, [variant], project.active_variant)

    for id <- [baseline.id, variant.id] do
      assert {:ok, %{frame: old, samples: old_samples}} = Project.render(project, id)
      assert {:ok, %{frame: new, samples: new_samples}} = Project.render(current, id)
      assert old.tick == new.tick and old.time_s == new.time_s
      assert old.nodes == new.nodes and old.walls == new.walls
      assert Enum.any?(old.paths, &(&1.doppler_hz != 0.0))

      for {old_ray, new_ray} <- Enum.zip(old.paths, new.paths) do
        assert Map.delete(old_ray, :doppler_hz) == Map.delete(new_ray, :doppler_hz)
        assert_in_delta old_ray.doppler_hz, -new_ray.doppler_hz, 1.0e-10
      end

      assert old.metrics.path_count == new.metrics.path_count
      refute old_samples == new_samples
    end
  end

  test "reopens a moving edited scenario and preserves exact state for the next ten steps" do
    assert {:ok, source} =
             SimServer.start_link(scenario: "orbit", tick: 7, link_budget: :normalized)

    assert {:ok, baseline} = Project.capture(source, "baseline")
    assert {:ok, world, original_bounds} = SimServer.get_world(source)
    assert baseline.checkpoint.bounds === original_bounds
    [deleted_id | _] = Map.keys(world.walls)
    assert {:ok, edited} = World.remove_wall(world, deleted_id)
    assert :ok = SimServer.update_world(source, edited, keep_bounds: true)
    assert {:ok, variant} = Project.capture(source, "wall-deleted")

    project = assemble_and_reopen(baseline, variant)
    assert {:ok, reopened} = Project.open_session(project)
    assert {:ok, uninterrupted} = SimServer.current_frame(source)
    assert {:ok, ^uninterrupted} = SimServer.current_frame(reopened)
    compare_output(project, variant)

    for expected_tick <- 8..17 do
      assert {:ok, continuous} = SimServer.step(source)
      assert continuous.tick == expected_tick
      assert {:ok, %{frame: ^continuous}} = Project.observe(reopened, expected_tick)
      assert SimServer.get_world(source) === SimServer.get_world(reopened)
    end

    assert {:error, %Error{code: :invalid_input, field: "tick"}} = Project.observe(reopened, 16)
    assert {:ok, ^baseline} = Project.case_for(project, "baseline")
    assert :ok = SimServer.reset(reopened)
    assert {:ok, initial, initial_bounds} = SimServer.get_world(reopened)
    assert initial === variant.checkpoint.initial_world
    assert initial_bounds === variant.checkpoint.initial_bounds
    assert {:ok, %{tick: 0}} = SimServer.current_frame(reopened)
  end

  test "preserves held nodes and the distinction between built-in and custom identifiers" do
    assert {:ok, source} = SimServer.start_link(scenario: "open_field", tick: 7)
    assert {:ok, world, bounds} = SimServer.get_world(source)
    assert {:ok, baseline} = Project.capture(source, "baseline")
    assert {:ok, dropped} = World.move_node(world, :rx1, {2.0, 1.0, 1.0}, {0.0, 0.0, 0.0})
    assert :ok = SimServer.update_world(source, dropped, keep_bounds: true)

    custom = %World.Node{id: "rx2", type: :rx, pos: {3.0, -0.5, 0.5}, vel: {0.1, 0.0, 0.0}}

    assert :ok =
             SimServer.update_world(source, World.add_node(dropped, custom), keep_bounds: true)

    assert {:ok, variant} = Project.capture(source, "held", "rx2")
    assert variant.checkpoint.held_nodes === [:rx1]
    assert variant.checkpoint.bounds === bounds
    project = assemble_and_reopen(baseline, variant)

    assert {:ok, reopened} = Project.open_session(project)
    assert {:ok, %{metrics: %{rx_id: "rx2"}}} = SimServer.current_frame(reopened)
    assert {:ok, %{frame: %{metrics: %{rx_id: "rx1"}}}} = Project.observe(reopened, 8, "rx1")

    assert {:ok, after_tick, ^bounds} = SimServer.get_world(reopened)
    assert World.node(after_tick, :rx1).pos === {2.0, 1.0, 1.0}
    assert %World.Node{id: "rx2"} = World.node(after_tick, "rx2")
    assert World.node(after_tick, "rx1") == nil
  end

  test "keeps a custom world's initial time and velocity, statistical settings and exact receiver IDs" do
    {:ok, run} =
      RunState.resolve_settings(
        %{
          "scenario" => "statistical_tdl",
          "tick" => 5,
          "seed" => 4_294_967_295,
          "carrier_freq_hz" => 5_800_000_000,
          "channel_model" => "statistical:indoor_a",
          "tx_power" => 14,
          "tx_gain_dbi" => 3.0,
          "rx_gain_dbi" => 6.0,
          "modulation" => "qam16",
          "diffraction_model" => "utd",
          "max_bounces" => 4,
          "noise_power" => 0.23,
          "noise_figure_db" => 12.0,
          "cable_loss_db" => 7.0,
          "bandwidth_hz" => 3.0e6,
          "sample_rate" => 1.0e7,
          "delay_scale" => 2.5
        },
        :portable
      )

    world =
      %{World.new() | time_s: 2.75}
      |> World.add_node(%World.Node{
        id: "tx1",
        type: :tx,
        pos: {0.0, 0.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })
      |> World.add_node(%World.Node{
        id: "rx1",
        type: :rx,
        pos: {3.0, 1.0, 0.0},
        vel: {0.25, 0.0, 0.0}
      })

    bounds = %{min: {-2.0, -3.0}, max: {4.0, 5.0}}
    opts = RunState.session_opts(%{run | world: world}) ++ [bounds: bounds]
    assert {:ok, source} = SimServer.start_link(opts)
    assert {:ok, baseline} = Project.capture(source, "baseline")
    assert {:ok, _} = SimServer.step(source)
    assert {:ok, variant} = Project.capture(source, "later")
    project = assemble_and_reopen(baseline, variant)
    assert project.baseline.settings === run
    assert {:ok, reopened} = Project.open_session(project)
    assert {:ok, original} = SimServer.step(source)
    assert {:ok, %{frame: ^original}} = Project.observe(reopened, 7)

    assert {:ok, %World{nodes: %{"rx1" => %World.Node{pos: {x, 1.0, z}}}}, ^bounds} =
             SimServer.get_world(reopened)

    assert_in_delta x, 3.05, 1.0e-14
    assert z == 0.0
    assert :ok = SimServer.reset(reopened)
    assert {:ok, ^world, ^bounds} = SimServer.get_world(reopened)
    assert {:ok, %{tick: 5, effective_seed: 4_294_967_300}} = SimServer.current_frame(reopened)
  end

  test "bad inputs fail with field diagnostics and never replace a good project or live state" do
    bytes = File.read!(@example)
    original = Jason.decode!(bytes)
    assert byte_size(bytes) > RunState.max_world_payload_bytes()
    assert {:ok, project} = Project.decode(bytes)
    assert {:ok, pid} = Project.open_session(project)
    assert {:ok, before} = SimServer.current_frame(pid)

    for {mutated, code, field} <- [
          {%{original | "version" => 2}, :invalid_input, "version"},
          {%{original | "version" => 3}, :incompatible_version, "version"},
          {%{original | "model_version" => "unavailable"}, :incompatible_version,
           "model_version"},
          {%{original | "active_variant" => "missing"}, :invalid_input, "active_variant"},
          {put_in(original, ["baseline", "receiver_id"], "missing"), :invalid_input,
           "baseline.receiver_id"},
          {put_in(original, ["baseline", "checkpoint", "held_nodes"], ["missing"]),
           :invalid_input, "baseline.checkpoint.held_nodes"},
          {put_in(original, ["baseline", "settings", "values", "bandwidth_hz"], 0),
           :invalid_input, "baseline.settings.values"},
          {update_in(original, ["baseline", "settings", "values"], &Map.delete(&1, "modulation")),
           :invalid_input, "baseline.settings.values"},
          {put_in(original, ["baseline", "settings", "units", "tx_power"], "W"), :invalid_input,
           "baseline.settings.units"},
          {put_in(original, ["baseline", "expected", "samples"], [[0, 1]]), :invalid_input,
           "baseline.expected.samples"},
          {put_in(original, ["variants"], [original["baseline"]]), :invalid_input, "variants"}
        ] do
      assert {:error, %Error{code: ^code, field: ^field, message: message}} =
               Project.decode(Jason.encode!(mutated))

      assert is_binary(message) and message != ""
      assert {:ok, ^before} = SimServer.current_frame(pid)
    end

    assert {:error, %Error{code: :invalid_input}} = Project.decode("{\"a\":[]")
    assert {:error, %Error{code: :invalid_input}} = Project.decode("{\"a\":1,\"a\":2}")

    assert {:error, %Error{code: :invalid_input}} =
             Project.decode(:binary.copy(" ", Project.max_bytes() + 1))

    assert {:error, %Error{code: :read_failed}} = Project.read(@example <> ".missing")
    assert :ok = Project.close_session(pid)
    assert :ok = Project.close_session(pid)
    assert File.read!(@example) === bytes
  end

  defp assemble_and_reopen(baseline, variant) do
    assert {:ok, built} = Project.new(baseline, [variant], variant.id)
    assert {:ok, text} = Project.encode(built)
    assert {:ok, actual} = Project.decode(text)
    assert actual === built
    actual
  end

  defp compare_output(project, captured) do
    precision = Project.precision()
    assert {:ok, %{frame: frame, samples: samples}} = Project.render(project, captured.id)
    assert frame.tick == captured.settings.tick
    assert frame.effective_seed == captured.expected["effective_seed"]
    assert frame.metrics.rx_id == captured.receiver_id
    assert frame.metrics.path_count == captured.expected["metrics"]["path_count"]
    assert frame.metrics.modulation == captured.expected["metrics"]["modulation"]

    assert frame.paths
           |> Enum.map(fn path -> Map.new(path, fn {k, v} -> {Atom.to_string(k), v} end) end) ==
             captured.expected["paths"]

    assert {:ok, stored_case} = Project.case_for(project, captured.id)

    assert Enum.map(frame.paths, & &1.kind) ==
             Enum.map(stored_case.expected["paths"], & &1["kind"])

    assert length(frame.paths) == length(stored_case.expected["paths"])

    for {path, stored} <- Enum.zip(frame.paths, stored_case.expected["paths"]) do
      assert path.bounces == stored["bounces"]
      assert path.tx_id == stored["tx_id"]
      assert_in_delta path.gain, stored["gain"], precision["path_gain_abs_tolerance"]
      assert_in_delta path.delay_s, stored["delay_s"], precision["path_delay_abs_tolerance_s"]

      assert_in_delta path.doppler_hz,
                      stored["doppler_hz"],
                      precision["path_doppler_abs_tolerance_hz"]

      assert length(path.points) == length(stored["points"])

      for {point, expected_point} <- Enum.zip(path.points, stored["points"]),
          {coordinate, expected_coordinate} <- Enum.zip(point, expected_point) do
        assert_in_delta coordinate, expected_coordinate, precision["path_point_abs_tolerance_m"]
      end
    end

    metrics = stored_case.expected["metrics"]

    assert_in_delta frame.metrics.received_power,
                    metrics["sample_power_linear"],
                    precision["sample_power_abs_tolerance"]

    for {key, expected} <- [
          {:received_power_dbm, metrics["path_sum_dbm"]},
          {:noise_power_dbm, metrics["noise_power_dbm"]},
          {:ber, metrics["ber"]}
        ],
        not is_nil(expected) do
      assert_in_delta frame.metrics[key], expected, precision["metric_abs_tolerance"]
    end

    assert length(samples) == 128

    for expected <- [stored_case.expected["samples"], captured.expected["samples"]],
        {{i, q}, [expected_i, expected_q]} <- Enum.zip(samples, expected) do
      assert_in_delta i, expected_i, precision["sample_abs_tolerance"]
      assert_in_delta q, expected_q, precision["sample_abs_tolerance"]

      assert :erlang.float_to_binary(i, decimals: 6) ==
               :erlang.float_to_binary(expected_i, decimals: 6)

      assert :erlang.float_to_binary(q, decimals: 6) ==
               :erlang.float_to_binary(expected_q, decimals: 6)
    end
  end
end
