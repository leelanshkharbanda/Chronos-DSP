defmodule ChronosWeb.SimComponents do
  @moduledoc """
  Declarative function components and display formatters for `ChronosWeb.SimLive`.
  """
  use Phoenix.Component

  alias Chronos.Scenario
  alias Chronos.Timestep
  alias Phoenix.LiveView.JS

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
  attr(:snap_to_grid, :boolean, required: true)
  attr(:tick, :integer, required: true)

  def scene_stage(assigns) do
    ~H"""
    <section class="panel scene-panel">
      <div class="panel-head">
        <div>
          <h2>Scene</h2>
          <p><%= scenario_name(@scenario) %></p>
        </div>
        <div class="scene-head-meta">
          <div class="segmented view-toggle" role="group" aria-label="Canvas view">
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
            <button
              class={["segment", @view_mode == "isometric" && "is-active"]}
              phx-click="view_mode"
              phx-value-mode="isometric"
              aria-pressed={to_string(@view_mode == "isometric")}
              title="2:1 isometric view with painter's-algorithm depth sorting"
            >
              Isometric
            </button>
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
          </div>
          <span class="tick"><%= Timestep.readout(@tick) %></span>
        </div>
      </div>

      <div
        id="sim-canvas"
        class="scene-canvas"
        phx-hook="SimCanvas"
        phx-update="ignore"
        data-snap={@snap_to_grid}
        data-view={@view_mode}
      >
        <canvas aria-label={view_canvas_label(@view_mode)}></canvas>
      </div>

      <div
        id="sim-3d"
        class="scene-3d"
        phx-hook="ThreeScene"
        phx-update="ignore"
        data-view={@view_mode}
        hidden
      >
        <p class="scene-3d-hud" hidden></p>
        <p class="scene-3d-hint" aria-hidden="true">
          Drag to orbit · scroll to zoom · right-drag to pan
        </p>
        <p class="scene-3d-loading" role="status" hidden>Loading 3D...</p>
        <button type="button" class="scene-3d-reset" hidden>Reset view</button>
        <p class="scene-3d-note" role="status" hidden></p>
      </div>

      <div class="legend">
        <span><i class="swatch tx"></i>Transmitter</span>
        <span><i class="swatch rx"></i>Receiver</span>
        <span><i class="swatch los"></i>Line of sight</span>
        <span><i class="swatch reflection"></i>Reflection</span>
        <span><i class="swatch wall"></i>Wall</span>
      </div>
    </section>
    """
  end

  attr(:frame, :map, required: true)

  def stats_strip(assigns) do
    ~H"""
    <section class="stats" aria-label="Link metrics">
      <div class="stat">
        <span>Paths</span>
        <strong><%= @frame.metrics.path_count %></strong>
      </div>
      <div class="stat">
        <span>BER</span>
        <strong><%= format_ber(@frame.metrics.ber) %></strong>
        <span :if={@frame.metrics.link_budget_mode == "absolute"} class="muted">
          SNR <%= format_db(sample_snr_db(@frame.metrics)) %> dB · noise <%= format_db(
            Map.get(@frame.metrics, :noise_power_dbm)
          ) %> dBm
        </span>
      </div>
      <div class="stat">
        <span>RX power</span>
        <strong>
          <%= rx_power_value(@frame.metrics) %><span class="stat-unit"><%= rx_power_unit(
            @frame.metrics.link_budget_mode
          ) %></span>
        </strong>
      </div>
      <div class="stat">
        <span>Link budget</span>
        <span class="stat-chip"><%= link_budget_mode_label(
          @frame.metrics.link_budget_mode
        ) %></span>
      </div>
      <div class="stat">
        <span>FSPL</span>
        <strong><%= format_db(@frame.metrics.fspl_db) %><span class="stat-unit">dB</span></strong>
      </div>
      <div class="stat">
        <span>Scene</span>
        <strong><%= length(@frame.nodes) %>n / <%= length(@frame.walls) %>w</strong>
      </div>
    </section>
    """
  end

  def telemetry_panel(assigns) do
    ~H"""
    <section class="panel telemetry">
      <div class="panel-head compact">
        <h2>Telemetry</h2>
        <span class="muted">first receiver</span>
      </div>

      <div id="dsp-charts" phx-hook="DspCharts" phx-update="ignore" class="chart-grid">
        <figure class="chart-card">
          <figcaption>Constellation</figcaption>
          <div id="chart-constellation" class="chart"></div>
        </figure>
        <figure class="chart-card">
          <figcaption>Waveform</figcaption>
          <div id="chart-waveform" class="chart"></div>
        </figure>
        <figure class="chart-card">
          <figcaption>Spectrum</figcaption>
          <div id="chart-spectrum" class="chart"></div>
        </figure>
        <figure class="chart-card">
          <figcaption>BER history</figcaption>
          <div id="chart-ber" class="chart"></div>
        </figure>
        <figure class="chart-card chart-card-wide">
          <figcaption>Power delay profile (CIR)</figcaption>
          <div id="chart-pdp" class="chart"></div>
        </figure>
      </div>
    </section>
    """
  end

  attr(:field_errors, :map, required: true)
  attr(:running, :boolean, required: true)
  attr(:noise_power, :float, required: true)
  attr(:noise_levels, :list, required: true)
  attr(:scenario, :string, required: true)
  attr(:scenarios, :list, required: true)
  attr(:delay_scale, :float, required: true)
  attr(:delay_scale_range, :any, required: true)
  attr(:tdl_profile, :atom, required: true)
  attr(:tdl_rms_delay_spread_ns, :float, required: true)
  attr(:sample_rate, :float, required: true)
  attr(:sample_rates, :list, required: true)
  attr(:link_budget, :atom, required: true)
  attr(:link_budget_modes, :list, required: true)
  attr(:tx_gain_dbi, :float, required: true)
  attr(:rx_gain_dbi, :float, required: true)
  attr(:antenna_gain_range, :any, required: true)
  attr(:frame, :map, required: true)
  attr(:undo_stack, :list, required: true)
  attr(:scene_dirty, :boolean, required: true)
  attr(:snap_to_grid, :boolean, required: true)
  attr(:custom_world, :boolean, required: true)
  attr(:export_menu_open, :boolean, required: true)
  attr(:export_links, :list, required: true)

  def controls_panel(assigns) do
    ~H"""
    <section class="panel controls">
      <div class="panel-head compact">
        <h2>Controls</h2>
        <span class="muted">0.1 s / tick</span>
      </div>

      <div class="button-row">
        <button class="button primary" phx-click="toggle">
          <%= if @running do %>
            <.pause_icon />Pause
          <% else %>
            <.play_icon />Play
          <% end %>
        </button>
        <button class="button" phx-click="step"><.step_icon />Step</button>
        <button class="button ghost" phx-click="reset"><.reset_icon />Reset</button>
        <div
          class="export-control"
          phx-click-away={
            @export_menu_open &&
              (JS.push("close_export_menu") |> JS.focus(to: "#export-trigger"))
          }
        >
          <button
            id="export-trigger"
            class={["button ghost", @export_menu_open && "is-active"]}
            phx-click="toggle_export_menu"
            aria-expanded={to_string(@export_menu_open)}
            title="Export CSV from the built-in scenario"
          >
            Export CSV
          </button>
          <div
            :if={@export_menu_open}
            class="export-menu"
            phx-window-keydown={JS.push("close_export_menu") |> JS.focus(to: "#export-trigger")}
            phx-key="Escape"
          >
            <a :for={link <- @export_links} href={link.href} download={link.file}>
              <%= link.label %>
            </a>
            <p :if={@custom_world} class="export-note is-warning">
              This world has been edited — export reflects the built-in
              <%= scenario_name(@scenario) %> scenario, not your edits.
            </p>
            <p class="export-note">
              CSV re-simulates the scenario at 0.1 s/tick with the live seed,
              TX power and sample rate; noise is fixed by the export API (0.01).
            </p>
            <p :if={@scenario == "statistical_tdl"} class="export-note">
              Export uses the default delay scale (1.0); the delay-scale
              control is not an export parameter in this slice.
            </p>
          </div>
        </div>
        <button
          class="button ghost"
          phx-click="undo"
          disabled={@undo_stack == []}
          title="Undo the last edit (Ctrl/Cmd+Z)"
        >
          <.undo_icon />Undo
        </button>
        <button
          class="button ghost"
          phx-click="revert_to_saved"
          disabled={not @scene_dirty}
          title="Redo: restore the last saved/loaded snapshot"
        >
          <.redo_icon />Redo
        </button>
        <button
          class={["button ghost", @snap_to_grid && "is-active"]}
          phx-click="toggle_snap"
          aria-pressed={to_string(@snap_to_grid)}
          title="Snap canvas drags to the drawn grid"
        >
          Snap grid
        </button>
      </div>

      <div class="control-group">
        <span class="control-label">Noise</span>
        <div class="segmented" role="group" aria-label="Noise">
          <button
            :for={noise <- @noise_levels}
            class={["segment", @noise_power == noise.value && "is-active"]}
            phx-click="noise"
            phx-value-value={noise.value}
            aria-pressed={to_string(@noise_power == noise.value)}
          >
            <%= noise.label %>
          </button>
        </div>
      </div>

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
      </div>

      <div :if={@scenario == "statistical_tdl"} class="control-group tdl-controls">
        <label class="control-label" for="delay-scale">Delay scale</label>
        <form class="slider-row" onsubmit="return false;">
          <input
            type="number"
            id="delay-scale"
            name="value"
            min={format_scale(elem(@delay_scale_range, 0))}
            max={format_scale(elem(@delay_scale_range, 1))}
            step="0.1"
            value={format_scale(@delay_scale)}
            phx-change="delay_scale"
            phx-debounce="150"
          />
          <span class="slider-value">×<%= format_scale(@delay_scale) %></span>
        </form>
        <.field_message field_errors={@field_errors} field="delay_scale" />
        <p id="tdl-readout" class="muted tdl-readout">
          <%= tdl_profile_label(@tdl_profile) %> profile · rms delay spread <%= format_ns(
            @tdl_rms_delay_spread_ns * @delay_scale
          ) %> ns
        </p>
        <p class="muted tdl-note">Illustrative time scaling - not a calibration.</p>
      </div>

      <form class="control-group" onsubmit="return false;">
        <label class="control-label" for="sample-rate">Sample rate</label>
        <select id="sample-rate" name="value" phx-change="sample_rate">
          <option
            :for={rate <- sample_rate_options(@sample_rate, @sample_rates)}
            value={sample_rate_value(rate)}
            selected={@sample_rate == rate}
          >
            <%= sample_rate_label(rate) %>
          </option>
        </select>
        <.field_message field_errors={@field_errors} field="sample_rate" />
        <p class="muted sample-rate-note">
          48 kHz is flat for indoor multipath (T_s &gt;&gt; delay spread);
          10/100 MHz resolve taps into distinct samples. Higher rates shorten
          each block's time span and cost more NIF work per second.
        </p>
      </form>

      <form class="control-group" onsubmit="return false;">
        <label class="control-label" for="link-budget">Link budget</label>
        <select id="link-budget" name="value" phx-change="link_budget">
          <option
            :for={mode <- @link_budget_modes}
            value={mode}
            selected={@link_budget == mode}
          >
            <%= link_budget_label(mode) %>
          </option>
        </select>
        <.field_message field_errors={@field_errors} field="link_budget" />
        <p class="muted link-budget-readout">
          TX <%= format_gain(@tx_gain_dbi) %> dBi · RX <%= format_gain(@rx_gain_dbi) %> dBi
          <%= if @frame.metrics.link_budget_mode == "absolute" do %>
            · RX <%= format_db(sample_power_dbm(@frame.metrics.received_power)) %> dBm · Noise <%= format_db(
              Map.get(@frame.metrics, :noise_power_dbm)
            ) %> dBm · SNR <%= format_db(sample_snr_db(@frame.metrics)) %> dB
          <% end %>
        </p>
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
        <p class="muted antenna-gain-note">
          Gains apply in physical and absolute modes (Friis Gt/Gr) and are
          disabled in normalized mode, where the path model uses unit gain
          at one metre (1/d).
        </p>
      </div>
    </section>
    """
  end

  attr(:scenes, :list, required: true)
  attr(:max_scenes, :integer, required: true)
  attr(:scene_dirty, :boolean, required: true)
  attr(:scene_name_input, :string, required: true)
  attr(:scene_message, :any, default: nil)

  def scenes_panel(assigns) do
    ~H"""
    <section class="panel scenes-panel" aria-label="Saved scenes">
      <div class="panel-head compact">
        <h2>Scenes</h2>
        <span class="muted scene-count"><%= length(@scenes) %>/<%= @max_scenes %> scenes</span>
      </div>

      <span class={["scene-state", @scene_dirty && "is-dirty"]}>
        <span :if={@scene_dirty} class="dirty-dot" aria-hidden="true"></span>
        <%= if @scene_dirty,
          do: "Dirty — live world differs from the last snapshot",
          else: "Clean — matches the last saved/loaded snapshot" %>
      </span>

      <form id="scene-save" phx-submit="save_scene" class="scene-save-form">
        <input
          type="text"
          id="scene-name"
          name="name"
          value={@scene_name_input}
          phx-change="set_scene_name"
          phx-debounce="200"
          maxlength="64"
          placeholder="scene-name"
          aria-label="Scene name"
          autocomplete="off"
        />
        <button class="button primary" type="submit">Save scene</button>
      </form>

      <p
        :if={@scene_message}
        class={[
          "banner",
          @scene_message.kind == :error && "banner-error",
          @scene_message.kind == :info && "banner-info"
        ]}
        role={if @scene_message.kind == :error, do: "alert", else: "status"}
      >
        <%= @scene_message.text %>
      </p>

      <div class="control-group">
        <span class="control-label">Load a scene (replaces the current world)</span>
        <p :if={@scenes == []} class="muted empty-note">
          No saved scenes yet. Save the current world to create one.
        </p>
        <ul :if={@scenes != []} class="scene-list">
          <li :for={name <- @scenes} class="scene-row">
            <button
              class="button ghost scene-load"
              phx-click="load_scene"
              phx-value-name={name}
              title={"Load #{name} — replaces the current world"}
            >
              <%= name %>
            </button>
            <button
              class="button ghost small"
              phx-click="delete_scene"
              phx-value-name={name}
              aria-label={"Delete #{name}"}
              title={"Delete #{name}"}
            >
              Delete
            </button>
          </li>
        </ul>
      </div>

      <p class="muted eviction-note">
        Capped at <%= @max_scenes %> scenes; when full, the oldest scene (by
        modification time) is evicted first. Scenes are ephemeral — they
        vanish on redeploy.
      </p>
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
        <span class="control-label">Node height (z)</span>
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
          </form>
          <.field_message field_errors={@field_errors} field={"node_z-#{node.id}"} />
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
        </div>

        <p :if={@panel.walls == []} class="muted empty-note">
          No walls in this scene. Add one to edit its material and height.
        </p>

        <div :for={wall <- @panel.walls} class="wall-card" id={"wall-card-#{wall.id}"}>
          <div class="wall-card-head">
            <strong><%= wall.id %></strong>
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
            <select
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
            </select>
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
              <%= if wall.auto, do: "auto · #{wall.material_reflection_db} dB", else: "#{wall.attenuation_db} dB" %>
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

  def scenario_name(id), do: Scenario.name(id)

  def scenario_description(id) do
    Enum.find_value(Scenario.list(), fn scenario ->
      if scenario.id == id, do: scenario.description
    end) || ""
  end

  def view_footer("isometric"), do: "Isometric view · 2:1 projection"
  def view_footer("three_d"), do: "3D view · free orbit (WebGL2)"
  def view_footer(_mode), do: "Top-down view · XY projection"

  defp view_canvas_label("isometric"), do: "Isometric view of the simulated scene"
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
    format_db(sample_power_dbm(metrics.received_power))
  end

  defp rx_power_value(%{link_budget_mode: "physical"} = metrics) do
    format_db(linear_to_db(metrics.received_power))
  end

  defp rx_power_value(metrics), do: format_power(metrics.received_power)

  defp rx_power_unit("absolute"), do: "dBm"
  defp rx_power_unit("physical"), do: "dB"
  defp rx_power_unit(_mode), do: "linear"

  # Coherent sample power in dBm. The sample chain is calibrated to the link
  # budget's transmit reference: a unit-amplitude symbol is 10 dBm, so a mean
  # complex sample power P is 10 + 10 log10(P) dBm -- the same calibration
  # `Physics.path_power_dbm/2` applies per path. Returns nil for no signal so
  # the tile renders the same em dash as a missing readout.
  defp sample_power_dbm(power) when is_number(power) and power > 0,
    do: 10.0 + 10.0 * :math.log10(power)

  defp sample_power_dbm(_), do: nil

  # Coherent sample-derived SNR for the absolute sub-line: the coherent RX
  # power above minus the thermal noise the renderer injects (the same
  # `noise_power_dbm` source the A2 unification aligned the chain on). This is
  # the coherent counterpart of the incoherent aggregate `snr_db`; the tile
  # and the sub-line both bind to these sample-derived headline values, so the
  # two displays are literally the same number rather than two aggregates.
  defp sample_snr_db(metrics) do
    rx_dbm = sample_power_dbm(Map.get(metrics, :received_power))
    noise_dbm = Map.get(metrics, :noise_power_dbm)

    if is_number(rx_dbm) and is_number(noise_dbm), do: rx_dbm - noise_dbm, else: nil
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

  defp format_scale(_value), do: "1.0"

  defp format_ns(value), do: format_float(value, 1, "—")

  defp tdl_profile_label(profile) do
    profile
    |> to_string()
    |> String.split("_")
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp link_budget_label(:normalized), do: "Normalized (1/d)"
  defp link_budget_label(:physical), do: "Physical (Friis)"
  defp link_budget_label(:absolute), do: "Absolute (dBm + noise)"
  defp link_budget_label(mode), do: to_string(mode)

  defp sample_rate_label(48_000.0), do: "48 kHz (default)"
  defp sample_rate_label(10_000_000.0), do: "10 MHz (high rate)"
  defp sample_rate_label(100_000_000.0), do: "100 MHz (high rate)"
  defp sample_rate_label(rate), do: "#{format_scale(rate / 1000)} kHz (clamped)"
end
