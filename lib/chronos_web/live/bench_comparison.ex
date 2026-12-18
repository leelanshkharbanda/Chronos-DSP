defmodule ChronosWeb.BenchComparison do
  @moduledoc false

  use Phoenix.Component

  alias Chronos.{RunState, Timestep}

  attr(:comparison, :map, required: true)
  attr(:returnable, :boolean, default: true)

  def panel(assigns) do
    comparison = assigns.comparison
    baseline = comparison.baseline
    variant = comparison.variant
    inputs = inputs(baseline, variant)
    warnings = for input <- inputs, input.changed and input.blocking, do: input.label
    left = baseline.frame.metrics.radio
    right = variant.frame.metrics.radio

    power_rows =
      for {key, label} <- [
            path_power_sum: "Path-power sum",
            expected_clean_signal_power: "Clean-signal estimate",
            observed_block_power: "Observed noisy block",
            expected_noise_power: "Modeled noise"
          ] do
        before = Map.get(left, key)
        after_value = Map.get(right, key)

        %{
          key: key,
          label: label,
          before: power(before, left.power_unit),
          after_value: power(after_value, right.power_unit),
          delta: delta(warnings, before, after_value, left.power_unit)
        }
      end

    assigns =
      assign(assigns,
        baseline: baseline,
        variant: variant,
        inputs: inputs,
        warnings: warnings,
        power_rows: power_rows
      )

    ~H"""
    <section class="bench-comparison" aria-labelledby="bench-comparison-title">
      <header>
        <div>
          <h2 id="bench-comparison-title" tabindex="-1">What changed?</h2>
          <p>Compare the inputs before comparing the results.</p>
        </div>
        <button id="bench-close-compare" class="button small" type="button" phx-click="bench_close_compare">
          Back to bench
        </button>
      </header>
      <p :if={@baseline[:rf_case] || @variant[:rf_case]} class="bench-comparison-warning">
        This table compares raw geometry previews, not RF policies. Each pinned RF measurement stays attached to its sampled frame.
      </p>
      <div class="bench-comparison-grid">
        <div>
          <table id="bench-input-comparison" class="bench-table">
            <caption>Changed inputs</caption>
            <thead>
              <tr><th scope="col">Input</th><th scope="col">B · Pinned</th><th scope="col">V · Active</th><th scope="col">Status</th></tr>
            </thead>
            <tbody>
              <tr :for={input <- @inputs} data-input={input.id}>
                <th scope="row"><%= input.label %></th>
                <td><%= input.before %></td>
                <td><%= input.after_value %></td>
                <td data-changed={to_string(input.changed)}><%= if input.changed, do: "Changed", else: "Same" %></td>
              </tr>
            </tbody>
          </table>
          <p :if={@warnings != []} id="bench-comparison-warning" role="status" class="bench-comparison-warning">
            Deltas withheld. Inputs or units differ: <%= Enum.join(@warnings, ", ") %>.
          </p>
          <table id="bench-power-comparison" class="bench-table bench-power-table">
            <caption>Power evidence</caption>
            <thead>
              <tr><th scope="col">Quantity</th><th scope="col">B · Pinned</th><th scope="col">V · Active</th><th scope="col">Δ (V − B)</th></tr>
            </thead>
            <tbody>
              <tr :for={row <- @power_rows} data-quantity={row.key}>
                <th scope="row"><%= row.label %></th>
                <td data-side="baseline"><%= row.before %></td>
                <td data-side="variant"><%= row.after_value %></td>
                <td data-side="delta"><%= row.delta %></td>
              </tr>
            </tbody>
          </table>
          <p class="muted">
            Path-power sum counts the paths individually. The observed block includes combined phases and noise.
            A dash means missing or incomparable, not zero.
          </p>
        </div>
        <aside id="bench-path-summary" aria-label="Paths and provenance">
          <h3>Modeled paths</h3>
          <dl>
            <div data-path-side="baseline"><dt>B · Pinned</dt><dd><%= paths(@baseline.frame) %></dd></div>
            <div data-path-side="variant"><dt>V · Active</dt><dd><%= paths(@variant.frame) %></dd></div>
          </dl>
          <h3>Frame provenance</h3>
          <dl>
            <div><dt>Model</dt><dd><%= @variant.frame.model_version %></dd></div>
            <div><dt>B / V renderers</dt><dd><%= engine(@baseline.frame) %> / <%= engine(@variant.frame) %></dd></div>
            <div><dt>B / V noise seeds</dt><dd><%= @baseline.frame.effective_seed %> / <%= @variant.frame.effective_seed %></dd></div>
          </dl>
          <p class="muted">Illustrative propagation and noise settings. These are simulations, not field measurements.</p>
          <div :if={@returnable} class="bench-case-returns">
            <button type="button" class="button small" phx-click="bench_open_case" phx-value-side="baseline">Open pinned frame</button>
            <button type="button" class="button small" phx-click="bench_open_case" phx-value-side="variant">Open active frame</button>
          </div>
        </aside>
      </div>
    </section>
    """
  end

  defp inputs(%{frame: b, settings: bs}, %{frame: v, settings: vs}) do
    br = b.metrics.radio
    vr = v.metrics.radio

    radio_key = fn settings ->
      settings
      |> RunState.effective_settings()
      |> Map.fetch!(:values)
      |> Map.drop([:scenario, :seed, :tick, :sample_rate, :link_budget, :carrier_freq_hz])
    end

    [
      input("wall", "Wall", b.walls, v.walls, &wall_summary/1, false),
      input("seed", "Project seed", bs.seed, vs.seed),
      input("receiver", "Receiver", b.metrics.rx_id, v.metrics.rx_id),
      input("tick", "Frame time", b.tick, v.tick, &Timestep.readout/1),
      input("window", "Sample window", window(br), window(vr)),
      input("bounds", "Survey bounds", b.bounds, v.bounds, &bounds/1),
      input("carrier", "Carrier", bs.carrier_freq_hz, vs.carrier_freq_hz, &frequency/1),
      input("budget", "Link budget", bs.link_budget, vs.link_budget, &link_budget/1),
      input("power_unit", "Power unit", br.power_unit, vr.power_unit, &unit/1)
    ] ++
      changed_input("radio", "Other radio settings", radio_key.(bs), radio_key.(vs)) ++
      changed_input("nodes", "Radio positions or motion", b.nodes, v.nodes) ++
      changed_input("renderer", "Renderer", br.engine, vr.engine) ++
      changed_input("model", "Propagation model", b.model_version, v.model_version)
  end

  defp input(id, label, before, after_value, formatter \\ &plain/1, blocking \\ true) do
    %{
      id: id,
      label: label,
      before: formatter.(before),
      after_value: formatter.(after_value),
      changed: before != after_value,
      blocking: blocking
    }
  end

  defp changed_input(_id, _label, same, same), do: []

  defp changed_input(id, label, _before, _after_value),
    do: [input(id, label, "Pinned", "Altered")]

  defp window(%{sample_count: count, sample_rate_hz: rate}),
    do: "#{count} samples · #{decimal(rate / 1000)} kHz"

  defp frequency(hz), do: "#{decimal(hz / 1_000_000_000)} GHz"

  defp bounds(%{min: [x1, y1], max: [x2, y2]}) do
    "[#{decimal(x1)}, #{decimal(y1)}] → [#{decimal(x2)}, #{decimal(y2)}] m"
  end

  defp wall_summary([]), do: "None"

  defp wall_summary(walls) do
    Enum.map_join(walls, ", ", fn wall ->
      [x, _y, _z] = hd(wall.vertices)

      if Enum.all?(wall.vertices, fn [vx, _, _] -> vx == x end) do
        "#{wall.material} at x #{decimal(x)} m"
      else
        "#{wall.material} (#{wall.id})"
      end
    end)
  end

  defp link_budget(:absolute), do: "Absolute"
  defp link_budget(:normalized), do: "Normalized"
  defp link_budget(:physical), do: "Relative Friis"

  defp unit("dBm"), do: "dBm"
  defp unit("relative_linear"), do: "relative linear"
  defp unit(_other), do: "—"

  defp power(nil, _unit), do: "—"
  defp power(value, "dBm"), do: "#{decimal(value)} dBm"

  defp power(value, "relative_linear"),
    do: "#{:erlang.float_to_binary(value * 1.0, scientific: 4)} relative"

  defp power(_value, _unit), do: "—"

  defp delta([], before, after_value, "dBm") when is_number(before) and is_number(after_value) do
    difference = after_value - before
    sign = if difference > 0, do: "+", else: ""
    "#{sign}#{decimal(difference)} dB"
  end

  defp delta([], before, after_value, "relative_linear")
       when is_number(before) and is_number(after_value),
       do: power(after_value - before, "relative_linear")

  defp delta(_warnings, _before, _after, _unit), do: "—"
  defp decimal(value), do: :erlang.float_to_binary(value * 1.0, decimals: 2)

  defp paths(frame) do
    descriptions = Enum.map_join(frame.paths, " + ", &path_name(&1.kind))

    "#{length(frame.paths)} on stage" <>
      if(descriptions == "", do: "", else: " · #{descriptions}")
  end

  defp path_name("los"), do: "Line of sight"
  defp path_name("diffraction"), do: "Diffraction"
  defp path_name("transmission"), do: "Transmission"
  defp path_name(other), do: other

  defp engine(frame), do: plain(frame.metrics.radio.engine)
  defp plain(nil), do: "—"
  defp plain(term), do: to_string(term)
end
