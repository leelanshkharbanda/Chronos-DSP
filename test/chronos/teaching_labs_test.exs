defmodule Chronos.TeachingLabsTest do
  use ExUnit.Case, async: false

  alias Chronos.{CLI, DSP, RunState, SpatialProbe, TeachingLabs}

  @c 299_792_458.0
  @catalogue TeachingLabs.catalogue()

  @tag :requires_nif
  test "the same catalogue inputs pass theoretical controls in the actual native and explicit reference CLI" do
    saved = Application.fetch_env(:chronos, :nif_loaded_override)
    on_exit(fn -> set_override(saved) end)
    set_override(:error)
    assert DSP.nif_loaded?(), "a real native DSP is required for this teaching gate"

    native = verify_engine("native")
    set_override({:ok, false})
    reference = verify_engine("reference")

    for {key, %{raw: a}} <- native do
      %{raw: b} = Map.fetch!(reference, key)
      assert length(a) == length(b)

      # Bounded-amplitude fixtures only. Per component: float32 interpolation,
      # complex rotation, gain and optional AWGN add within a few ulps near 1.
      for {[re_a, im_a], [re_b, im_b]} <- Enum.zip(a, b) do
        assert_in_delta re_a, re_b, 4.0e-7
        assert_in_delta im_a, im_b, 4.0e-7
      end
    end
  end

  test "every lab is immutable and the selector is not a path resolver" do
    assert length(@catalogue["labs"]) == 9
    assert {:error, :unknown_lab_or_run} = TeachingLabs.select("coverage", "unlisted")
    assert {:error, :unknown_lab_or_run} = TeachingLabs.select("../OPEN", nil)
    assert :error = TeachingLabs.asset("../../mix.exs")

    for {key, meta} <- @catalogue["assets"] do
      {:ok, asset} = TeachingLabs.asset(key)
      assert asset.bytes == File.read!(Path.join("examples", meta["path"]))
      doc = Jason.decode!(asset.bytes)
      assert doc["version"] == meta["schema"]
      assert asset.digest == meta["sha256"]
    end
  end

  defp verify_engine(engine) do
    rows =
      for lab <- @catalogue["labs"], run <- lab["runs"], into: %{} do
        {:ok, context} = TeachingLabs.select(lab["id"], run["id"])
        %{"observations" => [row]} = actual = replay(context, "json")

        assert actual["schema_version"] == run["result_schema"]
        assert actual["project"]["sha256"] == @catalogue["assets"][lab["project"]]["sha256"]
        assert (actual["propagation_model"] || actual["model_version"]) == lab["model"]
        assert row["engine"]["engine"] == engine
        assert row["engine"]["engine_version"] == @catalogue["engines"][engine]
        assert row["receiver_id"] == run["receiver"]
        assert row["tick"] == run["tick"]

        if id = run["experiment"] do
          assert actual["experiment"]["sha256"] == @catalogue["assets"][id]["sha256"]
        else
          assert is_nil(actual["experiment"])
        end

        {:ok, library_json} = TeachingLabs.export(context, :json)
        assert actual == Jason.decode!(IO.iodata_to_binary(library_json))
        measurement = summarize(context, row)
        assert measurement.radio["power_unit"] == lab["power_unit"]

        # Compute the observed power independently from the exported raw I/Q.
        mean = mean_square(row["samples"])
        expected = if lab["power_unit"] == "dBm", do: 10 + 10 * :math.log10(mean), else: mean
        assert_in_delta measurement.radio["observed_block_power"], expected, 2.0e-10

        {{lab["id"], run["id"]}, measurement}
      end

    free_space(rows)
    wall(rows)
    materials(rows)
    interference(rows)
    motion(rows)
    timing(rows)
    noise(rows, engine)
    coverage(rows, engine)
    rows
  end

  defp summarize(context, row) do
    metrics = get_in(row, ["frame", "metrics"]) || row["metrics"]

    %{
      radio: metrics["radio"] || metrics,
      paths: (metrics["dsp_path_set"] || row["dsp_path_set"])["paths"],
      report: metrics["receiver"] || row["receiver_report"],
      raw: get_in(row, ["frame", "dsp", "raw_receiver_capture", "samples"]) || row["samples"],
      frame: row["frame"],
      context: context
    }
  end

  defp free_space(rows) do
    near = rows[{"free-space", "near"}]
    far = rows[{"free-space", "far"}]

    for {value, metres} <- [{near, 2}, {far, 4}] do
      assert [%{"kind" => "los", "delay_s" => tau}] = value.paths
      assert_in_delta tau, metres / @c, 2.0e-15
      assert_in_delta value.radio["path_power_sum"], 1 / (metres * metres), 1.0e-12
      assert_in_delta value.radio["expected_clean_signal_power"], los_power(metres, 128), 2.0e-12
      assert nil == value.radio["estimated_snr_db"]
      assert "noise_free" == value.radio["snr_state"]
    end

    assert_in_delta 10 * :math.log10(far.radio["path_power_sum"] / near.radio["path_power_sum"]),
                    -20 * :math.log10(2),
                    1.0e-12
  end

  defp wall(rows) do
    open = rows[{"wall-replay", "open"}]
    concrete = rows[{"wall-replay", "concrete"}]
    assert [%{"kind" => "los"}] = open.paths
    assert ["diffraction", "transmission"] == kinds(concrete)
    assert open.frame["nodes"] == concrete.frame["nodes"]
    assert open.frame["time_s"] == concrete.frame["time_s"]
    assert open.radio["noise_seed"] == concrete.radio["noise_seed"]
    assert concrete.radio["path_power_sum"] < open.radio["path_power_sum"]
    assert concrete.radio["observed_block_power"] < open.radio["observed_block_power"]

    assert abs(
             power_delta(open, concrete, "path_power_sum") -
               power_delta(open, concrete, "observed_block_power")
           ) > 1

    # Check each renderer against the stored v1 measurement, not new v2 numbers.
    for reading <- [open, concrete] do
      saved = reading.context.item.expected
      assert_in_delta reading.radio["path_power_sum"], saved["metrics"]["path_sum_dbm"], 1.0e-8

      for {[re, im], [saved_re, saved_im]} <- Enum.zip(reading.raw, saved["samples"]) do
        assert_in_delta re, saved_re, 1.0e-8
        assert_in_delta im, saved_im, 1.0e-8
      end
    end
  end

  defp power_delta(a, b, metric), do: a.radio[metric] - b.radio[metric]

  defp materials(rows) do
    concrete = rows[{"materials", "concrete"}]
    glass = rows[{"materials", "glass"}]
    open = rows[{"materials", "open"}]

    for {row, loss} <- [{concrete, 18}, {glass, 3}] do
      path = Enum.find(row.paths, &(&1["kind"] == "transmission"))
      assert_in_delta path["gain"], :math.pow(10, -loss / 20) / 4, 2.0e-8
      assert_in_delta path["delay_s"], 4 / @c, 2.0e-15
    end

    assert concrete.frame["nodes"] == glass.frame["nodes"]

    assert Enum.map(concrete.frame["walls"], & &1["vertices"]) ==
             Enum.map(glass.frame["walls"], & &1["vertices"])

    assert [%{"kind" => "los"}] = open.paths
  end

  defp interference(rows) do
    center = rows[{"interference", "center"}].radio
    desk = rows[{"interference", "desk"}].radio
    shared = rows[{"interference", "in-phase"}].radio
    opposite = rows[{"interference", "opposite"}].radio

    assert_in_delta center["expected_signal_power"], los_power(2, 128), 2.0e-12
    assert_in_delta center["expected_interference_power"], los_power(2, 128), 2.0e-12
    assert_in_delta center["sinr_db"], 0, 1.0e-12
    assert is_nil(center["snr_db"])

    assert_in_delta desk["sinr_db"],
                    10 * :math.log10(los_power(1, 128) / los_power(5, 128)),
                    3.0e-7

    assert_in_delta shared["expected_signal_power"], 4 * los_power(2, 128), 2.0e-10
    assert shared["expected_interference_power"] == 0.0
    assert opposite["expected_signal_power"] == 0.0
    assert opposite["observed_block_power"] < 1.0e-29
    assert is_nil(opposite["sinr_db"])
  end

  defp motion(rows) do
    for {run, sign} <- [{"away", -1}, {"toward", 1}, {"sideways", 0}, {"still", 0}] do
      row = rows[{"motion", run}]
      assert [%{"kind" => "los", "delay_s" => tau, "doppler_hz" => hz}] = row.paths
      assert_in_delta tau, 4 / @c, 2.0e-15
      assert_in_delta hz, sign * 2.4e9 / @c, 5.0e-7
      assert_in_delta row.radio["path_power_sum"], 1 / 16, 1.0e-12
    end

    assert rows[{"motion", "sideways"}].raw == rows[{"motion", "still"}].raw
    assert rows[{"motion", "away"}].raw != rows[{"motion", "toward"}].raw
  end

  defp timing(rows) do
    raw = rows[{"timing", "raw"}]
    trained = rows[{"timing", "trained"}]
    late = rows[{"timing", "late"}]
    mixed = rows[{"mixed-packet", "mixed"}]

    assert raw.report["sync_status"] == "not_attempted"
    assert length(raw.raw) == 128
    assert_in_delta hd(trained.paths)["delay_s"] * 1000, 512 / @c * 1000, 2.0e-12
    assert_in_delta hd(late.paths)["delay_s"] * 1.0e8, 512 / @c * 1.0e8, 2.0e-5
    assert trained.report["sync_status"] == "acquired"
    assert trained.report["bits_evaluated"] == 256
    assert trained.report["bit_errors"] == 0
    assert late.report["sync_status"] == "failed"
    assert late.report["sync_failure"] == "no_training_energy"
    assert late.report["bits_evaluated"] == 0
    assert is_nil(late.report["bit_errors"])

    # A causal delay of 170.78 samples plus the 16-sample leading guard
    # rules out any train energy in the first 186 samples.
    assert Enum.all?(Enum.take(late.raw, 186), &(&1 == [0.0, 0.0]))
    assert Enum.any?(Enum.drop(late.raw, 186), &(&1 != [0.0, 0.0]))
    assert is_nil(rows[{"mixed-packet", "block"}].report)
    assert mixed.report["sync_status"] == "acquired"
    assert mixed.report["bits_evaluated"] == 128
    assert Enum.any?(Enum.slice(mixed.raw, 1, 15), &(&1 != [0.0, 0.0]))

    for result <- [trained, late, mixed] do
      assert length(result.raw) == 336

      [_header | lines] =
        result.context |> replay("samples-csv") |> String.split("\r\n", trim: true)

      assert length(lines) == 336

      # A CSV line terminates this I/Q triple at its explicitly named unit;
      # earlier columns include quoted metadata and are intentionally ignored.
      for {{line, [re, im]}, index} <- Enum.zip(lines, result.raw) |> Enum.with_index() do
        assert [_, i, real, imag] =
                 Regex.run(
                   ~r/,([0-9]+),([-+eE.0-9]+),([-+eE.0-9]+),renderer_amplitude(?:,|$)/,
                   line
                 )

        assert String.to_integer(i) == index
        assert {^re, ""} = Float.parse(real)
        assert {^im, ""} = Float.parse(imag)
      end
    end
  end

  defp noise(rows, engine) do
    quiet = rows[{"noise", "quiet"}]
    noisy = rows[{"noise", "noisy"}]
    assert noisy.radio["expected_noise_power"] == 0.125

    assert quiet.radio["expected_clean_signal_power"] ==
             noisy.radio["expected_clean_signal_power"]

    [zero, on] =
      for saved <- [quiet, noisy] do
        for row <- replay(saved.context, "json", ["--range", "7:14"])["observations"] do
          assert row["engine"]["engine"] == engine
          row["samples"]
        end
      end

    windows =
      for {a, b} <- Enum.zip(zero, on) do
        mean_square(for {[ar, ai], [br, bi]} <- Enum.zip(a, b), do: [br - ar, bi - ai])
      end

    assert length(Enum.uniq(windows)) == 8
    # Squared complex Gaussian magnitude is exponential. Across 1024 samples
    # the reference standard error of the mean is 0.125/sqrt(1024); allow 4 SE.
    assert_in_delta Enum.sum(windows) / 8, 0.125, 4 * 0.125 / :math.sqrt(1024)
    assert abs(hd(windows) - 0.125) > 1.0e-5
  end

  defp coverage(rows, engine) do
    low = rows[{"coverage", "low"}]
    high = rows[{"coverage", "high"}]
    assert ["diffraction", "transmission"] == kinds(low)
    assert ["los"] == kinds(high)

    for {reading, z} <- [{low, 0.0}, {high, 1.5}] do
      item = reading.context.item
      world = item.checkpoint.world
      opts = RunState.render_opts(item.settings)
      assert {:ok, probe} = SpatialProbe.render(world, "rx", [2.0, 0.0, z], nil, opts)
      assert probe.engine == engine
      assert probe.point_m == [2.0, 0.0, z]
      assert probe.tick == 7

      assert_in_delta probe.expected_signal_power,
                      reading.radio["expected_clean_signal_power"],
                      1.0e-10
    end

    # Midpoint plane: z/2 = 0 is in the rectangle, while z/2 = 0.75 is above
    # it. The 4 m direct-only floor power excludes the diffracted path.
    floor = :math.pow(10, -18 / 10) / 16
    assert low.radio["expected_clean_signal_power"] > 3 * floor

    assert_in_delta high.radio["expected_clean_signal_power"],
                    los_power(:math.sqrt(16 + 1.5 ** 2), 128),
                    2.0e-12
  end

  defp kinds(reading), do: reading.paths |> Enum.map(& &1["kind"]) |> Enum.sort()

  defp mean_square(samples) do
    Enum.sum(for [re, im] <- samples, do: re * re + im * im) / length(samples)
  end

  defp los_power(distance, count) do
    fractional_delay = distance * 1000 / @c
    (count - 1) / count * ((1 - fractional_delay) ** 2 + fractional_delay ** 2) / distance ** 2
  end

  defp replay(context, format, optional \\ []) do
    chosen = context.run
    source = @catalogue["assets"][context.lab["project"]]["path"]
    flags = ["--variant", chosen["case"], "--receiver", chosen["receiver"], "--format", format]

    flags =
      if optional == [],
        do: flags ++ ["--tick", Integer.to_string(chosen["tick"])],
        else: flags ++ optional

    flags =
      if policy = chosen["experiment"],
        do:
          flags ++ ["--experiment", Path.join("examples", @catalogue["assets"][policy]["path"])],
        else: flags

    {:ok, stdout} = StringIO.open("")
    assert :ok = CLI.run([Path.join("examples", source) | flags], stdout: stdout)
    {_input, output} = StringIO.contents(stdout)
    StringIO.close(stdout)
    if format == "json", do: Jason.decode!(output), else: output
  end

  defp set_override(:error), do: Application.delete_env(:chronos, :nif_loaded_override)
  defp set_override({:ok, value}), do: Application.put_env(:chronos, :nif_loaded_override, value)
end
