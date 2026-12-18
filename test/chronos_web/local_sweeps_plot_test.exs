defmodule ChronosWeb.LocalSweepsPlotTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias ChronosWeb.LocalSweeps.Plot

  test "compares recorded means, with descriptive spread only for repeated seeds" do
    first = summary(1, stats(0.2, 0.3, 2), stats(0.8, 0.4, 2))
    second = summary(2, stats(0.8, nil, 1), stats(0.0, nil, 1))
    pending = summary(3, stats(nil, nil, 0), stats(nil, nil, 0))

    rendered =
      render([first, second, pending], %{"ok" => row("dBm"), "failed" => %{"status" => "error"}})

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power .sweep-plot-unit")) ==
             "linear, referenced to 10 mW"

    assert attrs(rendered, "#sweep-plot-power", "data-group") == ["1", "2"]
    assert attrs(rendered, "#sweep-plot-power", "data-mean") == ["0.2", "0.8"]
    assert attrs(rendered, "#sweep-plot-power", "data-spread") == ["0.3"]
    assert attrs(rendered, "#sweep-plot-ber", "data-mean") == ["0.8", "0.0"]
    assert attrs(rendered, "#sweep-plot-ber", "data-spread") == ["0.4"]

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power .sweep-plot-scale"), sep: " ") =~
             "0 0.4 0.8"

    assert Floki.text(Floki.find(rendered, "#sweep-plot-ber .sweep-plot-scale"), sep: " ") =~
             "0 0.5 1.0"

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power li[data-group='2']")) =~
             "2.4 GHz · 5 dBm TX"

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power li[data-group='2']")) =~
             "not available from one seed"
  end

  test "an empty or solitary group never becomes a comparison or a fabricated zero" do
    missing = stats(nil, nil, 0)
    single = summary(1, stats(0.5, nil, 1), missing)
    pending = summary(2, missing, missing)

    for {groups, rows} <- [
          {[pending], %{}},
          {[single, pending], %{"one" => row("relative_linear")}}
        ] do
      rendered = render(groups, rows)

      assert Floki.text(Floki.find(rendered, "#sweep-plot-power")) =~
               "At least two groups with recorded samples"

      assert Floki.text(Floki.find(rendered, "#sweep-plot-ber")) =~
               "At least two groups with scored blocks"

      assert Floki.find(rendered, ".sweep-plot-row") == []
      assert Floki.attribute(Floki.find(rendered, "a"), "href") == ["#sweep-table-heading"]
    end
  end

  test "refuses mixed power units and different sample windows without discarding valid BER" do
    a = summary(1, stats(0.2, nil, 1), stats(0.05, nil, 1))
    b = summary(2, stats(0.1, nil, 1), stats(0.15, nil, 1))

    for incompatible <- [row("relative_linear"), row("dBm", "full_capture_before_correction")] do
      rendered = render([a, b], %{"one" => row("dBm"), "two" => incompatible})

      assert Floki.text(Floki.find(rendered, "#sweep-plot-power")) =~
               "valid samples, units or sample windows cannot be matched"

      assert attrs(rendered, "#sweep-plot-power", "data-group") == []
      assert attrs(rendered, "#sweep-plot-ber", "data-mean") == ["0.05", "0.15"]
    end
  end

  test "shows measured zero without a fake range and caps the preview in plan order" do
    zero = stats(0.0, nil, 1)
    groups = for tick <- 1..14, do: summary(tick, zero, stats(nil, nil, 0))
    rendered = render(groups, %{"one" => row("relative_linear")})

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power .sweep-plot-unit")) ==
             "relative linear renderer units"

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power")) =~ "All shown values are 0"

    assert Floki.text(Floki.find(rendered, "#sweep-plot-power")) =~
             "first 12 of 14 comparable groups in plan order"

    assert attrs(rendered, "#sweep-plot-power", "data-group") ==
             Enum.map(1..12, &Integer.to_string/1)
  end

  defp render(summaries, rows),
    do:
      render_component(&Plot.comparison/1, %{
        summaries: summaries,
        power_basis: Plot.power_basis(rows, false)
      })
      |> Floki.parse_fragment!()

  defp attrs(rendered, section, attribute),
    do: Floki.attribute(Floki.find(rendered, "#{section} li.sweep-plot-row"), attribute)

  defp stats(mean, sample_sd, n), do: %{mean: mean, sample_sd: sample_sd, n: n}

  defp summary(tick, power, ber) do
    %{
      material: "concrete",
      carrier_hz: 2_400_000_000,
      receiver_id: "rx1",
      tx_power_dbm: 5,
      tick: tick,
      sample_power_linear: power,
      block_ber: ber
    }
  end

  defp row(unit, window \\ "nominal_payload_before_correction") do
    %{
      "status" => "ok",
      "measurement" => %{
        "power_unit" => unit,
        "observed_power_window" => window,
        "complex_sample_count" => 128,
        "sample_power_linear" => 0.2
      }
    }
  end
end
