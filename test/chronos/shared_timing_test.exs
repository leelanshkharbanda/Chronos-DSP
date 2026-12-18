defmodule Chronos.SharedTimingTest do
  use ExUnit.Case, async: false

  alias Chronos.{CLI, DSP, Experiment, Project, SourceExperiment, SourcePolicy, World}
  alias Chronos.Receiver.Packet
  alias Chronos.World.{Node, Wall}
  alias ChronosWeb.RFConfiguration

  @fixture Path.expand("../../examples/projects/cochannel", __DIR__)
  @project Path.join(@fixture, "cochannel.chronos.json")
  @shared Path.join(@fixture, "synchronized-timing.experiment.json")
  @null Path.join(@fixture, "synchronized-timing-null.experiment.json")
  @speed_of_light 299_792_458.0
  @base [
    tick: 7,
    seed: 17,
    noise_power: 0.0,
    sample_rate: 48_000.0,
    link_budget: :normalized,
    receiver_mode: :timing_aligned,
    include_aligned_symbols: true
  ]

  setup do
    previous = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)
  end

  @tag :requires_nif
  test "one packet through two equal paths is twice the amplitude, even at nonzero fractional lags" do
    common = policy()
    one = Map.update!(common, "sources", &Enum.reject(&1, fn row -> row["key"] == "east" end))

    for {rate, distance, phase} <- [
          {48_000.0, 2.0, 0.42},
          {100_000_000.0, 6.0, -0.67},
          {100_000_000.0, 7.0, 0.81}
        ],
        scheme <- ["bpsk", "qam16"] do
      offset = compensated_phase(distance, phase)
      modulation = &Map.merge(&1, %{"modulation" => scheme, "phase_rad" => offset})
      common = update_sources(common, modulation)
      one = update_sources(one, modulation)
      both = world(distance)
      {:ok, single_world} = World.remove_node(both, "tx-east")
      opts = Keyword.put(@base, :sample_rate, rate)
      delay = distance * rate / @speed_of_light

      native()
      pair = render(both, "center", common, opts)
      single = render(single_world, "center", one, opts)
      reference()
      pair_ref = render(both, "center", common, opts)
      single_ref = render(single_world, "center", one, opts)

      assert pair.engine == "native"
      assert single.engine == "native"
      assert pair_ref.engine == "reference"
      assert single_ref.engine == "reference"

      for {result, solo} <- [{pair, single}, {pair_ref, single_ref}] do
        report = result.receiver_report
        assert result.desired_source_keys == ["east", "west"]
        assert result.serving_transmitter_id == "tx-west"
        assert result.metrics.source_model == "cochannel_v2_shared_training"
        assert result.metrics.expected_interference_power == 0.0
        assert result.metrics.snr_state == "no_noise"
        assert result.metrics.sinr_state == "no_interference_or_noise"

        fraction = delay - floor(delay)
        expected = (336 - ceil(delay)) / 336 * ((1 - fraction) ** 2 + fraction ** 2)

        # The packed gain is binary32; geometry's relative amplitude is 1/d.
        assert_in_delta solo.metrics.expected_signal_power, expected / distance ** 2, 5.0e-9

        assert_in_delta 10 *
                          :math.log10(
                            result.metrics.expected_signal_power /
                              solo.metrics.expected_signal_power
                          ),
                        6.02059991328,
                        1.0e-10

        assert_in_delta 10 *
                          :math.log10(
                            result.metrics.observed_block_power /
                              solo.metrics.observed_block_power
                          ),
                        6.02059991328,
                        1.0e-10

        assert_samples(
          result.samples,
          Enum.map(solo.samples, fn {i, q} -> {2 * i, 2 * q} end),
          1.0e-14
        )

        assert report.capture_samples == 336
        assert length(result.samples) == 336
        assert Enum.all?(Enum.take(result.samples, 16 + floor(delay)), &(&1 == {0.0, 0.0}))
        assert report.sync_status == "acquired"
        assert_in_delta report.fractional_delay_samples, delay, 2.0e-6
        assert_in_delta report.phase_rad, phase, 2.0e-6

        bit_count = if scheme == "bpsk", do: 128, else: 512
        assert report.bits_evaluated == bit_count
        assert report.symbols_discarded == 0
        assert report.bit_errors == 0 and report.ber == 0.0
        assert report.uncertainty.status == "insufficient_independent_trials"
        assert report.payload_seed == solo.receiver_report.payload_seed

        {truth, _packet} =
          Packet.encode(String.to_existing_atom(scheme), 128, report.payload_seed)

        expected_payload = Chronos.Modem.modulate(truth, String.to_existing_atom(scheme))
        assert_samples(result.aligned_samples, expected_payload, 2.0e-6)
      end

      # Complex pairs are packed to binary32. These amplitude tolerances apply
      # only to the bounded, static LOS fixtures above, not arbitrary channels.
      assert_samples(pair.samples, pair_ref.samples, 4.0e-7)
      assert_samples(pair.aligned_samples, pair_ref.aligned_samples, 2.0e-6)
    end
  end

  @tag :requires_nif
  test "pi cancellation, noise-only and out-of-window captures do not fabricate a BER" do
    inverse = read(@null)["source_policy"]
    zeros = List.duplicate({0.0, 0.0}, 336)

    for engine <- [&native/0, &reference/0] do
      engine.()
      quiet = render(world(), "center", inverse)
      noisy = render(world(), "center", inverse, Keyword.put(@base, :noise_power, 0.01))

      empty =
        render(
          blocked_world(),
          "center",
          policy(),
          Keyword.merge(@base, noise_power: 0.01, diffraction: false, transmission: false)
        )

      late =
        render(world(60.0), "center", policy(), Keyword.put(@base, :sample_rate, 100_000_000.0))

      assert quiet.metrics.expected_signal_power == 0.0
      assert quiet.metrics.observed_block_power < 1.0e-29
      assert quiet.receiver_report.sync_failure == "no_training_energy"
      assert_samples(quiet.samples, zeros, 1.0e-14)
      assert noisy.samples == empty.samples
      assert noisy.metrics.observed_block_power > 0.0
      assert noisy.metrics.expected_noise_power == 0.01
      assert noisy.dsp_path_set.count == 2 and empty.dsp_path_set.count == 0

      silent =
        render(
          blocked_world(),
          "center",
          policy(),
          @base ++ [diffraction: false, transmission: false]
        )

      assert silent.samples == zeros
      assert silent.engine == nil
      assert late.metrics.expected_signal_power > 0.0
      assert late.metrics.snr_state == "no_noise"

      for run <- [quiet, noisy, empty, silent] do
        assert run.metrics.snr_state == "no_desired_signal_in_retained_paths"
        assert run.metrics.sinr_state == "no_desired_signal_in_retained_paths"
        assert run.metrics.snr_db == nil and run.metrics.sinr_db == nil
      end

      for run <- [quiet, noisy, empty, silent, late] do
        report = run.receiver_report
        assert report.sync_status == "failed"
        assert report.trials == 1
        assert report.bits_evaluated == 0 and report.bit_errors == nil
        assert report.bits_discarded == 128
        assert report.symbols_discarded == 128
        assert report.ber == nil and run.metrics.ber == nil
        assert run.aligned_samples == []
        assert length(run.samples) == 336
      end
    end
  end

  test "the group payload is stable across rebindings and leader changes; receiver noise is separate" do
    opts = Keyword.put(@base, :noise_power, 1.0e-6)
    world = world()
    shared = policy()
    base = render(world, "center", shared, opts)
    desk = render(world, "desk", shared, opts)

    reordered =
      shared
      |> Map.update!("receivers", &Enum.reverse/1)
      |> Map.update!("sources", &Enum.reverse/1)

    assert base == render(world, "center", reordered, opts)
    alternate = render(world, "center", %{reordered | "serving_source_key" => "east"}, opts)
    assert alternate.samples == base.samples
    assert alternate.receiver_report == base.receiver_report
    assert alternate.metrics == base.metrics
    assert alternate.serving_transmitter_id == "tx-east"
    assert alternate.desired_source_keys == base.desired_source_keys

    names = %{"center" => "Midpoint", "tx-west" => "West label"}

    renamed_world = %{
      world
      | nodes:
          Map.new(world.nodes, fn {id, node} ->
            name = Map.get(names, id, id)
            {name, %{node | id: name}}
          end)
    }

    rename = fn row -> Map.update!(row, "node_id", &Map.get(names, &1, &1)) end

    renamed =
      reordered
      |> update_sources(rename)
      |> Map.update!("receivers", &Enum.map(&1, rename))

    replay = render(renamed_world, "Midpoint", renamed, opts)
    assert replay.samples == base.samples
    assert replay.aligned_samples == base.aligned_samples
    assert replay.metrics == base.metrics
    assert replay.serving_transmitter_id == "West label"
    assert replay.receiver_key == base.receiver_key
    assert desk.receiver_key != base.receiver_key and desk.noise_seed != base.noise_seed
    assert desk.samples != base.samples
    assert desk.metrics.snr_state == "finite"
    assert is_float(desk.metrics.snr_db)
    assert desk.metrics.snr_db != base.metrics.snr_db
    assert desk.metrics.snr_db == desk.metrics.sinr_db
    assert desk.receiver_report.payload_seed == base.receiver_report.payload_seed

    changed = render(world, "center", %{shared | "shared_waveform_seed" => 998}, opts)
    assert changed.noise_seed == base.noise_seed
    assert changed.receiver_report.payload_seed != base.receiver_report.payload_seed
    assert Enum.take(changed.samples, 192) == Enum.take(base.samples, 192)
    refute changed.aligned_samples == base.aligned_samples

    for extra <- [[seed: 18], [tick: 8]] do
      run = render(world, "center", shared, Keyword.merge(opts, extra))
      assert run.noise_seed != base.noise_seed
      assert run.receiver_report.payload_seed != base.receiver_report.payload_seed
    end

    legacy = read(Path.join(@fixture, "independent-timing.experiment.json"))["source_policy"]
    independent = render(world, "center", legacy, opts)
    assert independent.metrics.source_model == "cochannel_v1"
    assert independent.desired_source_keys == ["west"]
    assert independent.metrics.expected_interference_power > 0.0
    assert independent.noise_seed == base.noise_seed
    assert independent.receiver_report.payload_seed != base.receiver_report.payload_seed
    assert Enum.take(independent.samples, 16) != Enum.take(base.samples, 16)
  end

  test "train only on retained paths; truncated results do not claim a full-scene ratio" do
    shared = policy()
    [first | _] = shared["sources"]

    sources =
      for n <- 1..33 do
        id = "tx-#{String.pad_leading(to_string(n), 2, "0")}"
        %{first | "key" => id, "node_id" => id}
      end

    scene =
      Enum.reduce(sources, World.new() |> receiver_nodes(), fn %{"node_id" => id}, acc ->
        World.add_node(acc, node(id, :tx, 2.0))
      end)

    shared = %{shared | "sources" => sources, "serving_source_key" => "tx-33"}
    result = render(scene, "center", shared)
    assert result.serving_transmitter_id == "tx-33"
    assert length(result.desired_source_keys) == 33
    assert Enum.all?(result.dsp_path_set.paths, &(&1.source_key != "tx-33"))
    assert result.dsp_path_set.count == 32
    assert result.dsp_path_set.omitted_count == 1
    assert result.display.path_set.count == 33
    assert result.display.path_set.truncation == "complete"
    assert result.metrics.full_scene_ratio_state == "unknown_omitted_paths"
    assert result.receiver_report.sync_status == "acquired"
    assert result.receiver_report.bits_evaluated == 128
  end

  @tag :tmp_dir
  test "canonical v2 authoring round-trips through save, reopen and CLI; v1 cannot opt in implicitly",
       %{tmp_dir: tmp} do
    {:ok, project} = Project.read(@project)
    {:ok, session} = Project.open_session(project, "quiet")
    on_exit(fn -> Project.close_session(session) end)
    doc = read(@shared)
    cancelled = read(@null)
    %{baseline: quiet} = project
    parse = fn spec -> Experiment.parse(spec, quiet.checkpoint.world, :geometric) end
    old = put_in(doc, ["source_policy", "version"], 1)

    assert {:error, %{field: "experiment.receiver_policy"}} = parse.(old)

    assert {:error, %{field: "experiment.receiver_policy"}} =
             parse.(%{doc | "receiver_policy" => nil})

    assert {:error, %SourcePolicy.Error{field: "receiver_mode"}} =
             SourceExperiment.render(
               quiet.checkpoint.world,
               "center",
               old["source_policy"],
               @base
             )

    assert {:ok, acquired} = Project.capture(session, "shared-acquired", "center", doc)
    assert {:ok, failed} = Project.capture(session, "shared-failed", "center", cancelled)
    assert acquired.experiment["source_policy"]["version"] == 2
    draft = RFConfiguration.restore(acquired)
    assert {:ok, reconstructed} = RFConfiguration.document(draft)
    assert {:ok, %{document: canonical}} = parse.(reconstructed)
    assert canonical == acquired.experiment

    raw_draft = RFConfiguration.update(draft, %{"receiver_mode" => "raw"})
    assert {:ok, raw_doc} = RFConfiguration.document(raw_draft)
    assert raw_doc["source_policy"]["version"] == 1
    assert raw_doc["receiver_policy"] == nil
    assert {:ok, _} = parse.(raw_doc)

    assert {:ok, saved} = Project.new(quiet, [acquired, failed], acquired.id)
    assert {:ok, bytes} = Project.encode(saved)
    input = Path.join(tmp, "shared.chronos.json")
    output = Path.join(tmp, "reading.json")
    File.write!(input, bytes)
    assert {:ok, ^saved} = Project.read(input)

    for {item, sidecar} <- [{acquired, @shared}, {failed, @null}] do
      capture = item.experiment_evidence
      assert :ok = CLI.run([input, "--variant", item.id, "--output", output])
      replay = read(output)
      assert replay["experiment"]["sha256"] == capture["sha256"]

      assert :ok =
               CLI.run([
                 @project,
                 "--experiment",
                 sidecar,
                 "--receiver",
                 "center",
                 "--output",
                 output
               ])

      sidecar_replay = read(output)
      assert sidecar_replay["experiment"]["source_policy"] == item.experiment["source_policy"]

      for result <- [replay, sidecar_replay] do
        assert [trial] = result["observations"]
        assert trial["samples"] == capture["raw_samples"]
        assert trial["aligned_samples"] == capture["aligned_samples"]
        assert trial["receiver_report"] == capture["receiver_report"]
        assert trial["metrics"] == capture["metrics"]
        assert Enum.any?(result["limitations"], &String.contains?(&1, "All synchronized sources"))
      end
    end

    assert length(acquired.experiment_evidence["aligned_samples"]) == 128
    assert failed.experiment_evidence["aligned_samples"] == []
    assert failed.experiment_evidence["receiver_report"]["ber"] == nil
  end

  defp read(path), do: path |> File.read!() |> Jason.decode!()
  defp policy, do: read(@shared)["source_policy"]
  defp update_sources(policy, fun), do: Map.update!(policy, "sources", &Enum.map(&1, fun))

  defp compensated_phase(distance, target) do
    static_phase = -2 * :math.pi() * 2.4e9 * distance / @speed_of_light
    :math.fmod(target - static_phase, 2 * :math.pi())
  end

  defp world(distance \\ 2.0) do
    World.new()
    |> receiver_nodes()
    |> World.add_node(node("tx-west", :tx, -distance))
    |> World.add_node(node("tx-east", :tx, distance))
  end

  defp blocked_world do
    world()
    |> World.add_node(node("tx-east", :tx, -2.0))
    |> World.add_wall(%Wall{
      id: "block-both",
      vertices: [{-1.0, -1.0, -1.0}, {-1.0, 1.0, -1.0}, {-1.0, 1.0, 1.0}, {-1.0, -1.0, 1.0}],
      normal: {1.0, 0.0, 0.0}
    })
  end

  defp receiver_nodes(world) do
    world
    |> World.add_node(node("center", :rx, 0.0))
    |> World.add_node(node("desk", :rx, -3.0))
  end

  defp node(id, type, x), do: %Node{id: id, type: type, pos: {x, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}

  defp render(world, receiver, input, opts \\ @base) do
    assert {:ok, observation} = SourceExperiment.render(world, receiver, input, opts)
    observation
  end

  defp native do
    Application.delete_env(:chronos, :nif_loaded_override)
    assert DSP.nif_loaded?(), "the test requires an actual loadable native DSP"
  end

  defp reference, do: Application.put_env(:chronos, :nif_loaded_override, false)

  defp assert_samples(actual, expected, tolerance) do
    assert length(actual) == length(expected)

    for {{ai, aq}, {ei, eq}} <- Enum.zip(actual, expected) do
      assert_in_delta ai, ei, tolerance
      assert_in_delta aq, eq, tolerance
    end
  end
end
