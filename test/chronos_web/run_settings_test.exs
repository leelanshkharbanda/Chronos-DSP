defmodule ChronosWeb.RunSettingsTest do
  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers

  alias Chronos.{DSP, HttpTestClient, RunState}
  alias ChronosWeb.{ApiSocket, Endpoint, WebSocketClient}

  test "new HTTP and streaming runs share studio defaults at the same selected tick" do
    params = %{settings_version: 1, scenario: "open_field", tick: 7}
    json = simulate(params)

    assert json["tick"] == 7
    assert_in_delta json["time_s"], 0.7, 1.0e-12
    assert_in_delta json["metrics"]["noise_power_dbm"], -54.0, 1.0e-12

    assert %{
             "settings_version" => 1,
             "units" => %{"bandwidth_hz" => "Hz", "tx_power" => "dBm"},
             "values" => %{
               "tick" => 7,
               "seed" => 1,
               "tx_power" => 10,
               "sample_rate" => 48_000.0,
               "noise_figure_db" => 40.0,
               "bandwidth_hz" => 100_000_000.0,
               "carrier_freq_hz" => 2_400_000_000,
               "cable_loss_db" => 2.0,
               "channel_model" => "geometric",
               "modulation" => "qpsk"
             }
           } = json["settings"]

    explicit = Map.put(json["settings"]["values"], "settings_version", 1)
    assert simulate(explicit) == json

    {ack, frame} = stream(params)
    assert ack["settings"] == json["settings"]
    assert frame["metrics"] == json["metrics"]
    assert frame["dsp"] == json["dsp"]
    assert frame["tick"] == 7
    assert frame["time_s"] == json["time_s"]

    metrics = csv("metrics", %{settings_version: 1, scenario: "open_field", ticks: 7})
    assert [header] = get_resp_header(metrics, "x-chronos-settings")
    assert Jason.decode!(header) == json["settings"]
    [_header, row] = csv_rows(metrics)
    assert row |> String.split(",") |> Enum.at(11) |> String.to_float() == -54.0

    history = csv("history", %{settings_version: 1, scenario: "open_field", from: 7, to: 7})
    assert csv_rows(history) == csv_rows(metrics)
  end

  test "real HTTP and WebSocket clients replay the same versioned selected frame" do
    port = Application.fetch_env!(:chronos, Endpoint) |> get_in([:http, :port])
    request = %{settings_version: 1, scenario: "open_field", tick: 7}

    {200, _headers, body} =
      HttpTestClient.post_json(port, "/api/simulate", Jason.encode!(request))

    json = Jason.decode!(body)

    {:ok, client} = WebSocketClient.connect(port, "/api/socket/websocket")
    client = WebSocketClient.send_json(client, Map.put(request, :op, "subscribe"))
    {ack, client} = WebSocketClient.recv_json(client)
    {frame, client} = WebSocketClient.recv_json(client)
    WebSocketClient.close(client)

    assert ack["settings"] == json["settings"]
    assert frame["tick"] == 7
    assert json["tick"] == frame["tick"]
    assert frame["effective_seed"] == 8
    assert json["effective_seed"] == frame["effective_seed"]
    assert frame["dsp"] == json["dsp"]
  end

  test "a paused studio config reopens the same built-in frame headlessly", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    pause_and_drain(view)

    input = """
    settings_version=1
    scenario=statistical_tdl
    tick=7
    seed=17
    sample_rate=100000000
    carrier_freq_hz=60000000000
    modulation=qam16
    delay_scale=5.5
    link_budget=normalized
    """

    view
    |> form("#config-import-form", %{"config" => input})
    |> render_submit()

    studio = assigns(view)
    assert studio.frame.tick == 7
    assert studio.frame.effective_seed == 24
    assert {:ok, state} = RunState.from_text(studio.config_text)
    assert state.tick == 7
    assert state.delay_scale == 5.5
    assert state.channel_model == {:statistical, :indoor_a}

    json_input =
      state
      |> RunState.effective_settings()
      |> Map.fetch!(:values)
      |> Map.put(:settings_version, 1)

    headless = simulate(json_input)
    assert headless["dsp"] == studio.frame.dsp |> Jason.encode!() |> Jason.decode!()
    assert headless["metrics"] == studio.frame.metrics |> Jason.encode!() |> Jason.decode!()

    render_click(view, "scenario", %{"id" => "open_field"})
    assert {:ok, other_scenario} = RunState.from_text(assigns(view).config_text)
    assert other_scenario.channel_model == :geometric
    assert other_scenario.delay_scale == 1.0
  end

  test "each non-default radio and model option round-trips independently" do
    for {field, value, scenario} <- [
          {"seed", 23, "warehouse"},
          {"tx_power", 17, "warehouse"},
          {"link_budget", "physical", "warehouse"},
          {"tx_gain_dbi", 3.5, "warehouse"},
          {"rx_gain_dbi", -2.0, "warehouse"},
          {"sample_rate", 10_000_000, "warehouse"},
          {"carrier_freq_hz", 60_000_000_000, "warehouse"},
          {"noise_power", 0.15, "warehouse"},
          {"noise_figure_db", 10, "warehouse"},
          {"bandwidth_hz", 5_000_000, "warehouse"},
          {"cable_loss_db", 5.0, "warehouse"},
          {"modulation", "qam16", "warehouse"},
          {"channel_model", "statistical:pedestrian_a", "warehouse"},
          {"delay_scale", 9.0, "statistical_tdl"},
          {"diffraction_model", "utd", "warehouse"},
          {"max_bounces", 4, "warehouse"}
        ] do
      params = %{"settings_version" => 1, "scenario" => scenario, field => value}
      result = simulate(params)
      assert result["settings"]["values"][field] == value
      {ack, frame} = stream(params)
      assert ack["settings"] == result["settings"]
      assert frame["dsp"] == result["dsp"]
      response = csv("metrics", params)
      assert response.status == 200
      assert [header] = get_resp_header(response, "x-chronos-settings")
      assert Jason.decode!(header) == result["settings"]
    end
  end

  test "a carrier-only change reaches the same headless and streaming render" do
    params = %{settings_version: 1, scenario: "warehouse", tick: 7}
    baseline = simulate(params)
    at_60ghz = Map.put(params, :carrier_freq_hz, 60_000_000_000)
    changed = simulate(at_60ghz)

    assert changed["metrics"]["carrier_freq_hz"] == 60_000_000_000
    assert changed["metrics"]["fspl_db"] > baseline["metrics"]["fspl_db"] + 20.0
    assert changed["dsp"]["constellation"] != baseline["dsp"]["constellation"]

    {_ack, frame} = stream(at_60ghz)
    assert frame["metrics"] == changed["metrics"]
    assert frame["dsp"] == changed["dsp"]
  end

  test "versioned QAM and statistical exports replay across the actual DSP engines" do
    params = %{
      settings_version: 1,
      scenario: "statistical_tdl",
      tick: 7,
      seed: 19,
      sample_rate: 100_000_000,
      modulation: "qam16",
      delay_scale: 40,
      link_budget: "normalized",
      noise_power: 0.01
    }

    native_loaded? = DSP.nif_loaded?()
    primary = replay(params)
    assert primary["settings"]["values"]["channel_model"] == "statistical:indoor_a"

    assert simulate(Map.put(params, :delay_scale, 1))["dsp"] != primary["dsp"]
    assert simulate(Map.put(params, :modulation, "qpsk"))["dsp"] != primary["dsp"]

    previous = Application.fetch_env(:chronos, :nif_loaded_override)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chronos, :nif_loaded_override, value)
        :error -> Application.delete_env(:chronos, :nif_loaded_override)
      end
    end)

    Application.put_env(:chronos, :nif_loaded_override, false)
    refute DSP.nif_loaded?()
    reference = replay(params)

    if native_loaded? do
      for {[primary_re, primary_im], [ref_re, ref_im]} <-
            Enum.zip(primary["dsp"]["constellation"], reference["dsp"]["constellation"]) do
        assert_in_delta primary_re, ref_re, 2.0e-6
        assert_in_delta primary_im, ref_im, 2.0e-6
      end
    end
  end

  test "unversioned clients retain their noise floors, samples and response shape" do
    json = simulate(%{tick: 0})
    refute Map.has_key?(json, "settings")
    assert_in_delta json["metrics"]["noise_power_dbm"], -122.18758762624412, 1.0e-9

    {ack, frame} = stream(%{})
    refute Map.has_key?(ack, "settings")
    refute Map.has_key?(frame, "effective_seed")
    assert_in_delta frame["metrics"]["noise_power_dbm"], -87.18758762624412, 1.0e-9

    metrics = csv("metrics", %{ticks: 0})
    assert get_resp_header(metrics, "x-chronos-settings") == []
    [_header, row] = csv_rows(metrics)
    assert row |> String.split(",") |> Enum.at(11) |> String.to_float() == -54.0

    sample_params = %{
      scenario: "open_field",
      ticks: 7,
      link_budget: "normalized",
      noise_power: 0.01,
      limit: 1
    }

    assert csv_rows(csv("samples", sample_params)) == ["index,re,im", "0,0.103145,0.130319"]

    assert csv_rows(csv("samples", Map.put(sample_params, :settings_version, 1))) ==
             ["index,re,im", "0,0.022196,0.034605"]
  end

  test "new transports reject unknown or unsupported settings with the offending field" do
    for {field, json_value, csv_value} <- [
          {"carrier_freq_hz", 123, "123"},
          {"modulation", "fake", "fake"},
          {"channel_model", "statistical:bogus", "statistical:bogus"},
          {"diffraction_model", "bogus", "bogus"},
          {"delay_scale", 2.0, "2.0"},
          {"max_bounces", 5, "5"},
          {"sample_rate", "1000", "not-a-number"},
          {"mystery_option", 1, "1"}
        ] do
      json_params = %{"settings_version" => 1, field => json_value}
      assert %{"error" => message} = json_response(simulate_request(json_params), 400)
      assert message =~ field

      csv_params = %{"settings_version" => "1", field => csv_value}
      assert %{"error" => message} = json_response(csv("metrics", csv_params), 400)
      assert message =~ field

      {error, state} = subscribe(json_params)
      assert error["code"] == "invalid_subscribe"
      assert error["message"] =~ field
      assert state.session == nil
    end
  end

  test "the CSV data header version and settings schema version are independent" do
    base = %{ticks: 7, settings_version: 1}

    expected_columns = [
      "tick,time_s,rx_id,path_count,received_power,ber",
      "link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi",
      "rx_power_dbm,noise_power_dbm,snr_db"
    ]

    for version <- 1..3 do
      result = csv("metrics", Map.put(base, :version, version))
      expected_header = expected_columns |> Enum.take(version) |> Enum.join(",")
      assert [^expected_header, _row] = csv_rows(result)
      assert [record] = get_resp_header(result, "x-chronos-settings")
      assert Jason.decode!(record)["settings_version"] == 1
    end
  end

  defp replay(params) do
    result = simulate(params)

    csv_params =
      params |> Map.delete(:tick) |> Map.put(:ticks, params.tick) |> Map.put(:limit, 128)

    ["index,re,im" | rows] = csv_rows(csv("samples", csv_params))
    assert length(rows) == 128

    for {row, {[real, imag], index}} <-
          Enum.zip(rows, Enum.with_index(result["dsp"]["constellation"])) do
      [row_n, re, im] = String.split(row, ",")
      assert row_n == Integer.to_string(index)
      assert_in_delta String.to_float(re), real, 0.5e-6
      assert_in_delta String.to_float(im), imag, 0.5e-6
    end

    result
  end

  defp simulate(params), do: json_response(simulate_request(params), 200)

  defp simulate_request(params) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post("/api/simulate", Jason.encode!(params))
  end

  defp csv(kind, params) do
    build_conn()
    |> put_req_header("accept", "text/csv")
    |> get("/api/export/" <> kind <> "?" <> URI.encode_query(params))
  end

  defp csv_rows(response) do
    assert response.status == 200
    String.split(response.resp_body, "\n", trim: true)
  end

  defp subscribe(params) do
    {:ok, state} =
      ApiSocket.connect(%{connect_info: %{peer_data: %{address: {127, 0, 0, 1}, port: 1234}}})

    {:ok, state} = ApiSocket.init(state)
    request = params |> Map.put("op", "subscribe") |> Jason.encode!()
    {:reply, :ok, {:text, ack}, state} = ApiSocket.handle_in({request, []}, state)
    {Jason.decode!(ack), state}
  end

  defp stream(params) do
    {ack, state} = subscribe(params)
    assert ack["type"] == "subscribed"
    {:push, {:text, payload}, state} = ApiSocket.handle_info(:tick, state)
    ApiSocket.terminate(:normal, state)
    {ack, Jason.decode!(payload)}
  end
end
