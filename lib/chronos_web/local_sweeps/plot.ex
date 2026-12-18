defmodule ChronosWeb.LocalSweeps.Plot do
  @moduledoc false
  use Phoenix.Component

  @limit 12

  attr(:summaries, :list, required: true)
  attr(:power_basis, :map, required: true)
  attr(:power_target, :map, default: nil)

  def comparison(assigns) do
    with_groups = Enum.with_index(assigns.summaries, 1)

    assigns =
      assign(assigns,
        power: series(with_groups, :sample_power_linear, nil, assigns.power_basis.unit != nil),
        ber: series(with_groups, :block_ber, 1, true),
        limit: @limit
      )

    ~H"""
    <div class="sweep-comparison" id="sweep-comparison">
      <div class="sweep-comparison-intro">
        <p class="project-muted">
          Diamond: mean across seeds. Whisker: mean ± sample standard deviation, from two or more seeds. Whiskers stop at physical bounds. The table gives the unclipped spread and includes unmeasured groups.
        </p>
        <a href="#sweep-table-heading">Read the comparison table</a>
      </div>
      <p :if={@power_target} class="project-muted">
        TX power labels refer to <strong><%= @power_target.source_key || "the shared transmitter setting" %></strong>.
      </p>
      <div class="sweep-plot-panels">
        <.panel
          id="power"
          heading="Mean sample power"
          unit={@power_basis.unit}
          window={@power_basis.window}
          series={@power}
          empty={@power_basis.note}
          limit={@limit}
        />
        <.panel
          id="ber"
          heading="Mean block BER"
          unit="fraction of evaluated bits"
          series={@ber}
          empty="At least two groups with scored blocks are needed to compare BER."
          limit={@limit}
        />
      </div>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:heading, :string, required: true)
  attr(:unit, :string, required: true)
  attr(:window, :string, default: nil)
  attr(:series, :map, required: true)
  attr(:empty, :string, required: true)
  attr(:limit, :integer, required: true)

  defp panel(assigns) do
    ~H"""
    <section class="sweep-plot" id={"sweep-plot-#{@id}"} aria-labelledby={"sweep-plot-#{@id}-heading"}>
      <h3 id={"sweep-plot-#{@id}-heading"}><%= @heading %></h3>
      <p :if={@unit} class="project-muted sweep-plot-unit"><%= @unit %></p>
      <p :if={@window} class="project-muted"><%= @window %></p>
      <p :if={@series == nil} class="project-muted"><%= @empty %></p>
      <p :if={@series && @series.count > @limit} class="project-muted">
        Showing the first <%= @limit %> of <%= @series.count %> comparable groups in plan order. All groups are in the table.
      </p>
      <div :if={@series} class="sweep-plot-scale" aria-hidden="true">
        <%= if @series.maximum == 0 do %>
          <span>All shown values are 0</span>
        <% else %>
          <span>0</span><span><%= number(@series.maximum / 2) %></span><span><%= number(@series.maximum) %></span>
        <% end %>
      </div>
      <ul :if={@series} class="sweep-plot-rows" aria-label={@heading <> " by planned group"}>
        <li :for={point <- @series.points} class="sweep-plot-row" data-group={point.group} data-mean={point.mean} data-spread={point.spread} data-seeds={point.count}>
          <div class="sweep-plot-label">
            <span><strong>G<%= point.group %></strong> <%= label(point.summary) %></span>
            <span class="sweep-plot-number"><%= number(point.mean) %> <span class="project-muted">(<%= point.count %> <%= if point.count == 1, do: "seed", else: "seeds" %>)</span></span>
          </div>
          <div class="sweep-plot-track" aria-hidden="true">
            <span :if={point.spread != nil} class="sweep-plot-whisker" style={"--plot-start: #{point.start}%; --plot-size: #{point.size}%"}></span>
            <span class="sweep-plot-mean" style={"--plot-position: #{point.position}%"}></span>
          </div>
          <span class="project-screen-reader">Sample standard deviation: <%= if point.spread != nil, do: number(point.spread), else: "not available from one seed" %>.</span>
        </li>
      </ul>
    </section>
    """
  end

  @power_units %{
    "dBm" => "linear, referenced to 10 mW",
    "relative_linear" => "relative linear renderer units"
  }
  @capture_windows %{
    "nominal_payload_before_correction" => "Nominal payload before receiver correction",
    "full_capture_before_correction" => "Full raw capture before receiver correction"
  }
  @needs_groups "At least two groups with recorded samples are needed to compare power."

  def power_basis(rows, legacy?) do
    signatures =
      for {_id, %{"status" => "ok", "measurement" => measurement}} <- rows do
        reported_window = measurement["observed_power_window"]

        window =
          if legacy? and is_nil(reported_window),
            do: "Raw receiver block before correction",
            else: @capture_windows[reported_window]

        with unit when is_binary(unit) <- @power_units[measurement["power_unit"]],
             true <- is_binary(window),
             count when is_integer(count) and count > 0 <- measurement["complex_sample_count"],
             power when is_number(power) and power >= 0 <- measurement["sample_power_linear"] do
          {unit, window}
        else
          _ -> :unmatched
        end
      end

    case Enum.uniq(signatures) do
      [{unit, window}] ->
        %{unit: unit, window: window, note: @needs_groups, unavailable: nil}

      [] ->
        %{unit: nil, window: nil, note: @needs_groups, unavailable: "Not recorded"}

      _ ->
        %{
          unit: nil,
          window: nil,
          note:
            "Power is not plotted when valid samples, units or sample windows cannot be matched.",
          unavailable: "Not comparable"
        }
    end
  end

  defp series(_groups, _metric, _bound, false), do: nil

  defp series(groups, metric, bound, true) do
    values =
      for {summary, group} <- groups,
          %{n: count, mean: mean, sample_sd: sd} <- [Map.fetch!(summary, metric)],
          count > 0 and is_number(mean) and mean >= 0 and (bound == nil or mean <= bound) do
        spread = if count > 1 and is_number(sd) and sd >= 0, do: sd
        %{summary: summary, group: group, mean: mean, count: count, spread: spread}
      end

    if length(values) >= 2 do
      shown = Enum.take(values, @limit)
      maximum = bound || Enum.max(Enum.map(shown, &(&1.mean + (&1.spread || 0))))

      points =
        Enum.map(shown, fn point ->
          start = percent(max(0, point.mean - (point.spread || 0)), maximum)
          finish = percent(min(maximum, point.mean + (point.spread || 0)), maximum)

          Map.merge(point, %{
            position: percent(point.mean, maximum),
            start: start,
            size: finish - start
          })
        end)

      %{count: length(values), maximum: maximum, points: points}
    end
  end

  defp percent(_value, maximum) when maximum == 0, do: 0
  defp percent(value, maximum), do: 100 * (value / maximum)

  defp label(summary) do
    power = if is_number(summary[:tx_power_dbm]), do: " · #{summary.tx_power_dbm} dBm TX"

    "#{summary.material || "Unchanged"} · #{carrier(summary.carrier_hz)}#{power} · #{summary.receiver_id || "No receiver"} · tick #{summary.tick}"
  end

  defp carrier(hz) when is_integer(hz) and rem(hz, 1_000_000) == 0,
    do: "#{number(hz / 1_000_000_000)} GHz"

  defp carrier(hz), do: "#{hz} Hz"

  defp number(value) when value == 0, do: "0"

  defp number(value) when value >= 0.001 and value < 1_000,
    do: :erlang.float_to_binary(value * 1.0, [:compact, {:decimals, 4}])

  defp number(value), do: :erlang.float_to_binary(value * 1.0, scientific: 3)
end
