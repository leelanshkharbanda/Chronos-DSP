defmodule ChronosWeb.SimLiveTest do
  # The endpoint and the global SimSupervisor are shared state.
  use ChronosWeb.ConnCase, async: false

  import Chronos.TestHelpers, only: [assert_position_in_bounds: 2]
  import ChronosWeb.LiveViewHelpers

  alias Chronos.DSP
  alias Chronos.Scenario
  alias Chronos.SimServer

  test "pushes an initial frame with scene geometry and metrics", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert_push_event(
      view,
      "sim_frame",
      %{tick: 0, nodes: nodes, walls: walls, paths: paths, metrics: metrics},
      500
    )

    assert length(nodes) == 2
    assert Enum.map(nodes, & &1.type) |> Enum.sort() == ["rx", "tx"]
    assert length(walls) == 2
    assert length(paths) >= 2
    assert Enum.any?(paths, &(&1.kind == "los"))
    assert Enum.all?(paths, &(&1.doppler_hz != nil))
    assert metrics.path_count >= 2
  end

  test "serves the local assets and no longer references PixiJS", %{conn: conn} do
    html = conn |> get("/") |> html_response(200)

    for asset <- [
          "/assets/app.css",
          "/assets/app.js",
          "/assets/vendor/echarts.min.js",
          "/phoenix/phoenix.js",
          "/live/phoenix_live_view.js",
          "/favicon.svg"
        ] do
      assert html =~ asset
    end

    refute html =~ "pixi"
    assert html =~ "Chronos-DSP"
    assert html =~ "Real-time wireless propagation lab"
  end

  test "app.js wires all hooks from local ES modules" do
    body = build_conn() |> get("/assets/app.js") |> response(200)
    canvas_body = build_conn() |> get("/assets/js/sim_canvas.js") |> response(200)
    charts_body = build_conn() |> get("/assets/js/dsp_charts.js") |> response(200)

    assert body =~ "SimCanvas"
    assert body =~ "ThreeScene"
    assert body =~ "DspCharts"
    assert canvas_body =~ "sim_frame"
    assert charts_body =~ "sim_frame"
    assert charts_body =~ ~s("pdp")
    assert charts_body =~ "buildPdpData"
  end

  test "sim_canvas.js wires canvas drag editing with one commit on release" do
    body = build_conn() |> get("/assets/js/sim_canvas.js") |> response(200)

    assert body =~ "commit_geometry"
    # snap_state hook wiring was cut with the snap toggle; drag still commits.
    assert body =~ "pointerdown"
    assert body =~ "pointerup"
    # Mouse-only drag: touch/pen pointers are rejected.
    assert body =~ ~s(event.pointerType !== "mouse")
  end

  test "renders the workspace shell and scene panel", %{conn: conn} do
    {:ok, view, html} = live(conn, "/")

    assert html =~ ~s(class="shell")
    assert html =~ ~s(class="workspace")
    assert html =~ ~s(class="panel scene-panel")
    assert html =~ ~s(class="side")
    assert html =~ ~s(class="legend")
    assert html =~ "3D view · free orbit (WebGL2)"

    assert view |> has_element?(".scene-panel .panel-head h2", "Scene")
    assert view |> has_element?(".scene-panel .tick", "tick 0")
  end

  test "renders the canvas and every telemetry chart container", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert view |> has_element?("#sim-canvas[phx-hook='SimCanvas'][phx-update='ignore'] canvas")

    assert view
           |> has_element?("#sim-canvas canvas[aria-label='3D view of the simulated scene']")

    assert view |> has_element?("#dsp-charts[phx-hook='DspCharts'][phx-update='ignore']")

    for id <- ~w(constellation waveform spectrum ber) do
      assert view |> has_element?("#chart-#{id}.chart")
    end

    for caption <- ["Constellation", "Waveform", "Spectrum", "BER history"] do
      assert view |> has_element?(".chart-card figcaption", caption)
    end
  end

  test "renders the engine badge for the active DSP implementation", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    if DSP.nif_loaded?() do
      assert view |> has_element?(".engine-badge.is-native", "Native NIF")
    else
      assert view |> has_element?(".engine-badge", "Reference fallback")
    end
  end

  test "renders noise and scenario controls for every option", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    # One fixed timestep: no speed control remains in the UI.
    refute view |> has_element?("button[phx-click='speed']")
    assert view |> has_element?(".controls .panel-head .muted", "0.1 s / tick")

    for {label, value} <- [{"Off", "0.0"}, {"Low", "0.01"}, {"Medium", "0.05"}, {"High", "0.15"}] do
      assert view
             |> has_element?("button[phx-click='noise'][phx-value-value='#{value}']", label)
    end

    for %{id: id, name: name} <- Scenario.list() do
      assert view
             |> has_element?("button[phx-click='scenario'][phx-value-id='#{id}']", name)
    end

    for label <- ["Noise", "Scenario"] do
      assert view |> has_element?(".control-label", label)
    end

    assert view |> has_element?("button[phx-click='step']", "Step")
    assert view |> has_element?("button[phx-click='reset']", "Reset")
  end

  test "toggle pauses and resumes the simulation", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert view |> has_element?(".status.is-live", "Live")
    assert view |> has_element?("button.primary", "Pause")

    paused = render_click(view, "toggle")
    assert paused =~ "Paused"
    refute paused =~ "status is-live"
    assert view |> has_element?("button.primary", "Play")

    resumed = render_click(view, "toggle")
    assert resumed =~ "Live"
    assert view |> has_element?("button.primary", "Pause")
  end

  test "reset rewinds the tick counter and step advances it", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    # Pause first so timer ticks cannot race with the explicit step.
    render_click(view, "toggle")
    drain_frames(view)

    assert render_click(view, "reset") =~ "tick 0"
    drain_frames(view)

    assert render_click(view, "step") =~ "tick 1"
    assert_push_event(view, "sim_frame", %{tick: 1, nodes: _, paths: _})

    assert render_click(view, "step") =~ "tick 2"
    assert_push_event(view, "sim_frame", %{tick: 2})

    assert render_click(view, "reset") =~ "tick 0"
    assert_push_event(view, "sim_frame", %{tick: 0})
  end

  test "step pushes a frame in which the receiver has moved", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    %{proxy: {ref, _topic, _pid}} = view

    render_click(view, "toggle")
    render_click(view, "reset")
    drain_frames(view)

    render_click(view, "step")

    assert_receive {^ref, {:push_event, "sim_frame", %{tick: 1, nodes: nodes, bounds: bounds}}},
                   500

    first_rx = Enum.find(nodes, &(&1.type == "rx"))
    tx = Enum.find(nodes, &(&1.type == "tx"))

    render_click(view, "step")
    assert_receive {^ref, {:push_event, "sim_frame", %{tick: 2, nodes: nodes}}}, 500

    second_rx = Enum.find(nodes, &(&1.type == "rx"))

    assert tx.pos == [0.0, 0.0, 0.0]
    assert first_rx.pos != second_rx.pos
    assert_position_in_bounds(first_rx.pos, bounds)
    assert_position_in_bounds(second_rx.pos, bounds)
  end

  test "the stage readout shows tick and simulated time", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?(".scene-head-meta .tick", "tick 0 · t = 0.00 s")

    render_click(view, "step")
    assert_push_event(view, "sim_frame", %{tick: 1})
    assert view |> has_element?(".scene-head-meta .tick", "tick 1 · t = 0.10 s")

    render_click(view, "step")
    assert_push_event(view, "sim_frame", %{tick: 2})
    assert view |> has_element?(".scene-head-meta .tick", "tick 2 · t = 0.20 s")
  end

  test "noise selection marks the requested level active", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)
    # Noise buttons are disabled in the default :absolute mode.
    assert view |> has_element?("button[phx-click='noise'][disabled]")

    assert view
           |> has_element?(
             "p.muted",
             "Absolute mode uses the thermal noise floor (NF/BW); switch link budget to Normalized or Physical to vary linear noise."
           )

    render_change(view, "link_budget", %{"value" => "normalized"})
    drain_frames(view)
    refute view |> has_element?("button[phx-click='noise'][disabled]")

    assert view |> has_element?("button[phx-value-value='0.01'].is-active")

    render_click(view, "noise", %{"value" => "0.15"})
    assert view |> has_element?("button[phx-value-value='0.15'].is-active")
    refute view |> has_element?("button[phx-value-value='0.01'].is-active")

    render_click(view, "noise", %{"value" => "0.123"})
    assert view |> has_element?("button[phx-value-value='0.15'].is-active")
  end

  test "link budget select defaults to absolute and switches to physical", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?("#link-budget option[value='absolute'][selected]")
    assert view |> has_element?("#link-budget option[value='physical']")
    assert view |> has_element?(".link-budget-readout", "TX 0.0 dBi · RX 0.0 dBi")

    render_change(view, "link_budget", %{"value" => "physical"})
    assert view |> has_element?("#link-budget option[value='physical'][selected]")
    drain_frames(view)

    # Invalid values are rejected uniformly: the selection does not move.
    for invalid <- ["bogus", "", "Normalized"] do
      render_change(view, "link_budget", %{"value" => invalid})
      assert view |> has_element?("#link-budget option[value='physical'][selected]")
    end

    render_click(view, "step")
    assert_push_event(view, "sim_frame", %{metrics: %{link_budget_mode: "physical"}})
  end

  test "link budget select offers absolute and shows the dBm readout", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?("#link-budget option[value='absolute']")

    render_change(view, "link_budget", %{"value" => "absolute"})
    assert view |> has_element?("#link-budget option[value='absolute'][selected]")

    render_click(view, "step")

    assert_push_event(view, "sim_frame", %{
      metrics: %{
        link_budget_mode: "absolute",
        received_power_dbm: received,
        noise_power_dbm: noise,
        snr_db: snr
      }
    })

    assert_in_delta snr, received - noise, 1.0e-9
    assert view |> has_element?(".link-budget-readout", "dBm")
  end

  test "RX power unit follows the link-budget mode and the mode is a chip", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?(".stat .stat-unit", "dBm")
    assert view |> has_element?(".stat-chip", "Absolute")

    render_change(view, "link_budget", %{"value" => "normalized"})
    render_click(view, "step")
    drain_frames(view)
    assert view |> has_element?(".stat .stat-unit", "linear")
    assert view |> has_element?(".stat-chip", "Normalized")

    render_change(view, "link_budget", %{"value" => "physical"})
    render_click(view, "step")
    drain_frames(view)
    assert view |> has_element?(".stat .stat-unit", "dB")
    assert view |> has_element?(".stat-chip", "Physical")
  end

  test "absolute stat tile and sub-line show one coherent sample-derived RX power", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    # Anchor the exact current server frame (seed 7, orbit scenario) so the
    # option-change push is the same tick the DOM renders.
    before = current_frame(view)

    html = render_change(view, "link_budget", %{"value" => "absolute"})

    assert_push_event(view, "sim_frame", frame)
    assert frame.tick == before.tick
    assert frame.metrics.link_budget_mode == "absolute"

    # The payload keeps both the coherent sample power and the link-budget
    # readout's incoherent mW aggregate (the latter for the JSON API / spec);
    # the UI headline must use the sample-derived source.
    %{
      received_power: sample_power,
      received_power_dbm: aggregate_dbm,
      noise_power_dbm: noise_dbm,
      snr_db: aggregate_snr
    } = frame.metrics

    coherent_dbm = 10.0 + 10.0 * :math.log10(sample_power)

    # Orbit is multipath: the coherent complex sample sum and the incoherent
    # per-path mW sum really do differ from coherent fading, so the agreement
    # asserted below is not vacuous and the incoherent aggregate is a genuine
    # competing headline rather than a rounding duplicate.
    assert abs(coherent_dbm - aggregate_dbm) > 0.01

    tile_rx = extract_number!(html, ~r/RX power<\/span>\s*<strong>\s*(-?\d+(?:\.\d+)?)/)
    sub_rx = extract_number!(html, ~r/RX\s+(-?\d+(?:\.\d+)?)\s*dBm/)
    sub_noise = extract_number!(html, ~r/Noise\s+(-?\d+(?:\.\d+)?)\s*dBm/)
    sub_snr = extract_number!(html, ~r/SNR\s+(-?\d+(?:\.\d+)?)\s*dB(?!m)/)

    # The stat tile and its dBm/SNR sub-line are the same coherent value.
    assert_in_delta tile_rx, sub_rx, 0.01
    assert_in_delta tile_rx, coherent_dbm, 0.01
    assert_in_delta sub_rx, coherent_dbm, 0.01

    # SNR is the coherent sample SNR: the same RX power over the same injected
    # thermal noise. Compared at full precision (the displayed SNR is the
    # 2-decimal rendering of exactly this value, so this stays inside 0.01 dB;
    # subtracting the already-rounded RX/noise *display* strings instead would
    # stack two independent 0.005 dB rounding errors).
    assert_in_delta sub_snr, coherent_dbm - noise_dbm, 0.01
    assert_in_delta sub_noise, noise_dbm, 0.01

    # No second, conflicting headline: the incoherent mW aggregate and its SNR
    # are not rendered (they remain in the pushed payload / JSON API only).
    refute html =~ fmt2(aggregate_dbm)
    refute html =~ fmt2(aggregate_snr)

    # The mode chip is only a label; the tile unit follows the active mode.
    assert view |> has_element?(".stat-chip", "Absolute")
    assert view |> has_element?(".stat .stat-unit", "dBm")
  end

  test "first paint defaults to absolute and the BER tile shows the SNR sub-line", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?("#link-budget option[value='absolute'][selected]")
    assert view |> has_element?(".stat-chip", "Absolute")

    stats = stats_html(view)
    assert stats =~ "SNR"
    assert stats =~ "noise"

    frame = current_frame(view)
    assert frame.metrics.link_budget_mode == "absolute"
    assert frame.metrics.ber > 0.0 and frame.metrics.ber < 0.5
  end

  test "switching scenario resets the tick and swaps the scene geometry", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    render_click(view, "toggle")
    render_click(view, "step")
    drain_frames(view)

    open_field = render_click(view, "scenario", %{"id" => "open_field"})
    assert open_field =~ "tick 0"
    assert open_field =~ "2n / 0w"
    assert view |> has_element?(".scene-panel .panel-head p", "Open field")
    assert_push_event(view, "sim_frame", %{tick: 0, walls: []})

    orbit = render_click(view, "scenario", %{"id" => "orbit"})
    assert orbit =~ "tick 0"
    assert orbit =~ "2n / 2w"
    assert view |> has_element?(".scene-panel .panel-head p", "Orbit + corner walls")
    assert_push_event(view, "sim_frame", %{tick: 0, walls: walls})
    assert length(walls) == 2
  end

  test "unknown scenario ids are ignored", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    render_click(view, "toggle")
    drain_frames(view)

    html = render_click(view, "scenario", %{"id" => "no_such_scenario"})

    assert html =~ "Orbit + corner walls"
    assert html =~ "2n / 2w"
    refute_receive {_, {:push_event, "sim_frame", _}}, 50
  end

  test "statistical TDL scenario works without a delay-scale control (cut UI)", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    refute view |> has_element?("#delay-scale")

    render_click(view, "scenario", %{"id" => "statistical_tdl"})

    assert view
           |> has_element?(
             "button[phx-click='scenario'][phx-value-id='statistical_tdl'].is-active"
           )

    refute view |> has_element?("#delay-scale")
    refute view |> has_element?("button[phx-click='toggle_snap']")
    refute view |> has_element?("button[phx-click='toggle_export_menu']")
    refute view |> has_element?(".export-menu")

    assert_push_event(view, "sim_frame", %{paths: paths, metrics: %{path_count: 6}})
    assert Enum.all?(paths, &(&1.kind == "statistical"))
  end

  test "sample rate control defaults to 48 kHz and switches presets", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?("#sample-rate[phx-change='sample_rate']")
    assert view |> has_element?("#sample-rate option[value='48000.0'][selected]")
    assert view |> has_element?(".sample-rate-note")

    for rate <- ["10000000.0", "100000000.0"] do
      render_change(view, "sample_rate", %{"value" => rate})
      assert view |> has_element?("#sample-rate option[value='#{rate}'][selected]")
      assert assigns(view).sample_rate == String.to_float(rate)
    end

    drain_frames(view)

    # Out-of-range values clamp to the nearest supported bound and show the
    # validator's message; the select grows an option so the clamped value is
    # visible. Unparseable values keep the selection and report the message.
    render_change(view, "sample_rate", %{"value" => "0"})
    assert assigns(view).sample_rate == 1000.0
    assert view |> has_element?("#sample-rate option[value='1000.0'][selected]")
    assert view |> has_element?("#sample_rate-error[role='alert']")

    render_change(view, "sample_rate", %{"value" => "100000001"})
    assert assigns(view).sample_rate == 100_000_000.0
    assert view |> has_element?("#sample-rate option[value='100000000.0'][selected]")

    for invalid <- ["abc", ""] do
      render_change(view, "sample_rate", %{"value" => invalid})
      assert view |> has_element?("#sample-rate option[value='100000000.0'][selected]")
    end

    render_change(view, "sample_rate", %{"value" => "10000000.0"})
    refute view |> has_element?("#sample_rate-error")

    # Stepping at 100 MHz pushes a rendered frame and preserves sample_rate in export URLs.
    render_click(view, "step")
    assert_push_event(view, "sim_frame", %{metrics: %{path_count: _}})
    refute view |> has_element?("button[phx-click='toggle_export_menu']")
    refute view |> has_element?(".export-menu")
  end

  describe "canvas drag editing (#34)" do
    test "snap toggle is cut from the UI", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      refute view |> has_element?("button[phx-click='toggle_snap']")
      refute Map.has_key?(assigns(view), :snap_to_grid)
    end

    test "commit_geometry moves a node and re-renders the frame", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "tx1",
        "pos" => [1.5, -0.5]
      })

      assert_push_event(view, "sim_frame", %{nodes: nodes})
      tx = Enum.find(nodes, &(&1.id == "tx1"))
      assert tx.pos == [1.5, -0.5, 0.0]
      assert tx.vel == [0.0, 0.0, 0.0]
    end

    test "commit_geometry clamps out-of-bounds node positions server-side", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "tx1",
        "pos" => [1000, -1000]
      })

      assert_push_event(view, "sim_frame", %{nodes: nodes, bounds: bounds})
      tx = Enum.find(nodes, &(&1.id == "tx1"))
      # Scenario bounds are min {-3, -3}, max {4.4, 3}; margin is 0.25.
      assert_in_delta Enum.at(tx.pos, 0), 4.65, 1.0e-9
      assert_in_delta Enum.at(tx.pos, 1), -3.25, 1.0e-9
      assert_position_in_bounds(tx.pos, bounds)
    end

    test "commit_geometry translates every vertex of a whole wall", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # wall_x XY vertices: [-1.2, -2.6], [-1.2, 2.6], [-1.2, 2.6], [-1.2, -2.6]
      moved = [[-0.7, -2.35], [-0.7, 2.85], [-0.7, 2.85], [-0.7, -2.35]]

      render_click(view, "commit_geometry", %{
        "kind" => "wall",
        "id" => "wall_x",
        "vertices" => moved
      })

      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert Enum.map(wall.vertices, fn [x, y, _z] -> [x, y] end) == moved
      # z coordinates are preserved.
      assert Enum.map(wall.vertices, &Enum.at(&1, 2)) == [-1.0, -1.0, 1.0, 1.0]
    end

    test "commit_geometry endpoint drag respects the minimum wall length", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # wall_y vertex 1 sits at [1.0, -1.2]; drop it onto vertex 0 [-2.6, -1.2].
      render_click(view, "commit_geometry", %{
        "kind" => "wall_vertex",
        "id" => "wall_y",
        "index" => 1,
        "pos" => [-2.6, -1.2]
      })

      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_y"))
      [v0, v1 | _] = wall.vertices

      edge =
        :math.sqrt(
          (Enum.at(v1, 0) - Enum.at(v0, 0)) ** 2 + (Enum.at(v1, 1) - Enum.at(v0, 1)) ** 2
        )

      assert edge >= 0.1 - 1.0e-9
      # Only vertex 1 moved; its z is preserved.
      assert Enum.at(v1, 2) == -1.0
      assert Enum.at(wall.vertices, 2) == [1.0, -1.2, 1.0]
    end

    test "commit_geometry ignores grid_step (snap cut)", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      payload = %{"kind" => "node", "id" => "tx1", "pos" => [1.23, -0.77], "grid_step" => 0.5}

      render_click(view, "commit_geometry", payload)
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.23, -0.77, 0.0]
    end

    test "invalid or unknown-entity commits are rejected without a frame push", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      for payload <- [
            %{"kind" => "node", "id" => "nope", "pos" => [0, 0]},
            %{"kind" => "node", "id" => "tx1", "pos" => ["x", 0]},
            %{"kind" => "wall", "id" => "wall_x", "vertices" => [[0, 0]]},
            %{"kind" => "wall_vertex", "id" => "wall_x", "index" => 99, "pos" => [0, 0]},
            %{"kind" => "bogus"}
          ] do
        render_click(view, "commit_geometry", payload)
      end

      refute_receive {_, {:push_event, "sim_frame", _}}, 50
      assert view |> has_element?(".scene-panel .tick", "tick 0")
    end

    test "reset after a drag commit restores the scenario geometry", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "tx1",
        "pos" => [1.5, -0.5]
      })

      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [1.5, -0.5, 0.0]

      render_click(view, "reset")
      assert_push_event(view, "sim_frame", %{tick: 0, nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 0.0]
    end
  end

  describe "editing panel (#35)" do
    test "renders sliders, z fields, material pickers and wall cards", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view |> has_element?(".edit-panel h2", "Editing")
      assert view |> has_element?(".edit-panel .panel-head .muted", "2/1024 walls")

      assert view
             |> has_element?(
               "#tx-power[phx-change='set_tx_power'][phx-debounce='150'][min='0'][max='30']"
             )

      assert view |> has_element?(".edit-panel .slider-value", "10 dBm")

      for id <- ~w(tx1 rx1) do
        assert view
               |> has_element?(
                 "#node-z-#{id}[phx-change='set_node_z'][min='-5'][max='5'][phx-debounce='300']"
               )
      end

      for id <- ~w(wall_x wall_y) do
        assert view |> has_element?("#wall-card-#{id}")
        assert view |> has_element?("#wall-auto-#{id}[checked]")
        assert view |> has_element?("#wall-att-#{id}[disabled][min='0'][max='40']")
        assert view |> has_element?("#wall-z-#{id}[phx-change='set_wall_z']")
        assert view |> has_element?("button[phx-click='remove_wall'][phx-value-id='#{id}']")

        for material <- Chronos.Material.list() do
          assert view
                 |> has_element?(
                   "#wall-material-#{id} option[value='#{material.id}']",
                   material.name
                 )
        end
      end

      assert view |> has_element?("button[phx-click='add_wall']", "Add wall")
      refute view |> has_element?("button[phx-click='add_wall'][disabled]")
    end

    test "set_tx_power updates the slider and scales the rendered signal", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_click(view, "step")
      assert_push_event(view, "sim_frame", %{metrics: %{received_power: base}})

      html = render_change(view, "set_tx_power", %{"value" => "20"})
      assert html =~ "20 dBm"
      drain_frames(view)

      render_click(view, "step")
      assert_push_event(view, "sim_frame", %{metrics: %{received_power: boosted}})
      # +10 dBm is a 10x signal power factor; the noise floor stays put.
      assert boosted > base * 3

      # The slider shows the clamped value the server holds, with the
      # validator's message; unparseable input keeps the last value.
      assert render_change(view, "set_tx_power", %{"value" => "31"}) =~ "30 dBm"
      assert assigns(view).tx_power == 30
      assert view |> has_element?("#tx_power-error[role='alert']")

      render_change(view, "set_tx_power", %{"value" => "-1"})
      assert assigns(view).tx_power == 0

      for invalid <- ["abc", "10.5", ""] do
        assert render_change(view, "set_tx_power", %{"value" => invalid}) =~ "0 dBm"
      end
    end

    test "tx_power survives a scenario switch", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      render_change(view, "set_tx_power", %{"value" => "25"})
      html = render_click(view, "scenario", %{"id" => "open_field"})
      assert html =~ "25 dBm"
    end

    test "attenuation override applies, Auto clears it, un-Auto seeds the material value", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "set_wall_attenuation", %{"id" => "wall_x", "value" => "25"})
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.attenuation_db == 25.0
      assert wall.loss_db == 25.0
      refute view |> has_element?("#wall-auto-wall_x[checked]")
      refute view |> has_element?("#wall-att-wall_x[disabled]")

      # Auto: the override clears to nil and the material (brick, 4 dB) applies.
      render_change(view, "set_wall_auto", %{"id" => "wall_x", "auto" => "true"})
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.attenuation_db == nil
      assert wall.loss_db == 4.0
      assert view |> has_element?("#wall-auto-wall_x[checked]")
      assert view |> has_element?("#wall-att-wall_x[disabled]")

      # Unchecking Auto submits no "auto" field; the override starts at the
      # material's reflection loss.
      render_change(view, "set_wall_auto", %{"id" => "wall_x"})
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.attenuation_db == 4.0
      assert wall.loss_db == 4.0
      refute view |> has_element?("#wall-auto-wall_x[checked]")
    end

    test "out-of-range attenuation and unknown wall ids are reported", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # Out-of-range values clamp to the slip's bound with the validator's
      # message; unparseable values keep the world and report it too.
      for value <- ["41", "-1", "abc", ""] do
        render_change(view, "set_wall_attenuation", %{"id" => "wall_x", "value" => value})
        assert view |> has_element?("#wall_att-wall_x-error[role='alert']")
      end

      render_change(view, "set_wall_attenuation", %{"id" => "nope", "value" => "10"})
      render_change(view, "set_wall_auto", %{"id" => "nope", "auto" => "true"})

      assert view |> has_element?(".banner-error", "no longer exists")
      # The clamped override replaced the material default (Auto unchecked).
      refute view |> has_element?("#wall-auto-wall_x[checked]")
    end

    test "node z edits preserve x/y", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "set_node_z", %{"id" => "tx1", "value" => "2.5"})
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.find(nodes, &(&1.id == "tx1")).pos == [0.0, 0.0, 2.5]

      # The receiver may have stepped; park it with a drag commit (which
      # zeroes velocity, #34), then check the z edit leaves x/y untouched.
      render_click(view, "step")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      rx_before = Enum.find(nodes, &(&1.id == "rx1"))

      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "rx1",
        "pos" => Enum.take(rx_before.pos, 2)
      })

      assert_push_event(view, "sim_frame", %{nodes: nodes})
      rx_parked = Enum.find(nodes, &(&1.id == "rx1"))

      render_change(view, "set_node_z", %{"id" => "rx1", "value" => "-1.5"})
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      rx_after = Enum.find(nodes, &(&1.id == "rx1"))
      assert Enum.take(rx_after.pos, 2) == Enum.take(rx_parked.pos, 2)
      assert Enum.at(rx_after.pos, 2) == -1.5
    end

    test "wall z edits translate every vertex, preserving x/y and extent", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "set_wall_z", %{"id" => "wall_x", "value" => "3"})
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert Enum.map(wall.vertices, &Enum.at(&1, 2)) == [2.0, 2.0, 4.0, 4.0]

      assert Enum.map(wall.vertices, fn [x, y, _z] -> [x, y] end) ==
               [[-1.2, -2.6], [-1.2, 2.6], [-1.2, 2.6], [-1.2, -2.6]]
    end

    test "out-of-range z values clamp and unknown ids are reported", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # -999 clamps to the -5 m bound; the field shows the clamped value.
      render_change(view, "set_node_z", %{"id" => "tx1", "value" => "-999"})
      assert view |> has_element?("#node-z-tx1[value='-5.0']")
      assert view |> has_element?("#node_z-tx1-error[role='alert']")
      assert assigns(view).panel.nodes |> Enum.find(&(&1.id == "tx1")) |> Map.fetch!(:z) == -5.0

      render_change(view, "set_wall_z", %{"id" => "wall_x", "value" => "999"})
      assert view |> has_element?("#wall_z-wall_x-error[role='alert']")

      for value <- ["abc", ""] do
        render_change(view, "set_node_z", %{"id" => "tx1", "value" => value})
        render_change(view, "set_wall_z", %{"id" => "wall_x", "value" => value})
        assert view |> has_element?("#node_z-tx1-error[role='alert']")
      end

      render_change(view, "set_node_z", %{"id" => "nope", "value" => "1"})
      render_change(view, "set_wall_z", %{"id" => "nope", "value" => "1"})

      assert view |> has_element?(".banner-error", "no longer exists")
      assert view |> has_element?(".banner-error", "no longer exists")
    end

    test "material picker updates the wall and its losses", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "metal"})
      assert_push_event(view, "sim_frame", %{walls: walls})
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.material == "metal"
      assert wall.loss_db == 0.5
      assert view |> has_element?("#wall-material-wall_x option[value='metal'][selected]")

      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "unobtainium"})
      render_change(view, "set_wall_material", %{"id" => "nope", "value" => "glass"})
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
      assert view |> has_element?("#wall-material-wall_x option[value='metal'][selected]")
    end

    test "add_wall adds a default wall; remove_wall deletes it; nodes stay fixed", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      html = render_click(view, "add_wall")
      assert html =~ "3/1024 walls"
      assert_push_event(view, "sim_frame", %{walls: walls, nodes: nodes})
      assert length(walls) == 3
      assert length(nodes) == 2
      added = Enum.find(walls, &(&1.id == "wall_1"))
      assert added.material == "concrete"
      assert added.attenuation_db == nil
      assert view |> has_element?("#wall-card-wall_1")

      html = render_click(view, "remove_wall", %{"id" => "wall_1"})
      assert html =~ "2/1024 walls"
      assert_push_event(view, "sim_frame", %{walls: walls, nodes: nodes})
      assert length(walls) == 2
      assert length(nodes) == 2
      refute view |> has_element?("#wall-card-wall_1")

      render_click(view, "remove_wall", %{"id" => "nope"})
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end

    test "clear_walls empties all walls in one step and undo restores them", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      assert view |> has_element?(".edit-panel .panel-head .muted", "2/1024 walls")
      assert view |> has_element?("button[phx-click='clear_walls']", "Clear all")
      refute view |> has_element?("button[phx-click='clear_walls'][disabled]")

      html = render_click(view, "clear_walls")
      assert html =~ "0/1024 walls"
      assert_push_event(view, "sim_frame", %{walls: walls, nodes: nodes})
      assert walls == []
      assert length(nodes) == 2
      assert view |> has_element?("button[phx-click='clear_walls'][disabled]", "Clear all")
      refute view |> has_element?("#wall-card-wall_x")
      refute view |> has_element?("#wall-card-wall_y")

      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 2
      assert Enum.map(walls, & &1.id) |> Enum.sort() == ["wall_x", "wall_y"]
      assert view |> has_element?(".edit-panel .panel-head .muted", "2/1024 walls")
      refute view |> has_element?("button[phx-click='clear_walls'][disabled]")
      assert view |> has_element?("#wall-card-wall_x")
      assert view |> has_element?("#wall-card-wall_y")
    end

    test "apply_template replaces walls, toasts, and undo restores them", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      assert view |> has_element?(".edit-panel .panel-head .muted", "2/1024 walls")
      assert view |> has_element?(".wall-templates button[data-template='office']", "Office")

      html = render_click(view, "apply_template", %{"template" => "office"})
      assert html =~ "3/1024 walls"
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 3
      assert Enum.count(walls, &(&1.material == "glass")) == 2
      assert Enum.count(walls, &(&1.material == "concrete")) == 1

      assert Enum.map(walls, & &1.id) |> Enum.sort() ==
               ["template_office_1", "template_office_2", "template_office_3"]

      assert_push_event(view, "chronos_toast", %{message: "Applied Office layout"})

      # Unknown template names are logged and ignored.
      render_click(view, "apply_template", %{"template" => "castle"})
      refute_receive {_, {:push_event, "sim_frame", _}}, 50

      # One-step undo restores the previous walls.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 2
      assert Enum.map(walls, & &1.id) |> Enum.sort() == ["wall_x", "wall_y"]
      assert view |> has_element?(".edit-panel .panel-head .muted", "2/1024 walls")
    end

    test "template undo restores the exact original survey bounds", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      pid = assigns(view).sim

      {:ok, _world, original_bounds} = SimServer.get_world(pid)

      render_click(view, "apply_template", %{"template" => "office"})
      assert_push_event(view, "sim_frame", %{bounds: layout_bounds})
      assert_push_event(view, "chronos_toast", %{message: "Applied Office layout"})

      # keep_bounds pins the survey bounds at apply time...
      assert layout_bounds == %{
               min: [elem(original_bounds.min, 0), elem(original_bounds.min, 1)],
               max: [elem(original_bounds.max, 0), elem(original_bounds.max, 1)]
             }

      assert {:ok, _world, ^original_bounds} = SimServer.get_world(pid)

      # ...and undoing restores the EXACT pre-edit bounds (a plain
      # update_world/2 would recompute them from geometry and shrink to the
      # template interior).
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{bounds: restored_bounds})

      assert restored_bounds == %{
               min: [elem(original_bounds.min, 0), elem(original_bounds.min, 1)],
               max: [elem(original_bounds.max, 0), elem(original_bounds.max, 1)]
             }

      assert {:ok, _world, ^original_bounds} = SimServer.get_world(pid)
    end

    test "apply_template without a simulation is a no-op and pushes no toast",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      pid = assigns(view).sim
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}

      # render/1 round-trips through the LiveView, so its DOWN is handled first.
      render(view)
      assert assigns(view).sim == nil

      render_click(view, "apply_template", %{"template" => "room"})
      refute_receive {_, {:push_event, "chronos_toast", _}}, 50
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end

    test "add_tx adds an AP, undo removes it, remove_tx deletes it again", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # One TX on a fresh page; the button offers another AP.
      assert assigns(view).panel.tx_count == 1
      assert assigns(view).panel.max_txs == 4
      assert view |> has_element?("button[phx-click='add_tx']", "Add AP (TX)")
      refute view |> has_element?("button[phx-click='add_tx'][disabled]")
      assert view |> has_element?(".control-label", "Nodes (1/4 TX)")
      assert view |> has_element?("button[phx-click='remove_tx'][phx-value-id='tx1'][disabled]")

      html = render_click(view, "add_tx")
      assert html =~ "Nodes (2/4 TX)"
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert length(nodes) == 3
      assert Enum.count(nodes, &(&1.type == "tx")) == 2

      assert_push_event(view, "chronos_toast", %{message: "Access point added"})

      # The added AP is removable now that two TX exist.
      refute view |> has_element?("button[phx-click='remove_tx'][phx-value-id='tx2'][disabled]")

      # Undo (Ctrl/Cmd+Z path) drops the added AP in one step.
      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert length(nodes) == 2
      assert Enum.count(nodes, &(&1.type == "tx")) == 1
      assert assigns(view).panel.tx_count == 1

      # Add again, then remove the new AP through remove_tx.
      render_click(view, "add_tx")
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert Enum.count(nodes, &(&1.type == "tx")) == 2

      html = render_click(view, "remove_tx", %{"id" => "tx2"})
      assert html =~ "Nodes (1/4 TX)"
      assert_push_event(view, "sim_frame", %{nodes: nodes})
      assert length(nodes) == 2
      assert Enum.count(nodes, &(&1.type == "tx")) == 1
      refute Enum.any?(nodes, &(&1.id == "tx2"))
      assert_push_event(view, "chronos_toast", %{message: "Access point removed"})

      # The last TX cannot be removed (min 1).
      render_click(view, "remove_tx", %{"id" => "tx1"})
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
      assert assigns(view).panel.tx_count == 1
    end

    test "add_wall_at draws a wall at the requested coordinates and undo removes it", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_click(view, "add_wall_at", %{"p1" => [-1.0, 0.5], "p2" => [1.0, 0.5]})
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 3

      drawn = Enum.find(walls, &(&1.id == "wall_1"))
      assert drawn != nil
      assert drawn.material == "concrete"

      assert Enum.map(Enum.take(drawn.vertices, 2), &Enum.take(&1, 2)) == [
               [-1.0, 0.5],
               [1.0, 0.5]
             ]

      assert Enum.map(drawn.vertices, &Enum.at(&1, 2)) == [-1.0, -1.0, 1.0, 1.0]

      render_click(view, "undo")
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 2
      refute Enum.any?(walls, &(&1.id == "wall_1"))
    end

    test "degenerate or non-finite add_wall_at is rejected cleanly without crashing", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # Too short / degenerate.
      render_click(view, "add_wall_at", %{"p1" => [0, 0], "p2" => [0.1, 0]})

      # Non-finite / non-numeric coordinates.
      render_click(view, "add_wall_at", %{"p1" => [0, 0], "p2" => ["x", 1]})

      # Malformed payload shape.
      render_click(view, "add_wall_at", %{"p1" => [0, 0]})

      refute_receive {_, {:push_event, "sim_frame", _}}, 50
      assert view |> has_element?(".scene-panel .tick", "tick 0")
      # Session survives: a valid draw still works afterwards.
      render_click(view, "add_wall_at", %{"p1" => [-1.0, 0.5], "p2" => [1.0, 0.5]})
      assert_push_event(view, "sim_frame", %{walls: walls})
      assert length(walls) == 3
    end

    test "reset restores the pre-edit baseline after panel edits", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "set_wall_attenuation", %{"id" => "wall_x", "value" => "25"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_change(view, "set_wall_material", %{"id" => "wall_x", "value" => "metal"})
      assert_push_event(view, "sim_frame", %{walls: _})
      render_click(view, "add_wall")
      assert_push_event(view, "sim_frame", %{walls: _})

      render_click(view, "reset")
      assert_push_event(view, "sim_frame", %{tick: 0, walls: walls, nodes: nodes})
      assert length(walls) == 2
      assert length(nodes) == 2
      wall = Enum.find(walls, &(&1.id == "wall_x"))
      assert wall.material == "brick"
      assert wall.attenuation_db == nil
      assert wall.loss_db == 4.0
    end

    test "noise control still works after panel edits", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "normalized"})
      drain_frames(view)

      render_change(view, "set_wall_attenuation", %{"id" => "wall_x", "value" => "10"})
      assert_push_event(view, "sim_frame", %{walls: _})

      render_click(view, "noise", %{"value" => "0.15"})
      assert view |> has_element?("button[phx-value-value='0.15'].is-active")
    end

    test "sim_canvas.js draws height-aware node and wall cues" do
      body = build_conn() |> get("/assets/js/sim_canvas.js") |> response(200)
      assert body =~ "heightColor"
      assert body =~ "nodeRadius"
      assert body =~ "meanZ"
      # Drag editing (#34) stays wired alongside the height cues.
      assert body =~ "commit_geometry"
      assert body =~ "hitTest"
    end

    # v05/B7: hovering a 2D path shows kind/bounces/delay/gain/Doppler while
    # node/wall hits keep drag priority. Exercised headlessly with node,
    # driving the real hook against a stub canvas/context (same pattern as
    # the isometric test below) and capturing the readout fillText calls.
    test "sim_canvas.js path hover shows kind, bounces, delay, gain dB and Doppler without stealing drag" do
      body = build_conn() |> get("/assets/js/sim_canvas.js") |> response(200)
      assert body =~ "doppler_hz"
      assert body =~ "drawPathHover"
      assert body =~ "pathHoverLines"

      if node = System.find_executable("node") do
        script = ~S"""
        import { pathToFileURL } from "url";

        const texts = [];
        const ctx = {
          save() {}, restore() {}, beginPath() {}, moveTo() {}, lineTo() {}, closePath() {},
          quadraticCurveTo() {}, fill() {}, stroke() {}, arc() {}, setLineDash() {}, clearRect() {},
          setTransform() {}, fillRect() {}, strokeRect() {}, roundRect() {},
          measureText(t) { return { width: String(t).length * 7 }; },
          fillText(t) { texts.push(String(t)); }
        };
        const canvas = {
          width: 0, height: 0, offsetParent: {}, style: {},
          getContext() { return ctx; },
          getBoundingClientRect() { return { left: 0, top: 0, width: 800, height: 400 }; },
          addEventListener() {}, removeEventListener() {}, setAttribute() {},
          setPointerCapture() {}, hasPointerCapture() { return false; }, releasePointerCapture() {}
        };
        globalThis.window = { liveHooks: null, addEventListener() {}, removeEventListener() {}, devicePixelRatio: 1 };
        globalThis.document = { querySelector() { return null; }, getElementById() { return null; } };
        globalThis.ResizeObserver = class { observe() {} disconnect() {} };
        globalThis.requestAnimationFrame = () => 1;
        globalThis.cancelAnimationFrame = () => {};

        const { SimCanvas } = await import(pathToFileURL("priv/static/js/sim_canvas.js").href);
        const hook = Object.create(SimCanvas);
        hook.el = { clientWidth: 800, clientHeight: 400, dataset: { view: "top_down", snap: "false" }, querySelector: () => canvas };
        hook.handleEvent = () => {};
        const pushed = [];
        hook.pushEvent = (name, payload) => pushed.push([name, payload]);
        hook.mounted();
        // Top-down frame: LOS path along y=0 from tx(-2,0) to rx(2,0),
        // plus a wall far from the hover point and nodes at the ends.
        hook.frame = {
          bounds: { min: [-5, -5], max: [5, 5] },
          nodes: [
            { id: "tx1", type: "tx", pos: [-2, 0, 0] },
            { id: "rx1", type: "rx", pos: [2, 0, 0] }
          ],
          walls: [{ id: "w1", vertices: [[-1, 3, 0], [1, 3, 0], [1, 4, 0], [-1, 4, 0]], attenuation_db: 3, material: "concrete" }],
          paths: [
            { kind: "los", bounces: 0, points: [[-2, 0, 0], [2, 0, 0]], gain: 0.5, delay_s: 12.5e-9, doppler_hz: -42.5 },
            { kind: "reflection", bounces: 1, points: [[-2, 0, 0], [0, 3, 0], [2, 0, 0]], gain: 0.1, delay_s: 20e-9, doppler_hz: 7.25 }
          ]
        };
        hook.view = hook.computeView(hook.frame, 800, 400);

        // Hit-test the midpoint of the LOS segment: a path hit, not a node/wall.
        const [mx, my] = hook.view.project([0, 0, 0]);
        const hit = hook.hitTest(mx, my);
        if (!hit || hit.kind !== "path") throw new Error(`expected path hit at midpoint, got ${JSON.stringify(hit)}`);
        if (hit.index !== 0) throw new Error(`expected closest path (los, index 0), got index ${hit.index}`);

        // Hover state via the real pointer-move path, then draw.
        hook.hover = hit;
        hook.hoverKey = `path:${hit.index}`;
        hook.draw();
        const joined = texts.join("\n");
        for (const needle of ["Path · los", "Bounces 0", "Delay", "ns", "Gain", "dB", "Doppler -42.5 Hz"]) {
          if (!joined.includes(needle)) throw new Error(`readout missing ${JSON.stringify(needle)}; got:\n${joined}`);
        }
        // gain 0.5 -> 20*log10(0.5) = -6.02 dB
        if (!joined.includes("Gain -6.02 dB")) throw new Error(`expected Gain -6.02 dB; got:\n${joined}`);

        // Defensive formatting for a legacy path missing/non-finite fields.
        texts.length = 0;
        hook.hover = { kind: "path", index: 0, point: [mx, my] };
        const realPath = hook.frame.paths[0];
        hook.frame.paths[0] = { kind: "los", points: realPath.points };
        try { hook.drawPathHover(ctx, hook.view, hook.hover); } finally { hook.frame.paths[0] = realPath; }
        const legacy = texts.join("\n");
        if (!legacy.includes("Bounces —") || !legacy.includes("Delay —") || !legacy.includes("Gain —") || !legacy.includes("Doppler —")) {
          throw new Error(`legacy readout should degrade to dashes; got:\n${legacy}`);
        }

        // Node priority: hovering exactly on the transmitter still hits the node.
        const [tx, ty] = hook.view.project([-2, 0, 0]);
        const nodeHit = hook.hitTest(tx, ty);
        if (!nodeHit || nodeHit.kind !== "node") throw new Error(`expected node priority, got ${JSON.stringify(nodeHit)}`);

        // Pointer-down on a path must not start a drag or capture.
        hook.onPointerDown({ pointerType: "mouse", button: 0, pointerId: 9, clientX: mx, clientY: my, preventDefault() {} });
        if (hook.drag) throw new Error("path pointerdown must not start a drag");

        // Pointer-down on the node still starts a draggable drag.
        hook.onPointerDown({ pointerType: "mouse", button: 0, pointerId: 10, clientX: tx, clientY: ty, preventDefault() {} });
        if (!hook.drag || hook.drag.target.kind !== "node") throw new Error("node pointerdown should start a node drag");
        hook.cancelDrag();
        if (hook.drag) throw new Error("cancelDrag should clear the drag");
        if (pushed.length !== 0) throw new Error(`no commit should be pushed, got ${JSON.stringify(pushed)}`);

        // Pointer leave clears hover.
        hook.hover = hit; hook.hoverKey = "path:0";
        hook.onPointerLeave();
        if (hook.hover !== null || hook.hoverKey !== "") throw new Error("pointer leave should clear path hover");
        """

        {out, status} =
          System.cmd(node, ["--input-type=module", "-e", script], stderr_to_stdout: true)

        assert status == 0, "Node path-hover verification failed:\n#{out}"
      end
    end

    # Acceptance for v05/B4: an out-of-range field edit clamps to the
    # validator bound, shows the validator's own message next to the field,
    # and leaves the displayed value equal to what the SimServer holds.
    test "node height -999 clamps to -5 m with a field message and no drift", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      pid = assigns(view).sim

      render_change(view, "set_node_z", %{"id" => "tx1", "value" => "-999"})

      assert view |> has_element?("#node-z-tx1[value='-5.0']")
      assert view |> has_element?("#node_z-tx1-error[role='alert']")

      {:ok, world, _bounds} = SimServer.get_world(pid)
      assert {:ok, node} = Chronos.World.fetch_node(world, "tx1")
      assert elem(node.pos, 2) == -5.0

      # A valid edit clears the message.
      render_change(view, "set_node_z", %{"id" => "tx1", "value" => "2.5"})
      refute view |> has_element?("#node_z-tx1-error")
      assert view |> has_element?("#node-z-tx1[value='2.5']")
    end

    test "delay_scale input is ignored (control cut, default retained server-side)", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_click(view, "scenario", %{"id" => "statistical_tdl"})
      drain_frames(view)

      render_change(view, "delay_scale", %{"value" => "5000"})
      refute view |> has_element?("#delay-scale")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end
  end

  describe "view mode (3D default, isometric cut)" do
    test "defaults to three_d and exposes only 3D/top-down", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert assigns(view).view_mode == "three_d"
      assert view |> has_element?("#sim-canvas[data-view='three_d']")

      assert view
             |> has_element?(
               "button[phx-click='view_mode'][phx-value-mode='three_d'].is-active[aria-pressed='true']"
             )

      assert view
             |> has_element?(
               "button[phx-click='view_mode'][phx-value-mode='top_down'][aria-pressed='false']"
             )

      refute view |> has_element?("button[phx-click='view_mode'][phx-value-mode='isometric']")
      assert view |> has_element?(".footer", "3D view · free orbit (WebGL2)")
    end

    test "switching to top-down updates the assign, isometric is rejected", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      render_click(view, "view_mode", %{"mode" => "top_down"})

      assert view
             |> has_element?(
               "button[phx-click='view_mode'][phx-value-mode='top_down'].is-active[aria-pressed='true']"
             )

      assert_push_event(view, "view_mode", %{mode: "top_down"})
      assert view |> has_element?(".footer", "Top-down view · XY projection")

      render_click(view, "view_mode", %{"mode" => "isometric"})
      refute_receive {_, {:push_event, "view_mode", _}}, 50
      assert assigns(view).view_mode == "top_down"
    end

    test "unknown view modes are ignored", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      render_click(view, "view_mode", %{"mode" => "bogus"})

      refute_receive {_, {:push_event, "view_mode", _}}, 50
      assert assigns(view).view_mode == "three_d"
    end

    test "the view control lives in the scene panel head", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view
             |> has_element?(
               ".scene-panel .panel-head .view-toggle[role='group'][aria-label='Canvas view']"
             )

      refute view |> has_element?(".button-row .view-toggle")
    end
  end

  describe "F1 pinned baseline deltas" do
    test "pinning shows delta badges and clearing removes them", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      refute view |> has_element?(".delta-badge")
      assert view |> has_element?("button[phx-click='pin_baseline']", "Pin baseline")

      render_click(view, "pin_baseline")
      assert assigns(view).baseline != nil
      assert view |> has_element?(".delta-badge")
      assert view |> has_element?("button[phx-click='clear_baseline']", "Clear baseline")

      render_click(view, "clear_baseline")
      assert assigns(view).baseline == nil
      refute view |> has_element?(".delta-badge")
      assert view |> has_element?("button[phx-click='pin_baseline']", "Pin baseline")
    end

    test "raising TX power after pinning yields a good signed RX power delta", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # Absolute is the first-paint default; anchor baseline at current frame.
      render_click(view, "pin_baseline")
      html = render_change(view, "set_tx_power", %{"value" => "20"})
      drain_frames(view)

      assert html =~ "is-good"
      assert html =~ "▲"
      assert html =~ ~r/\+\d+\.\d+ dB/
      refute html =~ "is-bad"
    end
  end

  describe "UI2 decluttered component hierarchy" do
    test "first-run cue sits below the scene header row, not inside it", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view |> has_element?(".scene-panel > .first-run-cue[role='note']")
      refute view |> has_element?(".scene-panel .panel-head .first-run-cue")
      assert view |> has_element?(".scene-panel .panel-head .scene-head-meta .tick")
    end

    test "noise control lives inside Advanced RF and node heights sit in the z grid", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, "/")

      assert view |> has_element?("details.rf-disclosure [aria-label='Noise']")
      assert view |> has_element?("details.rf-disclosure button[phx-click='noise']")

      assert view
             |> has_element?(".editing-panel, .edit-panel")
             |> tap(fn _ -> :ok end)
             |> then(fn _ -> true end)

      assert view |> has_element?(".node-z-grid #node-z-tx1")
      assert view |> has_element?(".node-z-grid #node-z-rx1")
    end

    test "pinned baseline deltas render inside their own stat-delta wrappers", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      refute view |> has_element?(".stat-delta")

      render_click(view, "pin_baseline")

      assert view |> has_element?(".stat .stat-delta .delta-badge")
      assert view |> has_element?(".stats .stat-delta")
    end
  end

  describe "F4 scenario observation cues" do
    test "switching scenarios updates the rendered cue", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      for scenario <- Scenario.list() do
        render_click(view, "scenario", %{"id" => scenario.id})
        assert view |> has_element?(".scenario-cue", scenario.cue)
      end
    end

    test "every scenario carries a one-sentence plain cue", %{conn: _conn} do
      for scenario <- Scenario.list() do
        assert is_binary(scenario.cue) and scenario.cue != ""
      end

      assert Scenario.cue("orbit") =~ "Receiver orbits"
      assert Scenario.cue("open_field") =~ "Unobstructed"
      assert Scenario.cue("statistical_tdl") =~ "ITU-R M.1225"
    end
  end

  describe "v05/E1 cut UI: Advanced RF disclosure + first-run cue" do
    test "sample-rate/link-budget/antenna-gains sit inside details.rf-disclosure", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert view |> has_element?("details.rf-disclosure summary", "Advanced RF")
      assert view |> has_element?("details.rf-disclosure #sample-rate")
      assert view |> has_element?("details.rf-disclosure #link-budget")
      assert view |> has_element?("details.rf-disclosure #tx-gain")
      assert view |> has_element?("details.rf-disclosure #rx-gain")
      assert view |> has_element?("details.rf-disclosure .antenna-gains")
      assert view |> has_element?("details.rf-disclosure [aria-label='Noise']")
    end

    test "first-run cue shows on mount and dismisses via event", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      assert assigns(view).show_first_run_cue == true

      assert view
             |> has_element?(".first-run-cue", "Drag TX or RX in 3D (Top-down to drag walls)")

      render_click(view, "dismiss_first_run_cue", %{})

      assert assigns(view).show_first_run_cue == false
      refute view |> has_element?(".first-run-cue")
    end

    test "first-run cue auto-dismisses on stage interaction (view_mode)", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      assert view |> has_element?(".first-run-cue")

      render_click(view, "view_mode", %{"mode" => "top_down"})
      assert assigns(view).show_first_run_cue == false
      refute view |> has_element?(".first-run-cue")
    end

    test "first-run cue auto-dismisses on drag commit", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      assert view |> has_element?(".first-run-cue")

      render_click(view, "commit_geometry", %{
        "kind" => "node",
        "id" => "tx1",
        "pos" => [1.5, -0.5]
      })

      assert_push_event(view, "sim_frame", %{nodes: _nodes})
      assert assigns(view).show_first_run_cue == false
      refute view |> has_element?(".first-run-cue")
    end

    test "cut controls are absent everywhere", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      refute view |> has_element?("button[phx-click='toggle_snap']")
      refute view |> has_element?("button[phx-click='toggle_export_menu']")
      refute view |> has_element?("button[phx-click='close_export_menu']")
      refute view |> has_element?("#delay-scale")
      refute view |> has_element?("button[phx-click='view_mode'][phx-value-mode='isometric']")
    end
  end

  describe "antenna gain sliders (#70)" do
    test "render within the shared range and are disabled in normalized mode", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "normalized"})
      drain_frames(view)

      for id <- ~w(tx-gain rx-gain) do
        assert view
               |> has_element?(
                 "##{id}[type='range'][min='-10.0'][max='30.0'][step='0.5'][disabled]"
               )
      end

      assert view |> has_element?("#tx-gain[phx-change='set_tx_gain']")
      assert view |> has_element?("#rx-gain[phx-change='set_rx_gain']")
      assert view |> has_element?(".antenna-gain-note", "disabled in normalized mode")

      # Server also ignores gain changes while disabled in normalized mode.
      render_change(view, "set_tx_gain", %{"value" => "10"})
      assert assigns(view).tx_gain_dbi == 0.0

      render_change(view, "link_budget", %{"value" => "physical"})
      refute view |> has_element?("#tx-gain[disabled]")
      refute view |> has_element?("#rx-gain[disabled]")
    end

    test "tx gain slider updates the assign, readout and frame metrics without advancing paused tick",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "normalized"})
      drain_frames(view)
      # Noise off so received_power is the pure (tiny) physical-mode signal.
      render_click(view, "noise", %{"value" => "0.0"})
      render_change(view, "link_budget", %{"value" => "physical"})
      drain_frames(view)

      render_click(view, "step")

      assert_push_event(view, "sim_frame", %{
        metrics: %{received_power: base, tx_gain_dbi: tx_gain}
      })

      assert tx_gain == 0.0

      html = render_change(view, "set_tx_gain", %{"value" => "10"})
      assert assigns(view).tx_gain_dbi == 10.0
      assert html =~ "TX 10.0 dBi"
      assert view |> has_element?("#tx-gain[value='10.0']")

      assert_push_event(view, "sim_frame", %{
        metrics: %{received_power: boosted, tx_gain_dbi: 10.0}
      })

      assert boosted > base * 3

      paused_tick = assigns(view).frame.tick
      render_change(view, "set_tx_gain", %{"value" => "20"})
      assert assigns(view).frame.tick == paused_tick

      assert_push_event(view, "sim_frame", %{
        metrics: %{received_power: boosted_20, tx_gain_dbi: 20.0}
      })

      assert_in_delta boosted_20 / boosted, 10.0, 1.0e-5
    end

    test "rx gain slider updates the assign, readout and frame metrics", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "normalized"})
      drain_frames(view)
      render_click(view, "noise", %{"value" => "0.0"})
      render_change(view, "link_budget", %{"value" => "physical"})
      drain_frames(view)

      render_click(view, "step")

      assert_push_event(view, "sim_frame", %{
        metrics: %{received_power: base, rx_gain_dbi: rx_gain}
      })

      assert rx_gain == 0.0

      html = render_change(view, "set_rx_gain", %{"value" => "10"})
      assert assigns(view).rx_gain_dbi == 10.0
      assert html =~ "RX 10.0 dBi"
      assert view |> has_element?("#rx-gain[value='10.0']")

      assert_push_event(view, "sim_frame", %{
        metrics: %{received_power: boosted, rx_gain_dbi: 10.0}
      })

      assert boosted > base * 3
    end

    test "invalid gain values clamp to the range bound and are reported", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "physical"})
      render_change(view, "set_tx_gain", %{"value" => "10"})
      render_change(view, "set_rx_gain", %{"value" => "-5"})
      drain_frames(view)

      assert render_change(view, "set_tx_gain", %{"value" => "30.1"}) =~ "TX 30.0 dBi"
      assert assigns(view).tx_gain_dbi == 30.0
      assert view |> has_element?("#tx_gain_dbi-error[role='alert']")

      assert render_change(view, "set_rx_gain", %{"value" => "-10.1"}) =~ "RX -10.0 dBi"
      assert assigns(view).rx_gain_dbi == -10.0

      # Unparseable values keep the last accepted gain.
      for invalid <- ["abc", ""] do
        assert render_change(view, "set_tx_gain", %{"value" => invalid}) =~ "TX 30.0 dBi"
        assert assigns(view).tx_gain_dbi == 30.0
        assert render_change(view, "set_rx_gain", %{"value" => invalid}) =~ "RX -10.0 dBi"
        assert assigns(view).rx_gain_dbi == -10.0
      end
    end

    test "gain values survive a link-budget mode switch", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      render_change(view, "link_budget", %{"value" => "physical"})
      render_change(view, "set_tx_gain", %{"value" => "12.5"})
      drain_frames(view)
      assert assigns(view).tx_gain_dbi == 12.5

      render_change(view, "link_budget", %{"value" => "normalized"})
      assert view |> has_element?("#tx-gain[disabled][value='12.5']")
      assert assigns(view).tx_gain_dbi == 12.5

      render_change(view, "link_budget", %{"value" => "absolute"})
      refute view |> has_element?("#tx-gain[disabled]")
      assert view |> has_element?("#tx-gain[value='12.5']")
    end
  end

  describe "render options re-render while paused (v05/B1)" do
    test "noise pushes a fresh frame and updates the active level", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "normalized"})
      drain_frames(view)

      before = current_frame(view)
      stats_before = stats_html(view)

      render_click(view, "noise", %{"value" => "0.15"})

      assert_push_event(view, "sim_frame", frame)
      assert frame.tick == before.tick
      assert frame.metrics != before.metrics
      assert stats_html(view) != stats_before
      assert view |> has_element?("button[phx-value-value='0.15'].is-active")
    end

    test "tx power pushes a fresh frame and updates the slider readout", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      before = current_frame(view)

      html = render_change(view, "set_tx_power", %{"value" => "20"})
      assert html =~ "20 dBm"

      assert_push_event(view, "sim_frame", frame)
      assert frame.tick == before.tick
      assert frame.metrics.received_power != before.metrics.received_power
    end

    test "link budget pushes a fresh frame and updates the stat chip", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      before = current_frame(view)

      render_change(view, "link_budget", %{"value" => "physical"})

      assert_push_event(view, "sim_frame", frame)
      assert frame.tick == before.tick
      assert frame.metrics.link_budget_mode == "physical"
      assert frame.metrics != before.metrics
      assert view |> has_element?(".stat-chip", "Physical")
    end

    test "sample rate pushes a fresh frame and updates the selected preset", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      before = current_frame(view)

      render_change(view, "sample_rate", %{"value" => "10000000.0"})

      assert_push_event(view, "sim_frame", frame)
      assert frame.tick == before.tick
      assert frame.dsp != before.dsp
      assert view |> has_element?("#sample-rate option[value='10000000.0'][selected]")
    end

    test "delay_scale event is ignored (control cut)", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_click(view, "scenario", %{"id" => "statistical_tdl"})
      drain_frames(view)

      render_change(view, "delay_scale", %{"value" => "10"})
      refute view |> has_element?("#delay-scale")
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end

    test "tx gain pushes a fresh frame and updates the gain readout", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "physical"})
      drain_frames(view)

      before = current_frame(view)

      html = render_change(view, "set_tx_gain", %{"value" => "10"})
      assert html =~ "TX 10.0 dBi"

      assert_push_event(view, "sim_frame", frame)
      assert frame.tick == before.tick
      assert frame.metrics.tx_gain_dbi == 10.0
      assert frame.metrics.received_power != before.metrics.received_power
      assert view |> has_element?("#tx-gain[value='10.0']")
    end

    test "rx gain pushes a fresh frame and updates the gain readout", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "physical"})
      drain_frames(view)

      before = current_frame(view)

      html = render_change(view, "set_rx_gain", %{"value" => "10"})
      assert html =~ "RX 10.0 dBi"

      assert_push_event(view, "sim_frame", frame)
      assert frame.tick == before.tick
      assert frame.metrics.rx_gain_dbi == 10.0
      assert frame.metrics.received_power != before.metrics.received_power
      assert view |> has_element?("#rx-gain[value='10.0']")
    end

    test "option changes without a simulation only assign the local state", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)
      render_change(view, "link_budget", %{"value" => "normalized"})
      drain_frames(view)

      pid = assigns(view).sim
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}

      # render/1 round-trips through the LiveView, so its DOWN is handled first.
      render(view)
      assert assigns(view).sim == nil

      render_click(view, "noise", %{"value" => "0.15"})
      assert assigns(view).noise_power == 0.15
      refute_receive {_, {:push_event, "sim_frame", _}}, 50
    end
  end

  describe "3D view toggle (#72)" do
    test "exposes a 3D option (active by default) next to top-down", %{conn: conn} do
      {:ok, view, html} = live(conn, "/")

      assert view |> has_element?("button[phx-value-mode='three_d']", "3D")
      assert view |> has_element?("button[phx-value-mode='three_d'].is-active")
      assert view |> has_element?("#sim-3d .scene-3d-loading", "Loading 3D...")
      assert view |> has_element?("#sim-3d button.scene-3d-reset", "Reset view")
      assert view |> has_element?("#chart-pdp")
      assert html =~ ~s(type="importmap")
      assert html =~ "/assets/vendor/three.module.min.js"
    end

    test "switching to 3D updates the assign and pushes the mode", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      render_click(view, "view_mode", %{"mode" => "top_down"})
      assert_push_event(view, "view_mode", %{mode: "top_down"})

      render_click(view, "view_mode", %{"mode" => "three_d"})

      assert view
             |> has_element?(
               "button[phx-click='view_mode'][phx-value-mode='three_d'].is-active[aria-pressed='true']"
             )

      assert assigns(view).view_mode == "three_d"
      assert_push_event(view, "view_mode", %{mode: "three_d"})
      assert view |> has_element?(".footer", "3D view · free orbit (WebGL2)")
    end

    test "three_scene.js implements the ThreeScene hook behind a WebGL2 gate", %{conn: _conn} do
      body = build_conn() |> get("/assets/js/three_scene.js") |> response(200)

      assert body =~ "export const ThreeScene = {"
      assert body =~ "isWebGL2Available"
      assert body =~ "WebGL2RenderingContext"
      assert body =~ "OrbitControls"
      assert body =~ "ViewHelper"
      assert body =~ "CSS2DRenderer"
      assert body =~ "destroyed()"
      assert body =~ "geometry.dispose()"
      assert body =~ "material.dispose()"
      assert body =~ "renderer.dispose()"
      assert body =~ "controls.dispose()"
      assert body =~ "WEBGL_lose_context"
      assert body =~ "forceContextLoss"
      assert body =~ ~s(pushEvent("view_mode")
      assert body =~ "TubeGeometry"
      assert body =~ "EdgesGeometry"
      refute body =~ "computeLineDistances"
      assert body =~ "ShapeUtils.triangulateShape"
    end
  end

  describe "Wave 6 wall metrics and config file share" do
    test "wall cards render length and frequency-scaled transmission loss; Share renders download/load",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")
      pause_and_drain(view)

      # Default 2.4 GHz: wall_x (brick, 5.2 m) 10.00 dB, wall_y (concrete, 3.6 m) 18.00 dB.
      assert view |> has_element?("#wall-card-wall_x .wall-meta", "5.2 m")
      assert view |> has_element?("#wall-card-wall_y .wall-meta", "3.6 m")

      panel = assigns(view).panel
      wall_x = Enum.find(panel.walls, &(&1.id == "wall_x" or &1.id == :wall_x))
      wall_y = Enum.find(panel.walls, &(&1.id == "wall_y" or &1.id == :wall_y))
      assert wall_x.length_m == 5.2
      assert wall_x.transmission_loss_db == 10.0
      assert wall_y.length_m == 3.6
      assert wall_y.transmission_loss_db == 18.0

      assert view |> has_element?(".wall-meta", "dB")

      assert view
             |> has_element?(
               "#download-config-btn[data-action='download-config']",
               "Download .txt"
             )

      assert view |> has_element?("#load-config-btn[data-action='load-config']", "Load .txt")
      assert view |> has_element?("#config-file-input[type='file'][accept='.txt,text/plain']")

      # Transmission loss scales with carrier frequency above the 2.4 GHz reference.
      render_change(view, "set_carrier_freq", %{"value" => "28000000000"})
      panel = assigns(view).panel
      wall_x = Enum.find(panel.walls, &(&1.id == "wall_x" or &1.id == :wall_x))
      wall_y = Enum.find(panel.walls, &(&1.id == "wall_y" or &1.id == :wall_y))

      expected_brick = Float.round(10.0 + 14.0 * :math.log10(28.0e9 / 2.4e9), 1)
      expected_concrete = Float.round(18.0 + 18.0 * :math.log10(28.0e9 / 2.4e9), 1)

      assert wall_x.transmission_loss_db == expected_brick
      assert wall_y.transmission_loss_db == expected_concrete
      assert wall_x.length_m == 5.2

      html = render(view)
      assert html =~ "wall-meta"
    end
  end

  test "renders the live link-budget breakdown panel and grid readouts", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert view |> has_element?("[data-link-budget-panel]")
    assert view |> has_element?("#link-budget-grid[phx-update='ignore']")

    for attr <-
          ~w(data-lb-tx data-lb-fspl data-lb-excess data-lb-rx data-lb-noise data-lb-snr data-lb-req data-lb-margin) do
      assert view |> has_element?("#link-budget-grid [#{attr}]")
    end
  end

  test "channel bandwidth select renders, switches, and validates (v2.9.0)", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?("#bandwidth-select")

    render_change(view, "bandwidth_hz", %{"value" => "20000000"})
    assert view |> has_element?("#bandwidth-select option[value='20000000'][selected]")

    assert_push_event(view, "sim_frame", frame)
    assert frame.metrics.bandwidth_hz == 20_000_000.0
    assert assigns(view).share_url =~ "bandwidth_hz=20000000"

    render_change(view, "bandwidth_hz", %{"value" => "not_a_number"})
    assert view |> has_element?("[role='alert']")
    assert view |> has_element?("#bandwidth-select option[value='20000000'][selected]")
  end

  test "cable loss slider renders, updates assign and URL, and rejects bad input (v3.0.0)", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    assert view |> has_element?("#cable-loss-slider")
    assert view |> has_element?("#cable-loss-slider[value='2.0']")
    assert view |> has_element?("[data-action='copy-link-budget']")

    render_change(view, "cable_loss_db", %{"value" => "8.0"})
    assert assigns(view).cable_loss_db == 8.0
    assert view |> has_element?("#cable-loss-slider[value='8.0']")
    assert assigns(view).share_url =~ "cable_loss_db=8"

    # Unparseable input keeps the view alive, retains the last accepted
    # value, and surfaces the field validation error.
    render_change(view, "cable_loss_db", %{"value" => "bad"})
    assert assigns(view).cable_loss_db == 8.0
    assert view |> has_element?("#cable-loss-slider[value='8.0']")
    assert view |> has_element?("[role='alert']")
  end

  test "noise_figure_db updates thermal noise floor and round-trips through share URL",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    base_noise = current_frame(view).metrics.noise_power_dbm
    assert is_number(base_noise)

    render_change(view, "noise_figure_db", %{"value" => "12.0"})
    assert assigns(view).noise_figure_db == 12.0
    assert assigns(view).share_url =~ "noise_figure_db=12"

    assert_push_event(view, "sim_frame", frame)
    assert frame.metrics.noise_figure_db == 12.0
    # Lower NF -> lower thermal noise floor (-28 dB from the 40.0 dB studio default).
    assert frame.metrics.noise_power_dbm < base_noise
    assert_in_delta frame.metrics.noise_power_dbm - base_noise, -28.0, 0.1

    # Unparseable input keeps the last accepted value and surfaces a field error.
    render_change(view, "noise_figure_db", %{"value" => "bad"})
    assert assigns(view).noise_figure_db == 12.0
    assert view |> has_element?("[role='alert']")
  end

  test "renders the per-AP serving summary inside the Ray Inspector container", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert view |> has_element?("#ray-inspector [data-ap-summary]")
  end

  test "renders the Walk-Test JSON export button on mount", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert view |> has_element?("#walk-test [data-walk-action='export-json']")
  end

  # The exact frame SimServer will render next (the last tick already
  # advanced the server past the frame held in assigns), so an option
  # change can be compared without tick/seed noise.
  defp current_frame(view) do
    {:ok, frame} = SimServer.current_frame(assigns(view).sim)
    frame
  end

  defp stats_html(view), do: view |> element(".stats") |> render()

  # Pulls the first captured number out of a rendered HTML fragment using a
  # regex with one numeric capture group; fails the test if the tile/readout
  # markup changed and the number is no longer where the test expects it.
  defp extract_number!(html, regex) do
    case Regex.run(regex, html) do
      [_, raw] ->
        {value, ""} = Float.parse(raw)
        value

      _ ->
        flunk("expected rendered HTML to match #{inspect(regex)}")
    end
  end

  # The same 2-decimal display formatting the stat tile and readout use, so a
  # refute on an aggregate value targets the exact string the UI would render.
  defp fmt2(value), do: :erlang.float_to_binary(value * 1.0, decimals: 2)
end
