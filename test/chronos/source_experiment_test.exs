defmodule Chronos.SourceExperimentTest do
  use ExUnit.Case, async: false

  alias Chronos.{DSP, SourceExperiment, SourcePolicy, World}
  alias Chronos.World.Node

  @speed_of_light 299_792_458.0
  @count 128
  @rate 1_000.0
  @base [seed: 91, tick: 7, link_budget: :normalized, noise_power: 0.0, sample_rate: @rate]

  setup do
    previous = Application.get_env(:chronos, :nif_loaded_override)
    artifact = Application.get_env(:chronos, :nif_artifact_path)

    on_exit(fn ->
      restore_env(:nif_loaded_override, previous)
      restore_env(:nif_artifact_path, artifact)
    end)

    :ok
  end

  test "equal paths add 6.0206 dB in coherent mode; a pi offset cancels without pretending finite SINR" do
    world = world()
    common = policy("synchronized_shared")
    coherent = render(world, "R-one", common, power_opts(0.125))

    single =
      render(without(world, "T-two"), "R-one", remove_source(common, "beta"), power_opts(0.125))

    inverted = update_source(common, "beta", "phase_rad", :math.pi())
    cancelled = render(world, "R-one", inverted, @base)

    assert coherent.desired_source_keys == ["alpha", "beta"]
    assert coherent.serving_source_key == "alpha"
    assert coherent.serving_transmitter_id == "T-one"
    assert coherent.serving_policy == "explicit_no_handoff"
    assert coherent.metrics.power_unit == "relative_linear"
    assert coherent.metrics.ratio_unit == "dB"
    assert coherent.metrics.snr_db == coherent.metrics.sinr_db
    assert_in_delta(single.metrics.expected_signal_power, los_power(2.0), 1.0e-12)
    assert_in_delta(coherent.metrics.expected_signal_power, 4.0 * los_power(2.0), 1.0e-12)
    assert_in_delta(coherent.metrics.sinr_db - single.metrics.sinr_db, 6.02059991328, 1.0e-10)
    assert coherent.metrics.expected_interference_power == 0.0
    assert cancelled.metrics.expected_signal_power == 0.0
    assert cancelled.metrics.snr_db == nil
    assert cancelled.metrics.sinr_db == nil
    assert cancelled.metrics.sinr_state == "no_desired_signal_in_retained_paths"
    assert cancelled.metrics.observed_block_power < 1.0e-29
    assert cancelled.metrics.ber == nil
  end

  test "two independent equal-powered sources yield 0 dB SINR without noise, not a coherent sum" do
    world = world()
    independent = policy("independent")
    both = render(world, "R-one", independent, @base)
    front_only = without(world, "T-two")
    single = render(front_only, "R-one", remove_source(independent, "beta"), @base)
    reverse = render(world, "R-one", %{independent | "serving_source_key" => "beta"}, @base)

    assert both.desired_source_keys == ["alpha"]
    assert_in_delta(both.metrics.expected_signal_power, los_power(2.0), 1.0e-12)
    assert_in_delta(both.metrics.expected_interference_power, los_power(2.0), 1.0e-12)
    assert_in_delta(both.metrics.sinr_db, 0.0, 1.0e-12)
    assert both.metrics.snr_db == nil
    assert both.metrics.snr_state == "no_noise"
    assert both.metrics.sinr_state == "finite"
    assert both.samples != single.samples
    assert both.samples == reverse.samples
    assert reverse.desired_source_keys == ["beta"]
    assert reverse.serving_transmitter_id == "T-two"
    assert single.metrics.sinr_db == nil
    assert single.metrics.sinr_state == "no_interference_or_noise"

    assert {:error, %SourcePolicy.Error{field: "serving_source_key"}} =
             SourceExperiment.render(
               without(world, "T-one"),
               "R-one",
               remove_source(independent, "alpha"),
               @base
             )
  end

  test "reorder and rename geometry without changing seeded physical choices or path identities" do
    original = policy("independent")

    reverse = %{
      original
      | "sources" => Enum.reverse(original["sources"]),
        "receivers" => Enum.reverse(original["receivers"])
    }

    base = render(world(), "R-two", original, power_opts(0.13))
    reordered = render(world(), "R-two", reverse, power_opts(0.13))
    renamed_world = rename(world(), %{"R-two" => "My desk", "T-one" => "Moved label"})

    renamed =
      reverse
      |> rename_binding("sources", "T-one", "Moved label")
      |> rename_binding("receivers", "R-two", "My desk")

    replay = render(renamed_world, "My desk", renamed, power_opts(0.13))

    assert base == reordered
    assert base.samples == replay.samples
    assert base.metrics == replay.metrics
    assert base.noise_seed == replay.noise_seed
    assert base.receiver_key == replay.receiver_key
    assert replay.receiver_id == "My desk"
    assert replay.serving_transmitter_id == "Moved label"

    assert Enum.map(base.dsp_path_set.paths, & &1.id) ==
             Enum.map(replay.dsp_path_set.paths, & &1.id)

    assert base.display.path_set.path_ids == replay.display.path_set.path_ids
  end

  test "named receivers show distinct link budgets, AWGN streams and consistently identified paths" do
    settings = update_source(policy("independent"), "beta", "tx_power_dbm", 20)
    a = render(world(), "R-one", settings, power_opts(0.125))
    b = render(world(), "R-two", settings, power_opts(0.125))
    assert a.receiver_id == "R-one"
    assert b.receiver_id == "R-two"
    assert a.receiver_key == "near"
    assert b.receiver_key == "edge"
    assert a.noise_seed != b.noise_seed
    assert a.samples != b.samples
    assert_in_delta(a.metrics.expected_interference_power, 10.0 * los_power(2.0), 2.0e-7)
    assert_in_delta(b.metrics.expected_interference_power, 10.0 * los_power(5.0), 2.0e-7)
    assert_in_delta(b.metrics.expected_signal_power, los_power(1.0), 1.0e-12)
    assert b.metrics.sinr_db > a.metrics.sinr_db
    assert Enum.all?(a.dsp_path_set.paths, &(&1.rx_id == "R-one" and &1.receiver_key == "near"))
    assert Enum.all?(b.dsp_path_set.paths, &(&1.rx_id == "R-two" and &1.receiver_key == "edge"))

    assert MapSet.new(Enum.map(a.dsp_path_set.paths, & &1.source_key)) ==
             MapSet.new(["alpha", "beta"])
  end

  test "noise is the same single seeded stream even when another transmitter is added" do
    policy = policy("independent")
    world = world()
    fixed = without(world, "T-two")
    fewer = remove_source(policy, "beta")

    noisy_pair = render(world, "R-one", policy, power_opts(0.23))
    clean_pair = render(world, "R-one", policy, @base)
    noisy_one = render(fixed, "R-one", fewer, power_opts(0.23))
    clean_one = render(fixed, "R-one", fewer, @base)

    assert noisy_one.noise_seed == noisy_pair.noise_seed
    assert noisy_one.metrics.expected_noise_power == 0.23
    assert noisy_pair.metrics.expected_noise_power == 0.23

    assert_samples(
      subtract(noisy_pair.samples, clean_pair.samples),
      subtract(noisy_one.samples, clean_one.samples),
      2.0e-7
    )

    {{nre, nim}, {cre, cim}} = {hd(noisy_one.samples), hd(clean_one.samples)}
    assert {cre, cim} == {0.0, 0.0}

    ref =
      Chronos.DSP.Reference.render_samples([{0.0, 0.0}], [], @rate, 0.23, noisy_one.noise_seed)

    assert_samples([{nre, nim}], ref, 3.0e-8)
  end

  test "absolute mode applies source gain and reports dBm without mistaking dBm subtraction for SINR" do
    policy = update_source(policy("independent"), "alpha", "tx_gain_dbi", 3.0)

    opts =
      Keyword.merge(@base,
        link_budget: :absolute,
        cable_loss_db: 6.0,
        noise_figure_db: 10.0,
        bandwidth_hz: 1.0e6
      )

    result = render(world(), "R-one", policy, opts)

    path_factor = :math.pow(@speed_of_light / (4.0 * :math.pi() * 2.4e9), 2)
    expected_signal = los_power(2.0) * path_factor * :math.pow(10.0, (3.0 - 6.0) / 10.0)
    expected_interference = los_power(2.0) * path_factor * :math.pow(10.0, -6.0 / 10.0)
    expected_noise = :math.pow(10.0, (-104.0 - 10.0) / 10.0)

    assert result.metrics.power_unit == "dBm"

    assert_in_delta(
      result.metrics.expected_signal_power,
      10.0 + 10.0 * :math.log10(expected_signal),
      5.0e-7
    )

    assert_in_delta(
      result.metrics.expected_interference_power,
      10.0 + 10.0 * :math.log10(expected_interference),
      5.0e-7
    )

    assert_in_delta(result.metrics.expected_noise_power, -104.0, 1.0e-12)

    assert_in_delta(
      result.metrics.snr_db,
      10.0 * :math.log10(expected_signal / expected_noise),
      5.0e-7
    )

    assert_in_delta(
      result.metrics.sinr_db,
      10.0 * :math.log10(expected_signal / (expected_noise + expected_interference)),
      5.0e-7
    )
  end

  test "the shared DSP budget is 32 across transmitters, independent from 64 display paths" do
    sources =
      for n <- 1..35, do: source("S#{n}", "s#{String.pad_leading(to_string(n), 2, "0")}", n)

    inputs = %{
      policy("independent")
      | "sources" => Enum.reverse(sources),
        "serving_source_key" => "s35"
    }

    world =
      World.new()
      |> World.add_node(node("R-one", :rx, 0.0))
      |> World.add_node(node("R-two", :rx, -3.0))
      |> then(fn world ->
        Enum.reduce(sources, world, fn source, acc ->
          World.add_node(acc, node(source["node_id"], :tx, 1.0))
        end)
      end)

    result = render(world, "R-one", inputs, @base)
    assert result.display.path_set.count == 35
    assert result.display.path_set.cap == 64
    assert result.dsp_path_set.count == 32
    assert result.dsp_path_set.cap == 32
    assert result.dsp_path_set.dropped_at_final_cap == 3
    assert result.dsp_path_set.omitted_count == 3
    assert result.dsp_path_set.truncation == "truncated"
    assert result.metrics.full_scene_ratio_state == "unknown_omitted_paths"
    assert result.serving_source_key == "s35"
    assert result.metrics.sinr_db == nil

    assert Enum.map(result.dsp_path_set.paths, & &1.id) ==
             Enum.take(result.display.path_set.path_ids, 32)

    lazy = render(world, "R-one", inputs, Keyword.put(@base, :display_paths, false))
    assert Map.put(lazy, :display, result.display) == result
  end

  test "version, fields, bindings, serving node and experimental limits reject unsupported cases" do
    input = policy("independent")

    for {bad, field} <- [
          {Map.put(input, "version", 2), "version"},
          {Map.put(input, "extra", false), "source_policy"},
          {Map.put(input, "serving_source_key", "missing"), "serving_source_key"},
          {update_source(input, "beta", "node_id", "wrong"), "sources"},
          {update_source(input, "beta", "modulation", "auto"), "sources[1].modulation"},
          {update_source(input, "beta", "tx_power_dbm", 31), "sources[1].tx_power_dbm"},
          {update_source(input, "beta", "carrier_freq_hz", 915_000_000), "sources[1]"},
          {update_source(policy("synchronized_shared"), "beta", "modulation", "qpsk"), "sources"}
        ] do
      assert {:error, %SourcePolicy.Error{field: ^field}} =
               SourceExperiment.render(world(), "R-one", bad, @base)
    end

    assert {:error, %SourcePolicy.Error{field: "receiver_id"}} =
             SourceExperiment.render(world(), "miss", input, @base)

    assert {:error, %SourcePolicy.Error{field: "channel_model"}} =
             SourceExperiment.render(
               world(),
               "R-one",
               input,
               Keyword.put(@base, :channel_model, {:statistical, :pedestrian_a})
             )
  end

  @tag :requires_nif
  test "seeds and controls match both engines; power expectations come from the LOS geometry" do
    input = policy("independent")
    low_interferer = update_source(input, "beta", "tx_power_dbm", 0)
    inverted = update_source(policy("synchronized_shared"), "beta", "phase_rad", :math.pi())

    for seed <- [0, 1, 91, 47_913, 4_294_967_295] do
      Application.delete_env(:chronos, :nif_loaded_override)
      assert DSP.nif_loaded?(), "build the test NIF before running this gate"
      opts = Keyword.put(power_opts(0.2), :seed, seed)
      training_opts = Keyword.merge(opts, noise_power: 0.0, receiver_mode: :timing_aligned)

      native = render(world(), "R-two", input, opts)
      native_trained = render(world(), "R-two", low_interferer, training_opts)
      native_null = render(world(), "R-one", inverted, Keyword.put(@base, :seed, seed))

      Application.put_env(:chronos, :nif_loaded_override, false)
      reference = render(world(), "R-two", input, opts)
      reference_trained = render(world(), "R-two", low_interferer, training_opts)
      reference_null = render(world(), "R-one", inverted, Keyword.put(@base, :seed, seed))

      assert native.engine == "native"
      assert native_trained.engine == "native"
      assert reference.engine == "reference"
      assert reference_trained.engine == "reference"

      for result <- [native, reference] do
        assert_in_delta(result.metrics.expected_signal_power, los_power(1.0), 1.0e-12)
        assert_in_delta(result.metrics.expected_interference_power, los_power(5.0), 2.0e-9)

        assert_in_delta(
          result.metrics.sinr_db,
          10.0 * :math.log10(los_power(1.0) / (los_power(5.0) + 0.2)),
          4.0e-8
        )
      end

      for result <- [native_trained, reference_trained] do
        assert_in_delta(result.metrics.expected_signal_power, los_power(1.0, 336), 1.0e-12)

        assert_in_delta(
          result.metrics.expected_interference_power,
          0.1 * los_power(5.0, 336),
          2.0e-9
        )

        assert result.receiver_report.sync_status == "acquired"
        assert result.receiver_report.bits_evaluated == 128
        assert result.receiver_report.bit_errors == 0
        assert result.metrics.power_estimate_window == "full_capture_iid_reference"
        assert result.receiver_report.payload_seed != result.noise_seed
        assert Enum.any?(Enum.slice(result.samples, 1, 15), &(&1 != {0.0, 0.0}))
      end

      without_interferer =
        render(
          without(world(), "T-two"),
          "R-two",
          remove_source(low_interferer, "beta"),
          training_opts
        )

      assert without_interferer.receiver_report.payload_seed ==
               reference_trained.receiver_report.payload_seed

      assert Enum.take(without_interferer.samples, 16) == List.duplicate({0.0, 0.0}, 16)
      assert without_interferer.samples != reference_trained.samples

      for result <- [native_null, reference_null] do
        assert result.metrics.expected_signal_power == 0.0
        assert result.metrics.sinr_db == nil
        assert result.metrics.observed_block_power < 1.0e-29
      end

      # Per clean component: rounded fraction and complement, two products
      # and one add for interpolation; rounded complex phasor, two products
      # and an add/subtract per quadrature, and one gain multiplication.
      # AWGN rounds the draw, scale and product. Groups add in binary64 and
      # then pack once to binary32. Use 4e-7 for these bounded-amplitude fixtures
      # (3.4 binary32 ulps between 1 and 2, not a global tolerance).
      assert_samples(native.samples, reference.samples, 4.0e-7)
      assert_samples(native_trained.samples, reference_trained.samples, 4.0e-7)
      assert_samples(native_null.samples, reference_null.samples, 1.0e-14)
    end
  end

  defp los_power(distance, count \\ @count) do
    fractional = distance * @rate / @speed_of_light

    (count - 1) / count * (fractional * fractional + (1.0 - fractional) ** 2) /
      (distance * distance)
  end

  defp policy(mode) do
    shared? = mode == "synchronized_shared"

    %{
      "version" => 1,
      "mode" => mode,
      "serving_source_key" => "alpha",
      "shared_waveform_seed" => if(shared?, do: 64),
      "sources" => [
        source("T-one", "alpha", if(!shared?, do: 11)),
        source("T-two", "beta", if(!shared?, do: 11))
      ],
      "receivers" => [
        %{"key" => "near", "node_id" => "R-one"},
        %{"key" => "edge", "node_id" => "R-two"}
      ]
    }
  end

  defp source(id, key, seed) do
    %{
      "key" => key,
      "node_id" => id,
      "waveform_seed" => seed,
      "tx_power_dbm" => 10,
      "tx_gain_dbi" => 0.0,
      "phase_rad" => 0.0,
      "modulation" => "bpsk"
    }
  end

  defp world do
    World.new()
    |> World.add_node(node("T-one", :tx, -2.0))
    |> World.add_node(node("T-two", :tx, 2.0))
    |> World.add_node(node("R-one", :rx, 0.0))
    |> World.add_node(node("R-two", :rx, -3.0))
  end

  defp node(id, type, x), do: %Node{id: id, type: type, pos: {x, 0.0, 0.0}, vel: {0.0, 0.0, 0.0}}
  defp power_opts(noise), do: Keyword.put(@base, :noise_power, noise)

  defp render(world, id, policy, opts) do
    assert {:ok, result} = SourceExperiment.render(world, id, policy, opts)
    result
  end

  defp without(world, id) do
    assert {:ok, result} = World.remove_node(world, id)
    result
  end

  defp remove_source(policy, key),
    do: Map.update!(policy, "sources", &Enum.reject(&1, fn x -> x["key"] == key end))

  defp update_source(policy, key, field, value) do
    Map.update!(
      policy,
      "sources",
      &Enum.map(&1, fn x -> if(x["key"] == key, do: Map.put(x, field, value), else: x) end)
    )
  end

  defp rename(world, names) do
    %{
      world
      | nodes:
          Map.new(world.nodes, fn {id, node} ->
            new = Map.get(names, id, id)
            {new, %{node | id: new}}
          end)
    }
  end

  defp rename_binding(policy, group, old, new) do
    Map.update!(
      policy,
      group,
      &Enum.map(&1, fn x -> if(x["node_id"] == old, do: %{x | "node_id" => new}, else: x) end)
    )
  end

  defp subtract(a, b), do: Enum.zip_with(a, b, fn {ar, ai}, {br, bi} -> {ar - br, ai - bi} end)

  defp assert_samples(a, b, tolerance) do
    assert length(a) == length(b)

    Enum.zip(a, b)
    |> Enum.each(fn {{ar, ai}, {br, bi}} ->
      assert_in_delta(ar, br, tolerance)
      assert_in_delta(ai, bi, tolerance)
    end)
  end

  defp restore_env(key, nil), do: Application.delete_env(:chronos, key)
  defp restore_env(key, value), do: Application.put_env(:chronos, key, value)
end
