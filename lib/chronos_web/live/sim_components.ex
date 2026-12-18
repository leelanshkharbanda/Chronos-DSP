defmodule ChronosWeb.SimComponents do
  @moduledoc """
  Declarative function components and display formatters for `ChronosWeb.SimLive`.
  """
  use Phoenix.Component

  alias Chronos.Channel.Physics
  alias Chronos.Scenario
  alias Chronos.Timestep

  # Inline transport/stage icons (D4): crisp 14x14 stroke icons that inherit
  # the control's text color via `stroke="currentColor"`. Each renders
  # `aria-hidden="true"` because the adjacent label names the action.
  defp play_icon(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M4 2.5 L11 7 L4 11.5 Z" fill="currentColor" stroke="none" /></svg>
    """
  end

  defp pause_icon(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M4 2.5 V11.5 M10 2.5 V11.5" /></svg>
    """
  end

  defp step_icon(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M3 2.5 L8.5 7 L3 11.5 Z" fill="currentColor" stroke="none" /><path d="M10.5 2.5 V11.5" /></svg>
    """
  end

  defp reset_icon(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M12 7 A5 5 0 1 1 10.2 3.1" /><path d="M10.2 1.8 V4.6 H7.4" /></svg>
    """
  end

  defp undo_icon(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M5.5 3 L2.5 6 L5.5 9" /><path d="M2.5 6 H8.5 A3.5 3.5 0 0 1 8.5 13 H6" transform="translate(0 -1.5)" /></svg>
    """
  end

  defp redo_icon(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M8.5 3 L11.5 6 L8.5 9" /><path d="M11.5 6 H5.5 A3.5 3.5 0 0 0 5.5 13 H8" transform="translate(0 -1.5)" /></svg>
    """
  end

  defp icon_3d(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M7 1.5 L12 4.2 V9.8 L7 12.5 L2 9.8 V4.2 Z" /><path d="M2 4.2 L7 7 L12 4.2 M7 7 V12.5" /></svg>
    """
  end

  defp icon_2d(assigns) do
    ~H"""
    <svg class="icon" width="14" height="14" viewBox="0 0 14 14" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><rect x="2" y="2.5" width="10" height="9" /><path d="M2 5.5 H12 M5.5 5.5 V11.5" /></svg>
    """
  end

  attr(:scenario, :string, required: true)
  attr(:view_mode, :string, required: true)
  attr(:show_first_run_cue, :boolean, required: true)
  attr(:show_tick, :boolean, default: true)
  attr(:tick, :integer, required: true)
  attr(:frame, :map, default: nil)
  slot(:caption)

  attr(:authored_world, :boolean, default: false)

  def scene_stage(assigns) do
    kinds = if assigns.frame, do: Enum.map(assigns.frame.paths, & &1.kind), else: []

    assigns =
      assign(assigns, :blocked_line_of_sight, "los" not in kinds and "transmission" in kinds)

    ~H"""
    <section class="panel scene-panel">
      <div class="panel-head">
        <div>
          <h2>Scene</h2>
          <p><%= if @authored_world, do: "Authored world", else: scenario_name(@scenario) %></p>
        </div>
        <div class="scene-head-meta">
          <div class="segmented view-toggle" role="group" aria-label="Canvas view">
            <button
              class={["segment", @view_mode == "three_d" && "is-active"]}
              phx-click="view_mode"
              phx-value-mode="three_d"
              aria-pressed={to_string(@view_mode == "three_d")}
              title="Freely orbitable 3D view (WebGL2; falls back to Canvas 2D)"
            >
              <.icon_3d />
              3D
            </button>
            <button
              class={["segment", @view_mode == "top_down" && "is-active"]}
              phx-click="view_mode"
              phx-value-mode="top_down"
              aria-pressed={to_string(@view_mode == "top_down")}
              title="Top-down XY view"
            >
              <.icon_2d />
              Top-down
            </button>
          </div>
          <button :if={!@show_tick && @view_mode == "three_d"} type="button" class="button ghost small" data-action="bench-fit">
            Fit
          </button>
          <span :if={@show_tick} class="tick"><%= Timestep.readout(@tick) %></span>
        </div>
      </div>
      <p :if={@show_first_run_cue} class="first-run-cue" role="note">
        Drag TX or RX in 3D (Top-down to drag walls) · Press 1/2/3/F for camera views
      </p>

      <div class="link-hud" data-link-hud>
        <% health = link_health(@frame) %>
        <span class={["link-hud-dot", "is-#{health.status}"]} data-status={health.status} data-hud-dot>
        </span>
        <span>Est. SNR <strong data-hud-snr><%= format_db(health.snr_db) %> dB</strong></span>
        <span>Margin <strong data-hud-margin><%= format_db(health.margin_db) %> dB</strong></span>
        <span data-hud-mod><%= health.modulation_label %></span>
        <span><strong data-hud-capacity><%= format_capacity(health.capacity_mbps) %></strong></span>
      </div>

      <p id="stage-renderer-status" class="stage-renderer-status" role="status" phx-update="ignore"></p>
      <div
        id="sim-canvas"
        class="scene-canvas"
        phx-hook="SimCanvas"
        phx-update="ignore"
        data-view={@view_mode}
        hidden={@view_mode == "three_d"}
      >
        <canvas aria-label={view_canvas_label(@view_mode)}></canvas>
      </div>

      <div
        id="sim-3d"
        class="scene-3d"
        phx-hook="ThreeScene"
        phx-update="ignore"
        data-view={@view_mode}
        hidden={@view_mode != "three_d"}
      >
        <p class="scene-3d-hud" hidden></p>
        <p class="scene-3d-hint" aria-hidden="true">
          Drag to orbit · scroll to zoom · right-drag to pan
        </p>
        <p class="scene-3d-loading" role="status" hidden>Loading 3D...</p>
        <button type="button" class="scene-3d-reset" hidden>Reset view</button>
      </div>

      <div :if={@show_tick} class="legend">
        <span><i class="swatch tx"></i>Transmitter</span>
        <span><i class="swatch rx"></i>Receiver</span>
        <span><i class="swatch los"></i>Line of sight</span>
        <span><i class="swatch reflection"></i>Reflection</span>
        <span><i class="swatch wall"></i>Wall</span>
      </div>
      <div :if={!@show_tick} class="legend bench-path-legend" aria-label="Path marks and geometry units">
        <span :if={@blocked_line_of_sight} id="bench-los-blocked">No direct line of sight; a modeled path crosses a wall.</span>
        <span :for={kind <- @frame.paths |> Enum.map(& &1.kind) |> Enum.uniq()}>
          <i class={["bench-path-mark", kind]} aria-hidden="true"></i><%= bench_path_name(kind) %>
        </span>
        <span class="bench-stage-units">Coordinates in m · Z is height</span>
      </div>
      <%= render_slot(@caption) %>
    </section>
    """
  end

  defp bench_path_name("los"), do: "Line of sight"
  defp bench_path_name("diffraction"), do: "Edge diffraction"
  defp bench_path_name("transmission"), do: "Through wall"
  defp bench_path_name("reflection"), do: "Reflection"
  defp bench_path_name(kind), do: String.capitalize(kind)

  attr(:frame, :map, required: true)
  attr(:baseline, :any, default: nil)
  attr(:compact, :boolean, default: false)

  def stats_strip(assigns) do
    ~H"""
    <section class="stats" aria-label="Link metrics">
      <div class="stat">
        <span>Paths</span>
        <strong><%= @frame.metrics.path_count %></strong>
        <div :if={@baseline} class="stat-delta">
          <.delta_badge
            delta={@frame.metrics.path_count - @baseline.path_count}
            polarity={:higher_better}
            format={&format_count_delta/1}
          />
        </div>
      </div>
      <div :if={!@compact} class="stat">
        <span>BER</span>
        <strong><%= format_ber(@frame.metrics.ber) %></strong>
        <div :if={@baseline} class="stat-delta">
          <.delta_badge
            delta={@frame.metrics.ber - @baseline.ber}
            polarity={:lower_better}
            format={&format_ber_delta/1}
          />
        </div>
        <span :if={@frame.metrics.link_budget_mode == "absolute"} class="muted">
          Est. SNR <%= format_db(get_in(@frame.metrics, [:radio, :estimated_snr_db])) %> dB · noise <%= format_db(
            Map.get(@frame.metrics, :noise_power_dbm)
          ) %> dBm
        </span>
      </div>
      <div class="stat">
        <span title="Mean power of the rendered block, including any injected noise"><%= if @compact, do: "Observed RX block", else: "RX power" %></span>
        <strong>
          <%= rx_power_value(@frame.metrics) %><span class="stat-unit"><%= rx_power_unit(
            @frame.metrics.link_budget_mode
          ) %></span>
        </strong>
        <div :if={@baseline} class="stat-delta">
          <.delta_badge
            delta={rx_power_delta_db(@frame.metrics, @baseline)}
            polarity={:higher_better}
            format={&format_power_delta/1}
          />
        </div>
      </div>
      <div class="stat">
        <span>Link budget</span>
        <span class="stat-chip"><%= link_budget_mode_label(
          @frame.metrics.link_budget_mode
        ) %></span>
      </div>
      <div :if={!@compact} class="stat">
        <span>FSPL</span>
        <strong><%= format_db(@frame.metrics.fspl_db) %><span class="stat-unit">dB</span></strong>
      </div>
      <div :if={!@compact} class="stat">
        <span>Scene</span>
        <strong><%= length(@frame.nodes) %>n / <%= length(@frame.walls) %>w</strong>
      </div>
    </section>
    """
  end

  def telemetry_panel(assigns) do
    ~H"""
    <section id="evidence-dock" class="panel telemetry" aria-label="Evidence and telemetry">
      <div class="panel-head compact">
        <h2 data-evidence-title>Telemetry</h2>
        <span class="muted" data-evidence-receiver>first receiver</span>
        <div class="telemetry-controls">
          <details class="bench-plot-options" open>
            <summary class="button ghost small">Plots</summary>
            <div class="telemetry-tabs" role="tablist" aria-label="Telemetry view">
            <button type="button" role="tab" class="telemetry-tab is-active" data-telemetry-tab="overview" aria-selected="true">Overview</button>
            <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="all" aria-selected="false">All 6</button>
            <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="constellation" aria-selected="false">Constellation</button>
            <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="waveform" aria-selected="false">Waveform</button>
            <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="spectrum" aria-selected="false">Spectrum</button>
            <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="pdp" aria-selected="false">CIR</button>
            <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="ber" aria-selected="false">BER</button>
              <button type="button" role="tab" class="telemetry-tab" data-telemetry-tab="hf" aria-selected="false">H(f)</button>
            </div>
          </details>
          <button type="button" class="button ghost small" data-bench-walk-toggle aria-pressed="false" aria-controls="walk-test" hidden>Walk test</button>
          <button type="button" class="button ghost small" data-telemetry-freeze aria-pressed="false" title="Freeze ghost reference trace (T)">Freeze</button>
          <button type="button" class="button ghost small" data-telemetry-expand aria-pressed="false">Expand</button>
        </div>
      </div>

      <div class="bench-wave-controls" data-bench-wave-controls hidden>
        <span data-bench-wave-status></span>
        <span data-bench-wave-baseline></span>
        <label for="bench-wave-cursor">Sample</label>
        <input type="range" id="bench-wave-cursor" min="0" max="0" value="0" disabled />
        <span data-bench-wave-value></span>
        <button type="button" class="button ghost small" data-bench-wave-table aria-controls="bench-wave-numerical" aria-pressed="false">Waveform table</button>
        <button type="button" class="button ghost small" data-bench-wave-export disabled>Export waveform CSV</button>
      </div>

      <div class="bench-plot-controls" data-bench-plot-controls hidden>
        <span data-plot-readout></span>
        <div data-plot-row-controls role="group" aria-label="Plot data">
          <label for="bench-plot-cursor">Plot row</label>
          <input type="range" id="bench-plot-cursor" min="0" max="0" value="0" disabled />
          <span data-plot-value></span>
          <button type="button" class="button ghost small" data-plot-action="freeze" data-plot-freeze aria-pressed="false">Freeze plot</button>
          <button type="button" class="button ghost small" data-plot-action="table" data-plot-table aria-controls="bench-plot-numerical" aria-pressed="false">Plot table</button>
          <button type="button" class="button ghost small" data-plot-action="export" data-plot-export>Export plot CSV</button>
        </div>
        <div role="group" aria-label="Plot zoom" data-plot-zoom-controls>
          <button type="button" class="button ghost small" data-plot-action="zoom-in">Zoom in</button>
          <button type="button" class="button ghost small" data-plot-action="zoom-out">Zoom out</button>
          <button type="button" class="button ghost small" data-plot-action="zoom-reset">Reset zoom</button>
          <output aria-label="Zoom factor" data-plot-zoom>1×</output>
        </div>
      </div>

      <div id="dsp-charts" phx-hook="DspCharts" phx-update="ignore" class="chart-grid" data-telemetry-mode="overview">
        <div id="bench-plot-numerical" class="bench-wave-numerical" tabindex="0" role="region" aria-label="Plot data table" hidden>
          <table>
            <caption>Plot data</caption>
            <thead><tr><th scope="col">Row</th><th scope="col">X</th><th scope="col">Y</th></tr></thead>
            <tbody></tbody>
          </table>
        </div>
        <figure class="chart-card" data-chart="constellation">
          <figcaption><span>Constellation</span><span class="chart-badge" data-chart-badge="constellation">QPSK</span></figcaption>
          <div id="chart-constellation" class="chart"></div>
        </figure>
        <figure class="chart-card" data-chart="waveform">
          <figcaption><span>Waveform</span><span class="chart-badge" data-chart-badge="waveform">time</span></figcaption>
          <div id="chart-waveform" class="chart"></div>
          <div id="bench-wave-numerical" class="bench-wave-numerical" tabindex="0" role="region" aria-label="Waveform data" hidden>
            <table>
              <caption>I samples · renderer amplitude</caption>
              <thead><tr><th scope="col">Sample</th><th scope="col">Displayed I</th><th scope="col">Pinned I</th></tr></thead>
              <tbody></tbody>
            </table>
          </div>
        </figure>
        <figure class="chart-card" data-chart="spectrum">
          <figcaption><span>Spectrum</span><button type="button" class="button ghost small" data-waterfall-toggle aria-pressed="false">Waterfall</button><span class="chart-badge" data-chart-badge="spectrum">dB</span></figcaption>
          <div id="chart-spectrum" class="chart"></div><canvas id="chart-spectrum-waterfall" class="waterfall-canvas" hidden aria-label="Real-time RF spectrogram waterfall"></canvas>
        </figure>
        <figure class="chart-card" data-chart="ber">
          <figcaption><span>BER history</span><span class="chart-badge" data-chart-badge="ber">BER</span></figcaption>
          <div id="chart-ber" class="chart"></div>
        </figure>
        <figure class="chart-card chart-card-wide" data-chart="pdp">
          <figcaption><span>Power delay profile (CIR)</span><span class="chart-badge" data-chart-badge="pdp">CIR</span></figcaption>
          <div id="chart-pdp" class="chart"></div>
        </figure>
        <figure class="chart-card" data-chart="hf">
          <figcaption><span>Channel Freq Response |H(f)|</span><span class="chart-badge" data-chart-badge="hf">Bc —</span></figcaption>
          <div id="chart-hf" class="chart"></div>
        </figure>
      </div>

      <div id="walk-test" class="walk-test" phx-update="ignore"><div class="walk-test-controls"><button type="button" class="button ghost small" data-walk-action="toggle" aria-pressed="false">Walk-Test</button><button type="button" class="button ghost small" data-walk-action="clear">Clear</button><button type="button" class="button ghost small" data-walk-action="export" disabled>CSV</button><button type="button" class="button ghost small" data-walk-action="export-json" disabled title="Export recorded walk-test samples as JSON">JSON</button><span class="walk-metric-toggle" role="group" aria-label="Walk-test metric"><button type="button" class="button ghost small is-active" data-walk-metric="rssi" aria-pressed="true">RSSI</button><button type="button" class="button ghost small" data-walk-metric="snr" aria-pressed="false">SNR</button><button type="button" class="button ghost small" data-walk-metric="sinr" aria-pressed="false">SINR</button></span></div><canvas class="walk-strip" width="240" height="28" aria-label="Walk-test RSSI sparkline"></canvas><span class="walk-test-hud" data-walk-hud>Ready · drag RX or run orbit</span></div>
    </section>
    """
  end

  attr(:bench, :boolean, default: false)
  attr(:allow_revert, :boolean, default: true)
  attr(:tick, :integer, default: 0)
  attr(:running, :boolean, required: true)
  attr(:frame_revision, :integer, default: nil)
  attr(:baseline, :any, default: nil)
  attr(:undo_stack, :list, required: true)
  attr(:scene_dirty, :boolean, required: true)
  slot(:actions)

  def transport_controls(assigns) do
    ~H"""
    <div id={@bench && "bench-transport"} class={["transport-controls", @bench && "bench-transport"]} role="group" aria-label="Simulation transport">
      <div class="button-row">
        <button class="button primary" phx-click="toggle">
          <%= if @running do %>
            <.pause_icon />Pause
          <% else %>
            <.play_icon />Play
          <% end %>
        </button>
        <button class="button" phx-click="step"><.step_icon />Step</button>
        <span :if={@bench} id="bench-clock" class="tick"><%= Timestep.readout(@tick) %></span>
        <button class="button ghost" phx-click="reset"><.reset_icon />Reset</button>
      </div>
      <div class="button-row-secondary">
        <button
          class="button ghost"
          phx-click="undo"
          disabled={@undo_stack == []}
          title="Undo the last edit (Ctrl/Cmd+Z)"
        >
          <.undo_icon />Undo
        </button>
        <button
          :if={@allow_revert}
          class="button ghost"
          phx-click="revert_to_saved"
          disabled={not @scene_dirty}
          title="Revert to baseline snapshot"
        >
          <.redo_icon />Revert
        </button>
        <button
          :if={!@baseline}
          class="button ghost"
          phx-click="pin_baseline"
          phx-value-frame_revision={@frame_revision}
        >
          Pin baseline
        </button>
        <button :if={@baseline} class="button ghost" phx-click="clear_baseline">Clear baseline</button>
      </div>
      <div :if={@bench} class="bench-transport-actions"><%= render_slot(@actions) %></div>
    </div>
    """
  end

  attr(:field_errors, :map, required: true)
  attr(:running, :boolean, required: true)
  attr(:show_transport, :boolean, default: true)
  attr(:noise_power, :float, required: true)
  attr(:noise_levels, :list, required: true)
  attr(:scenario, :string, required: true)
  attr(:scenarios, :list, required: true)
  attr(:sample_rate, :float, required: true)
  attr(:sample_rates, :list, required: true)
  attr(:carrier_freq_hz, :integer, default: 2_400_000_000)

  attr(:carrier_freqs, :list,
    default: [915_000_000, 2_400_000_000, 5_800_000_000, 28_000_000_000, 60_000_000_000]
  )

  attr(:bandwidth_hz, :float, default: 100_000_000.0)
  attr(:link_budget, :atom, required: true)
  attr(:link_budget_modes, :list, required: true)
  attr(:modulation, :atom, default: :qpsk)
  attr(:modulation_schemes, :list, default: [:bpsk, :qpsk, :qam16, :qam64])
  attr(:tx_gain_dbi, :float, required: true)
  attr(:rx_gain_dbi, :float, required: true)
  attr(:cable_loss_db, :float, required: true)
  attr(:noise_figure_db, :float, required: true)
  attr(:antenna_gain_range, :any, required: true)
  attr(:frame, :map, required: true)
  attr(:frame_revision, :integer, default: nil)
  attr(:baseline, :any, default: nil)
  attr(:undo_stack, :list, required: true)
  attr(:scene_dirty, :boolean, required: true)

  def controls_panel(assigns) do
    ~H"""
    <section class="panel controls">
      <div class="panel-head compact">
        <h2>Controls</h2>
        <span class="muted">0.1 s / tick</span>
      </div>

      <.transport_controls
        :if={@show_transport}
        running={@running}
        frame_revision={@frame_revision}
        baseline={@baseline}
        scene_dirty={@scene_dirty}
        undo_stack={@undo_stack}
      />

      <div class="control-group">
        <span class="control-label">Scenario</span>
        <div class="segmented wrap" role="group" aria-label="Scenario">
          <button
            :for={scenario <- @scenarios}
            class={["segment", @scenario == scenario.id && "is-active"]}
            phx-click="scenario"
            phx-value-id={scenario.id}
            title={scenario.description}
            aria-pressed={to_string(@scenario == scenario.id)}
          >
            <%= scenario.name %>
          </button>
        </div>
        <p class="scenario-cue muted"><%= scenario_cue(@scenario) %></p>
      </div>

      <details class="link-budget-panel" data-link-budget-panel open>
        <summary class="link-budget-summary"><span>Link Budget</span><button type="button" class="button ghost small link-budget-copy" data-action="copy-link-budget" title="Copy link budget table as Markdown">Copy</button></summary>
        <dl class="link-budget-grid" id="link-budget-grid" phx-update="ignore">
          <div><dt>TX power</dt><dd data-lb-tx>—</dd></div>
          <div><dt>Free-space (FSPL)</dt><dd data-lb-fspl>—</dd></div>
          <div><dt>Excess / wall loss</dt><dd data-lb-excess>—</dd></div>
          <div><dt>Observed RX block</dt><dd data-lb-rx>—</dd></div>
          <div><dt>Path power sum</dt><dd data-lb-path-power>—</dd></div>
          <div><dt>Expected clean signal</dt><dd data-lb-clean>—</dd></div>
          <div><dt>Noise floor</dt><dd data-lb-noise>—</dd></div>
          <div><dt>Estimated SNR</dt><dd data-lb-snr>—</dd></div>
          <div><dt>Auto selection SNR</dt><dd data-lb-selection>—</dd></div>
          <div><dt title="Expected power averages that many received samples, including time before a path arrives">Estimate window</dt><dd data-lb-window>—</dd></div>
          <div><dt>Required SNR</dt><dd data-lb-req>—</dd></div>
          <div><dt>Fade margin</dt><dd data-lb-margin>—</dd></div>
        </dl>
      </details>

      <details class="rf-disclosure">
        <summary>Advanced RF</summary>

      <div class="control-group">
        <span class="control-label">Noise</span>
        <div class="segmented" role="group" aria-label="Noise">
          <button
            :for={noise <- @noise_levels}
            class={["segment", @noise_power == noise.value && "is-active"]}
            phx-click="noise"
            phx-value-value={noise.value}
            aria-pressed={to_string(@noise_power == noise.value)}
            disabled={@link_budget == :absolute}
          >
            <%= noise.label %>
          </button>
        </div>
        <p :if={@link_budget == :absolute} class="muted">
          Absolute mode uses the thermal noise floor (NF/BW); switch link budget to Normalized or Physical to vary linear noise.
        </p>
      </div>

      <form class="control-group" onsubmit="return false;">
        <label class="control-label" for="sample-rate">Sample rate</label>
        <span class="select-wrap"><select id="sample-rate" name="value" phx-change="sample_rate">
          <option
            :for={rate <- sample_rate_options(@sample_rate, @sample_rates)}
            value={sample_rate_value(rate)}
            selected={@sample_rate == rate}
          >
            <%= sample_rate_label(rate) %>
          </option>
        </select></span>
        <.field_message field_errors={@field_errors} field="sample_rate" />
        <p class="muted sample-rate-note">
          48 kHz is flat for indoor multipath (T_s &gt;&gt; delay spread);
          10/100 MHz resolve taps into distinct samples. Higher rates shorten
          each block's time span and cost more NIF work per second.
        </p>
      </form>

      <form class="control-group" phx-change="set_carrier_freq" onsubmit="return false;">
        <label class="control-label" for="carrier-freq">Carrier band</label>
        <span class="select-wrap"><select id="carrier-freq" name="value">
          <option
            :for={hz <- @carrier_freqs}
            value={hz}
            selected={@carrier_freq_hz == hz}
          >
            <%= carrier_freq_label(hz) %>
          </option>
        </select></span>
        <.field_message field="carrier_freq_hz" field_errors={@field_errors} />
      </form>

      <form class="control-group" onsubmit="return false;">
        <label class="control-label" for="bandwidth-select">Channel bandwidth</label>
        <span class="select-wrap"><select id="bandwidth-select" name="value" phx-change="bandwidth_hz">
          <option
            :for={hz <- bandwidth_options(@bandwidth_hz)}
            value={bandwidth_value(hz)}
            selected={@bandwidth_hz == hz}
          >
            <%= bandwidth_label(hz) %>
          </option>
        </select></span>
        <.field_message field_errors={@field_errors} field="bandwidth_hz" />
      </form>

      <form class="control-group" phx-change="modulation" onsubmit="return false;">
        <label class="control-label" for="modulation-select">Modulation</label>
        <span class="select-wrap"><select id="modulation-select" name="value">
          <option
            :for={scheme <- @modulation_schemes}
            value={Atom.to_string(scheme)}
            selected={@modulation == scheme}
          >
            <%= modulation_label(scheme) %>
          </option>
        </select></span>
        <.field_message field_errors={@field_errors} field="modulation" />
      </form>

      <form class="control-group" onsubmit="return false;">
        <label class="control-label" for="link-budget">Link budget</label>
        <span class="select-wrap"><select id="link-budget" name="value" phx-change="link_budget">
          <option
            :for={mode <- @link_budget_modes}
            value={mode}
            selected={@link_budget == mode}
          >
            <%= link_budget_label(mode) %>
          </option>
        </select></span>
        <.field_message field_errors={@field_errors} field="link_budget" />
        <% health = link_health(@frame) %>
        <p class="muted link-budget-readout">
          TX <%= format_gain(@tx_gain_dbi) %> dBi · RX <%= format_gain(@rx_gain_dbi) %> dBi
          <%= if @frame.metrics.link_budget_mode == "absolute" do %>
            · Observed RX <%= format_db(health.rx_dbm) %> dBm · Noise <%= format_db(
              health.noise_dbm
            ) %> dBm · Est. SNR <%= format_db(health.snr_db) %> dB
          <% end %>
        </p>
        <dl class="link-budget-breakdown" data-link-budget-breakdown>
          <div><dt>TX Power</dt><dd><%= format_gain(@frame.metrics.tx_power_dbm) %> dBm</dd></div>
          <div><dt>Cable Loss</dt><dd><%= format_db(Map.get(@frame.metrics, :cable_loss_db)) %> dB</dd></div>
          <div><dt>TX Gain</dt><dd><%= format_gain(Map.get(@frame.metrics, :tx_gain_dbi)) %> dBi</dd></div>
          <div><dt>RX Gain</dt><dd><%= format_gain(Map.get(@frame.metrics, :rx_gain_dbi)) %> dBi</dd></div>
          <div><dt>FSPL</dt><dd><%= format_db(Map.get(@frame.metrics, :fspl_db)) %> dB</dd></div>
          <div><dt>Shadow Loss</dt><dd><%= format_db(Map.get(@frame.metrics, :shadow_loss_db)) %> dB</dd></div>
          <div><dt>Observed RX block</dt><dd><%= rx_power_value(@frame.metrics) %> <%= rx_power_unit(@frame.metrics.link_budget_mode) %></dd></div>
          <div :if={@frame.metrics.link_budget_mode == "absolute"}>
            <dt>Thermal noise floor</dt><dd><%= format_db(health.noise_dbm) %> dBm</dd>
          </div>
          <div><dt>Estimated SNR</dt><dd><%= format_db(health.snr_db) %> dB</dd></div>
          <div><dt>Shannon Capacity</dt><dd><%= format_capacity(health.capacity_mbps) %></dd></div>
          <div><dt>Link Margin</dt><dd><%= format_db(health.margin_db) %> dB</dd></div>
        </dl>
      </form>

      <div class="control-group antenna-gains">
        <span class="control-label">Antenna gains</span>
        <form class="slider-row" onsubmit="return false;">
          <label class="slider-label" for="tx-gain">TX</label>
          <input
            type="range"
            id="tx-gain"
            name="value"
            min={format_gain(elem(@antenna_gain_range, 0))}
            max={format_gain(elem(@antenna_gain_range, 1))}
            step="0.5"
            value={@tx_gain_dbi}
            disabled={@link_budget == :normalized}
            phx-change="set_tx_gain"
            phx-debounce="150"
          />
          <span class="slider-value"><%= format_gain(@tx_gain_dbi) %> dBi</span>
        </form>
        <.field_message field_errors={@field_errors} field="tx_gain_dbi" />
        <form class="slider-row" onsubmit="return false;">
          <label class="slider-label" for="rx-gain">RX</label>
          <input
            type="range"
            id="rx-gain"
            name="value"
            min={format_gain(elem(@antenna_gain_range, 0))}
            max={format_gain(elem(@antenna_gain_range, 1))}
            step="0.5"
            value={@rx_gain_dbi}
            disabled={@link_budget == :normalized}
            phx-change="set_rx_gain"
            phx-debounce="150"
          />
          <span class="slider-value"><%= format_gain(@rx_gain_dbi) %> dBi</span>
        </form>
        <.field_message field_errors={@field_errors} field="rx_gain_dbi" />
        <form class="slider-row" onsubmit="return false;">
          <label class="slider-label" for="cable-loss-slider">Cable loss</label>
          <input
            type="range"
            id="cable-loss-slider"
            name="value"
            min="0"
            max={max(15.0, @cable_loss_db)}
            step="0.5"
            value={@cable_loss_db}
            phx-change="cable_loss_db"
            phx-debounce="150"
          />
          <span class="slider-value"><%= format_db(@cable_loss_db) %> dB</span>
        </form>
        <.field_message field_errors={@field_errors} field="cable_loss_db" />
        <form class="slider-row" onsubmit="return false;">
          <label class="slider-label" for="noise-figure-slider">Noise Figure (NF)</label>
          <input
            type="range"
            id="noise-figure-slider"
            name="value"
            min="0"
            max="100"
            step="0.5"
            value={@noise_figure_db}
            disabled={@link_budget != :absolute}
            phx-change="noise_figure_db"
            aria-label="Receiver noise figure in dB"
          />
          <span class="slider-value"><%= format_db(@noise_figure_db) %> dB</span>
        </form>
        <span :if={@link_budget != :absolute} class="muted">Absolute mode only</span>
        <.field_message field_errors={@field_errors} field="noise_figure_db" />
        <p class="muted antenna-gain-note">
          Gains apply in physical and absolute modes (Friis Gt/Gr) and are
          disabled in normalized mode, where the path model uses unit gain
          at one metre (1/d).
        </p>
      </div>
      </details>
    </section>
    """
  end

  attr(:share_url, :string, required: true)
  attr(:config_text, :string, required: true)
  attr(:config_export_error, :string, required: true)
  attr(:config_input, :string, required: true)
  attr(:field_errors, :map, required: true)

  def config_panel(assigns) do
    ~H"""
    <section class="panel config-panel" aria-label="Share and import config">
      <details class="config-disclosure">
        <summary>Share / Import Config</summary>
        <p :if={@config_export_error} id="config-export-limit" role="status"><%= @config_export_error %></p>

        <div class="control-group">
          <label class="control-label" for="share-url">Share URL</label>
          <input
            type="text"
            id="share-url"
            value={@share_url}
            readonly
            aria-label="Share URL"
          />
          <button class="button ghost" type="button" phx-click="copy_share_url"
                  disabled={!!@config_export_error}>
            Copy share URL
          </button>
        </div>

        <div class="control-group">
          <label class="control-label" for="config-export">Config</label>
          <textarea id="config-export" readonly rows="11" aria-label="Exported config"><%= @config_text %></textarea>
          <button type="button" id="download-config-btn" class="button ghost" data-action="download-config"
                  disabled={!!@config_export_error}>Download .txt</button>
        </div>

        <form id="config-import-form" phx-submit="import_config" class="control-group">
          <label class="control-label" for="config-import">Import config</label>
          <textarea
            id="config-import"
            name="config"
            rows="11"
            placeholder="Paste a config (key=value lines)"
            aria-label="Import config"
          ><%= @config_input %></textarea>
          <.field_message field_errors={@field_errors} field="config" />
          <button type="button" id="load-config-btn" class="button ghost" data-action="load-config">Load .txt</button>
          <input type="file" id="config-file-input" accept=".txt,text/plain" hidden />
          <button class="button primary" type="submit">Import config</button>
        </form>
      </details>
    </section>
    """
  end

  attr(:panel, :map, required: true)
  attr(:materials, :list, required: true)
  attr(:field_errors, :map, required: true)

  def editing_panel(assigns) do
    ~H"""
    <section class="panel edit-panel" aria-label="Scene editing">
      <div class="panel-head compact">
        <h2>Editing</h2>
        <span class="muted"><%= @panel.wall_count %>/<%= @panel.max_walls %> walls</span>
      </div>

      <div class="control-group">
        <label class="control-label" for="tx-power">TX power</label>
        <form class="slider-row" onsubmit="return false;">
          <input
            type="range"
            id="tx-power"
            name="value"
            min="0"
            max="30"
            step="1"
            value={@panel.tx_power}
            phx-change="set_tx_power"
            phx-debounce="150"
          />
          <span class="slider-value"><%= @panel.tx_power %> dBm</span>
        </form>
        <.field_message field_errors={@field_errors} field="tx_power" />
      </div>

      <div class="control-group">
        <div class="wall-head">
          <span class="control-label">Nodes (<%= Map.get(@panel, :tx_count, 1) %>/<%= Map.get(@panel, :max_txs, 4) %> TX)</span>
          <button
            class="button ghost"
            type="button"
            phx-click="add_tx"
            disabled={Map.get(@panel, :tx_count, 1) >= Map.get(@panel, :max_txs, 4)}
            title="Add a wireless access point (TX)"
          >
            Add AP (TX)
          </button>
        </div>
        <span class="control-label">Node height (z)</span>
        <div class="node-z-grid">
          <div :for={node <- @panel.nodes}>
            <form class="field-row" phx-value-id={node.id} onsubmit="return false;">
              <label for={"node-z-#{node.id}"}><%= node.id %></label>
              <input
                type="number"
                id={"node-z-#{node.id}"}
                name="value"
                min="-5"
                max="5"
                step="0.1"
                value={format_z(node.z)}
                phx-change="set_node_z"
                phx-value-id={node.id}
                phx-debounce="300"
              />
              <span class="muted">m</span>
              <button type="button" class="btn-chip node-focus-btn" data-focus-node={node.id} aria-label={"Focus camera on #{String.upcase(to_string(node.type))} #{node.id}"} title={"Focus 3D camera on #{node.id}"}>Focus</button>
              <button
                :if={node.type in [:tx, "tx"]}
                class="button ghost small"
                type="button"
                phx-click="remove_tx"
                phx-value-id={node.id}
                disabled={Map.get(@panel, :tx_count, 1) <= 1}
                title={"Remove #{node.id}"}
              >
                Remove
              </button>
            </form>
            <.field_message field_errors={@field_errors} field={"node_z-#{node.id}"} />
          </div>
        </div>
      </div>

      <div class="control-group">
        <div class="wall-head">
          <span class="control-label">Walls</span>
          <button
            class="button ghost"
            phx-click="add_wall"
            disabled={@panel.wall_count >= @panel.max_walls}
            title="Add a short default wall near the scene center"
          >
            Add wall
          </button>
          <button
            class="button ghost"
            type="button"
            phx-click="clear_walls"
            disabled={@panel.wall_count == 0}
            title="Remove all walls"
          >
            Clear all
          </button>
        </div>

        <div class="wall-templates" role="group" aria-label="Floorplan templates">
          <span class="control-label">Templates</span>
          <button
            class="button ghost small"
            type="button"
            phx-click="apply_template"
            phx-value-template="room"
            data-template="room"
            title="Apply Room layout (drywall enclosure with doorway)"
          >
            Room
          </button>
          <button
            class="button ghost small"
            type="button"
            phx-click="apply_template"
            phx-value-template="corridor"
            data-template="corridor"
            title="Apply Corridor layout (concrete hallway, glass partition)"
          >
            Corridor
          </button>
          <button
            class="button ghost small"
            type="button"
            phx-click="apply_template"
            phx-value-template="office"
            data-template="office"
            title="Apply Office layout (concrete core, glass partitions)"
          >
            Office
          </button>
        </div>

        <p :if={@panel.walls == []} class="muted empty-note">
          No walls in this scene. Add one to edit its material and height.
        </p>

        <div :for={wall <- @panel.walls} class="wall-card" id={"wall-card-#{wall.id}"}>
          <div class="wall-card-head">
            <button type="button" class="wall-select-btn" data-select-wall={wall.id} aria-pressed="false" title="Highlight wall in 3D/2D"><%= wall.id %></button>
            <span
              :if={Map.has_key?(wall, :length_m) or Map.has_key?(wall, :transmission_loss_db)}
              class="wall-meta"
            >
              <%= format_z(Map.get(wall, :length_m)) %> m · <%= format_db(
                Map.get(wall, :transmission_loss_db)
              ) %> dB
            </span>
            <button
              class="button ghost small"
              phx-click="remove_wall"
              phx-value-id={wall.id}
              title={"Remove #{wall.id}"}
            >
              Remove
            </button>
          </div>

          <form class="field-row" phx-value-id={wall.id} onsubmit="return false;">
            <label for={"wall-material-#{wall.id}"}>Material</label>
            <span class="select-wrap"><select
              id={"wall-material-#{wall.id}"}
              name="value"
              phx-change="set_wall_material"
              phx-value-id={wall.id}
            >
              <option
                :for={material <- @materials}
                value={material.id}
                selected={to_string(material.id) == wall.material}
              >
                <%= material.name %>
              </option>
            </select></span>
          </form>
          <.field_message field_errors={@field_errors} field={"material-#{wall.id}"} />

          <form phx-value-id={wall.id} onsubmit="return false;">
            <label class="checkbox-row" for={"wall-auto-#{wall.id}"}>
              <input
                type="checkbox"
                id={"wall-auto-#{wall.id}"}
                name="auto"
                value="true"
                checked={wall.auto}
                phx-change="set_wall_auto"
                phx-value-id={wall.id}
              />
              Auto (use material)
            </label>
          </form>

          <form class="slider-row" phx-value-id={wall.id} onsubmit="return false;">
            <input
              type="range"
              id={"wall-att-#{wall.id}"}
              name="value"
              min="0"
              max="40"
              step="0.5"
              value={wall.display_attenuation}
              disabled={wall.auto}
              phx-change="set_wall_attenuation"
              phx-value-id={wall.id}
              phx-debounce="150"
              aria-label={"#{wall.id} attenuation override"}
            />
            <span class="slider-value">
              <%= if wall.auto,
                do: "auto · refl #{wall.material_reflection_db} dB",
                else: "refl #{wall.attenuation_db} dB" %>
            </span>
          </form>
          <.field_message field_errors={@field_errors} field={"wall_att-#{wall.id}"} />

          <form class="field-row" phx-value-id={wall.id} onsubmit="return false;">
            <label for={"wall-z-#{wall.id}"}>Height (z)</label>
            <input
              type="number"
              id={"wall-z-#{wall.id}"}
              name="value"
              min="-5"
              max="5"
              step="0.1"
              value={format_z(wall.z)}
              phx-change="set_wall_z"
              phx-value-id={wall.id}
              phx-debounce="300"
            />
            <span class="muted">m</span>
          </form>
          <.field_message field_errors={@field_errors} field={"wall_z-#{wall.id}"} />
        </div>
      </div>
      <div id="ray-inspector" class="ray-inspector-wrap" phx-update="ignore"><div class="panel-subhead"><span>Multipath Rays</span><span class="muted" data-ray-count>0 paths</span></div><div class="ap-serving-summary" data-ap-summary hidden></div><div class="ray-inspector"><table class="ray-table"><thead><tr><th>#</th><th>Kind</th><th>Delay</th><th>Power</th><th>Doppler</th></tr></thead><tbody data-ray-rows></tbody></table></div></div>
    </section>
    """
  end

  attr(:field_errors, :map, required: true)
  attr(:field, :string, required: true)

  # One field-level validation message (the same error channel as the banner,
  # narrowed to the field that rejected the input). Rendered with the existing
  # banner typography so no new style surface is needed.
  def field_message(assigns) do
    assigns = assign(assigns, :message, Map.get(assigns.field_errors, assigns.field))

    ~H"""
    <p :if={@message} class="field-message banner-error" role="alert" id={"#{@field}-error"}>
      <%= @message %>
    </p>
    """
  end

  def sample_rate_value(rate) when is_number(rate) do
    :erlang.float_to_binary(rate * 1.0, [:compact, decimals: 6])
  end

  # The presets, plus the live rate when it is not one of them (an out-of-range
  # edit is clamped to the range bound, which may fall between presets). The
  # select must be able to show the value the server actually holds.
  defp sample_rate_options(current, presets) do
    if current in presets, do: presets, else: [current | presets]
  end

  def bandwidth_value(hz) when is_number(hz) do
    f = hz * 1.0

    if f == Float.round(f),
      do: Integer.to_string(trunc(f)),
      else: :erlang.float_to_binary(f, [:compact, decimals: 6])
  end

  # Wi-Fi / 5G NR channel presets, plus the live bandwidth when it is not
  # one of them (e.g. loaded from a shared URL). The select must be able
  # to show the value the server actually holds.
  defp bandwidth_options(current) do
    presets = [
      20_000_000.0,
      40_000_000.0,
      80_000_000.0,
      100_000_000.0,
      160_000_000.0,
      400_000_000.0
    ]

    if current in presets, do: presets, else: [current | presets]
  end

  def scenario_name(id), do: Scenario.name(id)

  def scenario_description(id) do
    Enum.find_value(Scenario.list(), fn scenario ->
      if scenario.id == id, do: scenario.description
    end) || ""
  end

  def scenario_cue(id) do
    Enum.find_value(Scenario.list(), fn scenario ->
      if scenario.id == id, do: Map.get(scenario, :cue, "")
    end) || ""
  end

  attr(:delta, :any, required: true)
  attr(:polarity, :atom, required: true)
  attr(:format, :any, required: true)

  defp delta_badge(assigns) do
    {glyph, signed, klass} = delta_display(assigns.delta, assigns.polarity, assigns.format)
    assigns = assign(assigns, glyph: glyph, signed: signed, klass: klass)

    ~H"""
    <span class={["delta-badge", @klass]}><%= @glyph %> <%= @signed %></span>
    """
  end

  defp delta_display(delta, polarity, format_fun)
       when is_number(delta) and is_function(format_fun, 1) do
    cond do
      delta == 0 or delta == 0.0 ->
        {"·", format_fun.(0), "is-neutral"}

      delta > 0 ->
        klass = if polarity == :higher_better, do: "is-good", else: "is-bad"
        {"▲", format_fun.(delta), klass}

      true ->
        klass = if polarity == :higher_better, do: "is-bad", else: "is-good"
        {"▼", format_fun.(delta), klass}
    end
  end

  defp delta_display(_delta, _polarity, _format_fun), do: {"·", "—", "is-neutral"}

  defp format_ber_delta(delta) when is_number(delta) do
    sign = if delta > 0, do: "+", else: ""
    "#{sign}#{:erlang.float_to_binary(delta * 1.0, decimals: 4)}"
  end

  defp format_power_delta(nil), do: "— dB"

  defp format_power_delta(delta) when is_number(delta) do
    sign = if delta > 0, do: "+", else: ""
    "#{sign}#{:erlang.float_to_binary(delta * 1.0, decimals: 1)} dB"
  end

  defp format_count_delta(delta) when is_number(delta) do
    sign = if delta > 0, do: "+", else: ""
    "#{sign}#{delta}"
  end

  # RX-power delta in the tile's display unit: dB difference for the absolute /
  # physical modes (both log), signed linear difference otherwise. Prefers the
  # incoherent dBm aggregate when present, else the coherent sample power.
  defp rx_power_delta_db(metrics, baseline) do
    current =
      Map.get(metrics, :rx_power_dbm) ||
        Physics.sample_power_dbm(Map.get(metrics, :received_power))

    base =
      Map.get(baseline, :rx_power_dbm) ||
        Physics.sample_power_dbm(Map.get(baseline, :received_power))

    cond do
      is_number(current) and is_number(base) ->
        current - base

      is_number(Map.get(metrics, :received_power)) and
          is_number(Map.get(baseline, :received_power)) ->
        Map.get(metrics, :received_power) - Map.get(baseline, :received_power)

      true ->
        nil
    end
  end

  def view_footer("three_d"), do: "3D view · free orbit (WebGL2)"
  def view_footer(_mode), do: "Top-down view · XY projection"

  defp view_canvas_label("three_d"), do: "3D view of the simulated scene"
  defp view_canvas_label(_mode), do: "Top-down view of the simulated scene"

  defp format_float(value, decimals, _fallback) when is_number(value) do
    :erlang.float_to_binary(value * 1.0, decimals: decimals)
  end

  defp format_float(_value, _decimals, fallback), do: fallback

  defp format_z(value), do: format_float(value, 1, "0.0")

  defp format_ber(value), do: format_float(value, 4, "—")

  defp format_power(value), do: format_float(value, 4, "—")

  # The headline RX power is always the coherent, sample-derived
  # `received_power` (`Metrics.received_power/1` of the rendered block). In
  # absolute mode it is shown in the link budget's dBm calibration. The
  # incoherent per-path mW aggregate (`received_power_dbm`) and its SNR stay
  # in the metrics map for the JSON API and the one-chain spec, but the stat
  # row and its sub-line do not present them as a competing headline: coherent
  # multipath fading can separate the complex sample sum from the mW sum.
  defp rx_power_value(%{link_budget_mode: "absolute"} = metrics) do
    format_db(get_in(metrics, [:radio, :observed_block_power]))
  end

  defp rx_power_value(%{link_budget_mode: "physical"} = metrics) do
    format_db(linear_to_db(metrics.received_power))
  end

  defp rx_power_value(metrics), do: format_power(metrics.received_power)

  defp rx_power_unit("absolute"), do: "dBm"
  defp rx_power_unit("physical"), do: "dB"
  defp rx_power_unit(_mode), do: "linear"

  # The HUD and RF breakdown show the clean estimate divided by the modelled
  # noise, not the observed (signal + noise) block divided by the noise.
  defp link_health(%{metrics: metrics}) when is_map(metrics) do
    rx_dbm =
      if metrics.link_budget_mode == "absolute",
        do: get_in(metrics, [:radio, :observed_block_power])

    noise_dbm = Map.get(metrics, :noise_power_dbm)
    snr_db = get_in(metrics, [:radio, :estimated_snr_db])
    bandwidth_hz = Map.get(metrics, :bandwidth_hz)
    modulation_label = Map.get(metrics, :modulation_label, "QPSK")
    required_snr_db = Map.get(metrics, :required_snr_db, 10.0)

    margin_db = if is_number(snr_db), do: snr_db - required_snr_db

    capacity_mbps =
      if is_number(noise_dbm) and is_number(bandwidth_hz) and bandwidth_hz > 0 and
           is_number(snr_db) do
        bandwidth_hz / 1.0e6 * :math.log2(1.0 + :math.pow(10.0, snr_db / 10.0))
      end

    status =
      cond do
        is_nil(margin_db) -> "neutral"
        margin_db >= 10.0 -> "good"
        margin_db >= 0.0 -> "warn"
        true -> "bad"
      end

    %{
      rx_dbm: rx_dbm,
      noise_dbm: noise_dbm,
      snr_db: snr_db,
      margin_db: margin_db,
      capacity_mbps: capacity_mbps,
      modulation_label: modulation_label,
      required_snr_db: required_snr_db,
      status: status
    }
  end

  defp link_health(_frame) do
    %{
      rx_dbm: nil,
      noise_dbm: nil,
      snr_db: nil,
      margin_db: nil,
      capacity_mbps: nil,
      modulation_label: "QPSK",
      required_snr_db: 10.0,
      status: "neutral"
    }
  end

  defp format_capacity(nil), do: "— Mbps"

  defp format_capacity(value) when is_number(value) do
    "#{format_float(value, 2, "—")} Mbps"
  end

  defp link_budget_mode_label("normalized"), do: "Normalized"
  defp link_budget_mode_label("physical"), do: "Physical"
  defp link_budget_mode_label("absolute"), do: "Absolute"
  defp link_budget_mode_label(mode), do: to_string(mode)

  defp linear_to_db(value) when is_number(value) and value > 0, do: 10 * :math.log10(value)
  defp linear_to_db(_value), do: nil

  defp format_db(value), do: format_float(value, 2, "—")

  defp format_gain(value), do: format_float(value, 1, "—")

  defp format_scale(value) when is_number(value),
    do: :erlang.float_to_binary(value * 1.0, [:compact, decimals: 3])

  defp link_budget_label(:normalized), do: "Normalized (1/d)"
  defp link_budget_label(:physical), do: "Physical (Friis)"
  defp link_budget_label(:absolute), do: "Absolute (dBm + noise)"
  defp link_budget_label(mode), do: to_string(mode)

  defp sample_rate_label(48_000.0), do: "48 kHz (default)"
  defp sample_rate_label(10_000_000.0), do: "10 MHz (high rate)"
  defp sample_rate_label(100_000_000.0), do: "100 MHz (high rate)"
  defp sample_rate_label(rate), do: "#{format_scale(rate / 1000)} kHz (clamped)"

  defp carrier_freq_label(915_000_000), do: "915 MHz ISM"
  defp carrier_freq_label(2_400_000_000), do: "2.4 GHz Wi-Fi"
  defp carrier_freq_label(5_800_000_000), do: "5.8 GHz UNII"
  defp carrier_freq_label(28_000_000_000), do: "28 GHz mmWave"
  defp carrier_freq_label(60_000_000_000), do: "60 GHz V-Band"
  defp carrier_freq_label(hz), do: "#{Float.round(hz / 1.0e9, 2)} GHz"

  defp bandwidth_label(20_000_000.0), do: "20 MHz (Wi-Fi)"
  defp bandwidth_label(40_000_000.0), do: "40 MHz (Wi-Fi)"
  defp bandwidth_label(80_000_000.0), do: "80 MHz (Wi-Fi 6)"
  defp bandwidth_label(100_000_000.0), do: "100 MHz (default)"
  defp bandwidth_label(160_000_000.0), do: "160 MHz (Wi-Fi 6E)"
  defp bandwidth_label(400_000_000.0), do: "400 MHz (5G mmWave)"

  defp bandwidth_label(hz) when hz >= 1_000_000.0,
    do: "#{format_scale(hz / 1.0e6)} MHz (custom)"

  defp bandwidth_label(hz) when hz >= 1_000.0,
    do: "#{format_scale(hz / 1.0e3)} kHz (custom)"

  defp bandwidth_label(hz), do: "#{format_scale(hz)} Hz (custom)"

  defp modulation_label(scheme), do: Chronos.Modem.label(scheme)
end
