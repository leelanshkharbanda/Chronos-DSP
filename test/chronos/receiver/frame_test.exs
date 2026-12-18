defmodule Chronos.Receiver.FrameTest do
  use ExUnit.Case, async: true

  alias Chronos.{Modem, Packing, Project, Sim, SimFrame, World}
  alias Chronos.CLI.Result
  alias Chronos.Receiver.{Packet, Policy}
  alias Chronos.World.Node

  @fixture Path.expand("../../../examples/projects/open-field-wall.chronos.json", __DIR__)
  @opts [
    tick: 4,
    seed: 23,
    sample_rate: 100_000_000.0,
    link_budget: :normalized,
    noise_power: 0.0
  ]
  @payload 128

  test "strict policy is opt-in and cannot reinterpret tomorrow's format" do
    assert Policy.parse(%{"version" => 1, "mode" => "timing-aligned-1"}) == {:ok, :timing_aligned}
    assert {:error, _} = Policy.parse(%{"version" => 2, "mode" => "timing-aligned-1"})

    assert {:error, _} =
             Policy.parse(%{"version" => 1, "mode" => "timing-aligned-1", "extra" => "x"})
  end

  test "aligned mode measures its independently rendered raw I/Q capture, not equalized I/Q" do
    world = static_world(4.0)
    opts = @opts ++ [receiver_mode: :timing_aligned]
    {frame, nominal} = SimFrame.frame_and_samples(world, opts)
    capture = frame.dsp.raw_receiver_capture

    assert %{
             receiver_version: "timing-aligned-1",
             sync_status: "acquired",
             symbols_evaluated: 128,
             bit_errors: 0
           } =
             frame.metrics.receiver

    assert frame.metrics.ber == 0.0

    assert_in_delta frame.metrics.receiver.fractional_delay_samples,
                    4.0 * 100_000_000.0 / 299_792_458.0,
                    2.0e-6

    {_, tx} = Packet.encode(:qpsk, @payload, 27)

    assert %{rx1: independent} = Sim.render(world, tx, Keyword.put(opts, :seed, 27))
    independent = Packing.unpack_complex!(independent)

    assert capture.samples == Enum.map(independent, &Tuple.to_list/1)
    assert nominal == Packet.payload_window(independent, @payload)
    assert nominal == SimFrame.samples(world, opts)
    assert frame.dsp.constellation == Enum.map(nominal, &Tuple.to_list/1)
    assert frame.metrics.received_power == Chronos.Metrics.received_power(nominal)
  end

  test "old raw QPSK and old QAM-only payload-aided correction remain separately observable" do
    world = static_world(4.0)
    opts = Keyword.put(@opts, :sample_rate, 48_000.0)

    for scheme <- [:bpsk, :qpsk, :qam16, :qam64] do
      settings = Keyword.put(opts, :modulation, scheme)
      {frame, raw} = SimFrame.frame_and_samples(world, settings)
      {bits, tx} = SimFrame.default_tx_block(@payload * Modem.bits_per_symbol(scheme), scheme)
      assert %{rx1: independent} = Sim.render(world, tx, Keyword.put(settings, :seed, 27))
      assert raw == Packing.unpack_complex!(independent)
      refute Map.has_key?(frame.metrics, :receiver)
      refute Map.has_key?(frame.dsp, :raw_receiver_capture)

      raw_ber = Modem.ber(bits, Modem.demodulate(raw, scheme))

      case scheme do
        scheme when scheme in [:bpsk, :qpsk] ->
          assert frame.metrics.ber == raw_ber

        _ ->
          assert raw_ber > 0.0
          first_decision = Modem.demodulate([{0.0, 0.0}], scheme)
          expected = first_decision ++ Enum.drop(bits, Modem.bits_per_symbol(scheme))
          assert frame.metrics.ber == Modem.ber(bits, expected)
      end
    end
  end

  test "absent receiver keeps historical zero BER; opt-in reports no trial" do
    world = World.new()

    {legacy, []} = SimFrame.frame_and_samples(world, @opts)
    {aligned, []} = SimFrame.frame_and_samples(world, @opts ++ [receiver_mode: :timing_aligned])

    assert legacy.metrics.ber == 0.0
    refute Map.has_key?(legacy.metrics, :receiver)
    assert aligned.metrics.ber == nil

    assert %{sync_status: "not_attempted", sync_failure: "no_receiver", trials: 0} =
             aligned.metrics.receiver
  end

  test "headless formats label failed acquisition and round-trip complete pre-correction I/Q" do
    world = static_world(200.0)

    {frame, samples} =
      SimFrame.frame_and_samples(world, @opts ++ [receiver_mode: :timing_aligned])

    frame = Map.put(frame, :effective_seed, 27)
    assert frame.metrics.ber == nil

    assert {:ok, project} = Project.read(@fixture)

    experiment = %{
      sha256: String.duplicate("a", 64),
      receiver_policy: %{"version" => 1, "mode" => "timing-aligned-1"}
    }

    result =
      Result.new(project, "project-digest", project.baseline, [%{frame: frame, samples: samples}])
      |> Map.put(:experiment, experiment)

    json = result |> Result.encode(:json) |> IO.iodata_to_binary() |> Jason.decode!()
    assert json["schema_version"] == 2
    assert json["project"]["schema_version"] == 1
    assert json["experiment"]["sha256"] == experiment.sha256
    assert [observed] = json["observations"]
    assert observed["frame"]["metrics"]["receiver"]["symbols_discarded"] == 128
    assert observed["frame"]["metrics"]["receiver"]["ber"] == nil

    assert observed["frame"]["dsp"]["raw_receiver_capture"]["samples"] ==
             frame.dsp.raw_receiver_capture.samples

    metrics = result |> Result.encode(:metrics_csv) |> IO.iodata_to_binary()
    assert metrics =~ "receiver_version,sync_status,sync_failure,trials"
    assert metrics =~ "timing-aligned-1,failed,training_not_acquired,1,0,128,0,256"

    raw_csv = result |> Result.encode(:samples_csv) |> IO.iodata_to_binary()
    assert raw_csv =~ "receiver_version,nominal_payload_offset_samples,experiment_sha256"

    assert length(String.split(raw_csv, "\r\n", trim: true)) ==
             Packet.capture_length(@payload) + 1

    markdown = result |> Result.encode(:markdown) |> IO.iodata_to_binary()
    assert markdown =~ "Receiver model: <code>timing-aligned-1</code>"
    assert markdown =~ "insufficient_independent_trials"
    assert markdown =~ "Experiment policy SHA-256: <code>#{experiment.sha256}</code>"
  end

  defp static_world(distance) do
    World.new()
    |> World.add_node(%Node{id: :tx1, type: :tx, pos: {0.0, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}})
    |> World.add_node(%Node{id: :rx1, type: :rx, pos: {distance, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}})
  end
end
