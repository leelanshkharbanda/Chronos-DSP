defmodule Chronos.PathProvenanceTest do
  use ExUnit.Case, async: false
  use ExUnitProperties

  alias Chronos.{Channel, DSP, Packing, Project, Scenario, SimFrame, World}
  alias Chronos.Channel.Physics

  test "an open-field observation identifies the actual calibrated DSP tap" do
    world = Scenario.world("open_field")
    opts = [tick: 7, link_budget: :absolute, cable_loss_db: 15.0]
    {frame, samples} = SimFrame.frame_and_samples(world, opts)

    assert %{receiver_id: receiver, count: 1, cap: 32, truncation: "complete", paths: [path]} =
             frame.metrics.dsp_path_set

    assert receiver == frame.metrics.rx_id
    assert path.kind == "los"
    assert path.tx_id == hd(frame.paths).tx_id
    assert path.gain < hd(frame.paths).gain
    assert [%{path_ids: [id], omitted_count: 0}] = frame.display_path_sets
    assert id == path.id
    assert frame.model_version == Project.model_version()

    assert_samples_match_descriptors(samples, frame, opts)
  end

  test "the 32-tap render is not the first 32 display rays in a dense two-receiver scene" do
    world =
      Enum.reduce(0..39, radio_world(), fn index, world ->
        World.add_wall(world, reflection_panel(index))
      end)

    opts = [tick: 7, max_bounces: 1, link_budget: :absolute, cable_loss_db: 9.0]
    {frame, samples} = SimFrame.frame_and_samples(world, opts)
    dsp = frame.metrics.dsp_path_set

    assert dsp.receiver_id == "rx.a"
    assert dsp.count == frame.metrics.path_count
    assert dsp.count == 32
    assert dsp.cap == 32
    assert dsp.truncation == "truncated"
    assert dsp.dropped_at_final_cap > 0
    assert dsp.omitted_count == nil
    assert Enum.map(dsp.search_limits, & &1.tx_id) == ["tx.a", "tx.b"]
    assert Enum.all?(dsp.search_limits, &(&1.reason == "reflection_path_cap"))
    assert Enum.uniq(Enum.map(dsp.paths, & &1.tx_id)) |> Enum.sort() == ["tx.a", "tx.b"]
    assert Enum.all?(dsp.paths, &(&1.rx_id == "rx.a"))
    assert [a, b] = frame.display_path_sets
    assert length(frame.paths) == 128
    assert byte_size(Jason.encode!(frame)) < 128 * 1024

    assert {%{receiver_id: "rx.a", count: 64, cap: 64},
            %{receiver_id: "rx.b", count: 64, cap: 64}} = {a, b}

    assert a.truncation == "truncated"
    assert a.omitted_count == 18
    assert a.search_limits == []
    refute Enum.map(dsp.paths, & &1.id) == Enum.take(a.path_ids, 32)
    refute Enum.any?(dsp.paths, &(&1.id in b.path_ids))

    expected =
      world
      |> Channel.paths_for_rx!("rx.a", opts)
      |> Enum.map(&%{&1 | gain: Physics.render_path_gain(&1.gain, opts)})
      |> Packing.pack_paths()

    assert packed(dsp) == expected
    assert_samples_match_descriptors(samples, frame, opts)

    {other, other_samples} =
      SimFrame.frame_and_samples(world, Keyword.put(opts, :receiver_id, "rx.b"))

    assert other.metrics.rx_id == "rx.b"
    assert other.metrics.dsp_path_set.receiver_id == "rx.b"
    assert other.display_path_sets == [b]
    assert other_samples != samples
    assert_samples_match_descriptors(other_samples, other, opts)
  end

  test "the same concrete-wall descriptors reproduce both engines for the named receiver" do
    original = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)

    world =
      Scenario.world("open_field")
      |> World.add_node(node("far", :rx, 1.5))
      |> World.add_wall(%World.Wall{
        id: "concrete",
        vertices: [
          {0.7, -0.5, -0.5},
          {0.7, 0.5, -0.5},
          {0.7, 0.5, 0.5},
          {0.7, -0.5, 0.5}
        ],
        normal: {1.0, 0.0, 0.0}
      })

    opts = [tick: 7, receiver_id: :rx1, link_budget: :absolute]
    native_available? = DSP.nif_loaded?()
    Application.put_env(:chronos, :nif_loaded_override, false)
    {reference, reference_samples} = SimFrame.frame_and_samples(world, opts)
    assert reference.metrics.radio.engine == "reference"
    assert reference.metrics.rx_id == "rx1"

    assert Enum.map(reference.metrics.dsp_path_set.paths, & &1.kind) |> Enum.sort() ==
             ["diffraction", "transmission"]

    assert Enum.all?(reference.metrics.dsp_path_set.paths, &(&1.wall_ids == ["concrete"]))
    assert_samples_match_descriptors(reference_samples, reference, opts)

    if native_available? do
      Application.put_env(:chronos, :nif_loaded_override, true)
      {native, native_samples} = SimFrame.frame_and_samples(world, opts)
      assert native.metrics.radio.engine == "native"
      assert native.metrics.dsp_path_set == reference.metrics.dsp_path_set
      assert_samples_match_descriptors(native_samples, native, opts)

      for {{a, b}, {c, d}} <- Enum.zip(reference_samples, native_samples) do
        assert_in_delta a, c, 1.0e-8
        assert_in_delta b, d, 1.0e-8
      end
    end
  end

  property "reordering source and receiver insertion does not change statistical tap IDs or rank" do
    world = radio_world()
    nodes = world.nodes |> Map.values() |> Enum.sort_by(& &1.id)
    opts = [tick: 9, channel_model: {:statistical, :indoor_a}, receiver_id: "rx.b"]
    baseline = SimFrame.metrics(world, opts).dsp_path_set
    assert Enum.uniq_by(baseline.paths, & &1.id) == baseline.paths
    assert Enum.all?(baseline.paths, &(&1.tap.profile == "indoor_a"))

    check all(weights <- list_of(integer(), length: 4), max_runs: 24) do
      reordered =
        weights
        |> Enum.zip(nodes)
        |> Enum.sort_by(fn {weight, node} -> {weight, node.id} end)
        |> Enum.reduce(World.new(), fn {_, node}, acc -> World.add_node(acc, node) end)

      assert SimFrame.metrics(reordered, opts).dsp_path_set == baseline
    end

    assert {:ok, reduced} = World.remove_node(world, "tx.a")
    independent = SimFrame.metrics(reduced, opts)

    assert MapSet.new(independent.dsp_path_set.paths, & &1.id) ==
             baseline.paths |> Enum.filter(&(&1.tx_id == "tx.b")) |> MapSet.new(& &1.id)
  end

  test "a receiver with no sources has a known empty path set; no receiver has no observation" do
    assert %{dsp_path_set: nil} = SimFrame.metrics(World.new(), tick: 0)

    world = World.add_node(World.new(), node("rx", :rx, 1.0))

    assert %{dsp_path_set: %{paths: [], count: 0, omitted_count: 0, truncation: "complete"}} =
             SimFrame.metrics(world, tick: 0)
  end

  test "a search limit with no proven dropped path reports unknown, not zero omissions" do
    world =
      radio_world() |> World.add_wall(reflection_panel(0)) |> World.add_wall(reflection_panel(1))

    set = Channel.path_selection!(world, "rx.a", max_bounces: 1, max_candidates: 1)
    assert set.truncation == "unknown"
    assert set.omitted_count == nil
    assert set.dropped_at_final_cap == 0

    assert Enum.map(set.search_limits, & &1.reason) ==
             List.duplicate("reflection_candidate_cap", 2)
  end

  defp packed(set) do
    set.paths |> Enum.map(&Map.put(&1, :phase, &1.phase_rad)) |> Packing.pack_paths()
  end

  defp assert_samples_match_descriptors(samples, frame, opts) do
    radio = frame.metrics.radio
    {_bits, tx_block} = SimFrame.default_tx_block(256)

    {rx_block, engine} =
      DSP.render_rx_block_with_engine(
        tx_block,
        packed(frame.metrics.dsp_path_set),
        radio.sample_rate_hz,
        Physics.render_noise_power(opts),
        radio.noise_seed
      )

    assert to_string(engine) == radio.engine
    assert samples == Packing.unpack_complex!(rx_block)
  end

  defp radio_world do
    Enum.reduce(
      [
        node("tx.a", :tx, 0.0),
        node("tx.b", :tx, -0.2),
        node("rx.a", :rx, 0.3),
        node("rx.b", :rx, 1.1)
      ],
      World.new(),
      &World.add_node(&2, &1)
    )
  end

  defp node(id, type, z) do
    %World.Node{id: id, type: type, pos: {0.0, 0.0, z}, vel: {0.0, 0.0, 0.0}}
  end

  defp reflection_panel(index) do
    angle = index * 2.0 * :math.pi() / 40
    {nx, ny} = {:math.cos(angle), :math.sin(angle)}
    # Late panels are closer to both TXs and therefore stronger. Each panel
    # covers a narrow, separate sector, leaving other radial legs open.
    radius = 8.0 - index * 0.12

    %World.Wall{
      id: "panel-" <> String.pad_leading(Integer.to_string(index), 2, "0"),
      vertices:
        for {offset, z} <- [{-0.02, -2.0}, {0.02, -2.0}, {0.02, 2.0}, {-0.02, 2.0}] do
          {radius * nx - offset * ny, radius * ny + offset * nx, z}
        end,
      normal: {nx, ny, 0.0},
      attenuation_db: 0.0
    }
  end
end
