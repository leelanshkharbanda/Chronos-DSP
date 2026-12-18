defmodule Chronos.SpatialProbeTest do
  use ExUnit.Case, async: false

  alias Chronos.{DSP, RunState, Scenario, SimServer, SourceExperiment, SpatialProbe, World}

  test "selected probe uses the latest supervised tick without mutating the world" do
    pid =
      start_supervised!(
        {SimServer,
         ([scenario: "open_field", tick: 7] ++ RunState.render_opts(RunState.new()))
         |> Keyword.put(:tick, 7)}
      )

    assert {:ok, before} = SimServer.snapshot(pid)
    assert {:error, :stale_spatial_selection} = SimServer.spatial_selection(pid, 8)
    assert {:ok, {world, opts}} = SimServer.spatial_selection(pid, 7)
    assert {:ok, receiver} = SpatialProbe.resolve_receiver(world, nil)
    assert {:ok, report} = SpatialProbe.render(world, receiver.id, [1, 0, 0], nil, opts)
    assert report.tick == 7
    assert report.point_m == [1.0, 0.0, 0.0]
    assert report.provenance == "selected_receiver_not_floor_estimate"
    assert report.power_unit == "dBm"
    assert report.snr_state == "finite"
    assert report.sinr_state == "no_interference_policy"
    assert report.dsp_path_cap == 32
    assert report.display_path_cap == 64
    assert {:ok, ^before} = SimServer.snapshot(pid)

    assert {:error, :point_outside_bounds} =
             SpatialProbe.render(world, receiver.id, [100, 0, 0], nil, opts)

    assert {:error, :unknown_receiver} =
             SpatialProbe.render(world, "not-a-receiver", [1, 0, 0], nil, opts)
  end

  test "independent point probes use the D03 renderer and state when thermal does not apply" do
    world = Scenario.world("open_field")

    world =
      World.add_node(world, %World.Node{
        id: :interferer,
        type: :tx,
        pos: {1.0, -1.0, 0.0},
        vel: {0.0, 0.0, 0.0}
      })

    assert {:ok, receiver} = SpatialProbe.resolve_receiver(world, nil)

    opts =
      RunState.render_opts(RunState.new())
      |> Keyword.merge(tick: 3, link_budget: :physical, noise_power: 0.0)

    serving = world |> World.nodes_by_type(:tx) |> Enum.find(&(&1.id != :interferer))

    assert {:ok, policy} =
             SpatialProbe.studio_policy(world, "independent", to_string(serving.id), opts)

    assert {:ok, expected} =
             SourceExperiment.render(world, receiver.id, policy, opts ++ [display_paths: false])

    assert {:ok, actual} = SpatialProbe.render(world, receiver.id, nil, policy, opts)
    assert actual.receiver_key == expected.receiver_key
    assert actual.serving_transmitter_id == expected.serving_transmitter_id
    assert actual.expected_signal_power == expected.metrics.expected_signal_power
    assert actual.observed_block_power == expected.metrics.observed_block_power
    assert actual.power_unit == "relative_linear"
    assert actual.expected_noise_power == 0.0
    assert actual.snr_state == "no_noise"
    assert actual.snr_db == nil
    assert actual.sinr_state == "finite"
    assert actual.sinr_db == expected.metrics.sinr_db
    assert actual.dsp_path_cap == 32
    assert actual.display_path_cap == 64

    assert DSP.nif_loaded?(), "The separate native gate needs a real, loaded native DSP library"
    assert actual.engine == "native"
    value = Application.fetch_env(:chronos, :nif_loaded_override)
    Application.put_env(:chronos, :nif_loaded_override, false)

    on_exit(fn ->
      case value do
        {:ok, v} -> Application.put_env(:chronos, :nif_loaded_override, v)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)

    assert {:ok, fallback} = SpatialProbe.render(world, receiver.id, nil, policy, opts)
    assert fallback.engine == "reference"
    assert_in_delta fallback.observed_block_power, actual.observed_block_power, 1.0e-10
  end
end
