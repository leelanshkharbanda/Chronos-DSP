defmodule ChronosWeb.SimulationControllerTest do
  use ChronosWeb.ConnCase, async: false

  alias Chronos.HttpTestClient

  @port 4001

  test "a valid minimal request returns metrics and dsp", %{conn: conn} do
    conn = post_json(conn, %{tick: 0})

    assert conn.status == 200

    payload = Jason.decode!(conn.resp_body)

    assert payload |> Map.keys() |> Enum.sort() == ["dsp", "metrics", "tick", "time_s"]
    assert payload["tick"] == 0
    assert payload["time_s"] == 0.0
    assert is_map(payload["metrics"])

    assert payload["dsp"] |> Map.keys() |> Enum.sort() == [
             "constellation",
             "spectrum",
             "waveform"
           ]

    assert is_list(payload["dsp"]["constellation"])
    assert is_list(payload["dsp"]["spectrum"])
    assert is_list(payload["dsp"]["waveform"])
    refute Map.has_key?(payload, "nodes")
    refute Map.has_key?(payload, "walls")
    refute Map.has_key?(payload, "paths")
    refute Map.has_key?(payload["metrics"], "dsp_path_set")
  end

  test "versioned results carry rendered path IDs and independent versions", %{conn: conn} do
    payload =
      conn
      |> post_json(%{tick: 7, scenario: "open_field", settings_version: 1})
      |> decode_payload()

    assert payload["model_version"] == Chronos.Project.model_version()
    assert payload["engine"]["engine"] == payload["metrics"]["radio"]["engine"]
    assert payload["engine"]["engine_version"] not in [nil, ""]
    assert payload["metrics"]["radio"]["estimator"] == "finite_block_iid_v1"

    assert %{"paths" => [%{"id" => "path-v1-" <> _, "tx_id" => "tx1", "rx_id" => "rx1"}]} =
             payload["metrics"]["dsp_path_set"]

    refute Map.has_key?(payload, "display_path_sets")
  end

  test "JSON keeps Auto selection separate from the noisy observation and path sum", %{conn: conn} do
    # Open field starts at 4 m. NF 13 dB gives ~35.9 dB before loss and
    # ~20.9 dB after loss by Friis and kTB + NF, crossing the 64-QAM threshold.
    input = %{
      tick: 7,
      scenario: "open_field",
      seed: 1,
      modulation: "auto",
      link_budget: "absolute",
      tx_power: 0,
      sample_rate: 48_000.0,
      carrier_freq_hz: 2_400_000_000,
      bandwidth_hz: 20_000_000.0,
      noise_figure_db: 13.0
    }

    [clear, loss] =
      for cable_loss <- [0.0, 15.0] do
        response =
          conn
          |> recycle()
          |> post_json(Map.put(input, :cable_loss_db, cable_loss))
          |> decode_payload()

        assert response["tick"] == 7
        metrics = response["metrics"]
        radio = metrics["radio"]
        assert radio["power_unit"] == "dBm"
        assert radio["noise_seed"] == 8
        assert_in_delta radio["path_power_sum"], metrics["received_power_dbm"], 1.0e-9
        assert radio["observed_block_power"] != radio["expected_clean_signal_power"]
        assert radio["selection_snr_db"] == radio["estimated_snr_db"]
        assert radio["engine"] in ["native", "reference"]
        metrics
      end

    assert clear["modulation"] == "qam64"
    assert loss["modulation"] == "qam16"

    assert_in_delta clear["radio"]["selection_snr_db"] - loss["radio"]["selection_snr_db"],
                    15.0,
                    1.0e-9

    relative =
      conn
      |> recycle()
      |> post_json(%{input | link_budget: "physical"})
      |> decode_payload()
      |> Map.fetch!("metrics")

    assert relative["radio"]["power_unit"] == "relative_linear"
    assert relative["radio"]["expected_noise_power"] == 0.01
    refute Map.has_key?(relative, "noise_power_dbm")
  end

  test "metrics contain the documented fields", %{conn: conn} do
    payload = conn |> post_json(%{tick: 0}) |> decode_payload()

    assert Map.keys(payload["metrics"]) |> Enum.sort() ==
             [
               "bandwidth_hz",
               "ber",
               "cable_loss_db",
               "carrier_freq_hz",
               "fspl_db",
               "link_budget_mode",
               "modulation",
               "modulation_label",
               "noise_figure_db",
               "noise_power_dbm",
               "path_count",
               "path_received_power_dbm",
               "path_snr_db",
               "radio",
               "received_power",
               "received_power_dbm",
               "required_snr_db",
               "rx_gain_dbi",
               "rx_id",
               "shadow_loss_db",
               "snr_db",
               "tx_gain_dbi",
               "tx_power_dbm"
             ]

    assert payload["metrics"]["rx_id"] == "rx1"
    assert payload["metrics"]["link_budget_mode"] == "absolute"
    assert payload["metrics"]["tx_gain_dbi"] == 0
    assert payload["metrics"]["rx_gain_dbi"] == 0
    assert is_number(payload["metrics"]["fspl_db"])
    assert is_number(payload["metrics"]["ber"])
    assert is_integer(payload["metrics"]["path_count"])
    assert is_number(payload["metrics"]["received_power"])
  end

  test "the same request produces identical metrics", %{conn: conn} do
    request = %{tick: 2, scenario: "orbit", seed: 42, sample_rate: 48_000, noise_power: 0.05}

    first = conn |> post_json(request) |> decode_payload()
    second = conn |> post_json(request) |> decode_payload()

    assert first["metrics"] == second["metrics"]
  end

  test "scenarios expose their expected number of paths", %{conn: conn} do
    open_field = conn |> post_json(%{tick: 0, scenario: "open_field"}) |> decode_payload()
    orbit = conn |> post_json(%{tick: 0, scenario: "orbit"}) |> decode_payload()

    statistical =
      conn |> post_json(%{tick: 0, scenario: "statistical_tdl"}) |> decode_payload()

    assert open_field["metrics"]["path_count"] == 1
    assert orbit["metrics"]["path_count"] >= 2
    # Indoor A has six taps.
    assert statistical["metrics"]["path_count"] == 6
  end

  test "the delay_scale default matches explicit 1.0 exactly", %{conn: conn} do
    request = %{tick: 2, scenario: "statistical_tdl", seed: 42, noise_power: 0.05}
    default = conn |> post_json(request) |> decode_payload()
    explicit = conn |> post_json(Map.put(request, :delay_scale, 1.0)) |> decode_payload()

    assert default == explicit
  end

  test "delay_scale is deterministic and changes the rendered DSP", %{conn: conn} do
    request = %{
      tick: 2,
      scenario: "statistical_tdl",
      seed: 42,
      noise_power: 0.0,
      delay_scale: 100.0
    }

    first = conn |> post_json(request) |> decode_payload()
    second = conn |> post_json(request) |> decode_payload()
    base = conn |> post_json(Map.delete(request, :delay_scale)) |> decode_payload()

    assert first == second
    assert first["metrics"]["path_count"] == base["metrics"]["path_count"]
    refute first["dsp"] == base["dsp"]
  end

  test "delay_scale boundary values are accepted", %{conn: conn} do
    for delay_scale <- [0.1, 1000.0] do
      conn = post_json(conn, %{tick: 0, scenario: "statistical_tdl", delay_scale: delay_scale})

      assert conn.status == 200
    end
  end

  test "invalid delay_scale values return a uniform bad request error", %{conn: conn} do
    for delay_scale <- [0, 0.05, 1000.1, -1, "1.0", nil, true] do
      conn =
        post_json(conn, %{tick: 0, scenario: "statistical_tdl", delay_scale: delay_scale})

      assert conn.status == 400

      assert %{"error" => "delay_scale must be a number between 0.1 and 1000.0"} =
               Jason.decode!(conn.resp_body)
    end
  end

  test "delay_scale is rejected outside the statistical scenario", %{conn: conn} do
    conn = post_json(conn, %{tick: 0, scenario: "orbit", delay_scale: 2.0})

    assert conn.status == 400

    assert %{"error" => "delay_scale is only supported by the statistical_tdl scenario"} =
             Jason.decode!(conn.resp_body)
  end

  test "advancing the tick changes simulation time", %{conn: conn} do
    tick_zero = conn |> post_json(%{tick: 0}) |> decode_payload()
    tick_five = conn |> post_json(%{tick: 5}) |> decode_payload()

    assert tick_zero["time_s"] == 0.0
    assert tick_five["time_s"] == 0.5
    refute tick_zero["time_s"] == tick_five["time_s"]
  end

  test "a missing tick returns a bad request error", %{conn: conn} do
    conn = post_json(conn, %{})

    assert conn.status == 400
    assert %{"error" => error} = Jason.decode!(conn.resp_body)
    assert is_binary(error)
  end

  test "invalid tick values return a bad request error", %{conn: conn} do
    for tick <- [-1, 1.5, "1"] do
      conn = post_json(conn, %{tick: tick})

      assert conn.status == 400
      assert %{"error" => error} = Jason.decode!(conn.resp_body)
      assert is_binary(error)
    end
  end

  test "tick above the documented maximum returns a bad request error", %{conn: conn} do
    for tick <- [1_000_001, 18_446_744_073_709_551_616, 10 ** 400] do
      conn = post_json(conn, %{tick: tick})

      assert conn.status == 400

      assert %{"error" => "tick must be between 0 and 1000000"} =
               Jason.decode!(conn.resp_body)
    end
  end

  test "an invalid seed returns a bad request error", %{conn: conn} do
    for seed <- [-1, 1.5, "1"] do
      conn = post_json(conn, %{tick: 0, seed: seed})

      assert conn.status == 400
      assert %{"error" => error} = Jason.decode!(conn.resp_body)
      assert is_binary(error)
    end
  end

  test "seed above the documented maximum returns a bad request error", %{conn: conn} do
    for seed <- [4_294_967_296, 18_446_744_073_709_551_616, 10 ** 400] do
      conn = post_json(conn, %{tick: 0, seed: seed})

      assert conn.status == 400

      assert %{"error" => "seed must be between 0 and 4294967295"} =
               Jason.decode!(conn.resp_body)
    end
  end

  test "the documented upper bounds are accepted", %{conn: conn} do
    conn = post_json(conn, %{tick: 1_000_000, seed: 4_294_967_295})

    assert conn.status == 200
    assert %{"tick" => 1_000_000, "time_s" => 100_000.0} = Jason.decode!(conn.resp_body)
  end

  test "an unknown scenario returns a bad request error", %{conn: conn} do
    conn = post_json(conn, %{tick: 0, scenario: "unknown"})

    assert conn.status == 400
    assert %{"error" => error} = Jason.decode!(conn.resp_body)
    assert is_binary(error)
  end

  test "out-of-range sample rate returns a bad request error", %{conn: conn} do
    for sample_rate <- [999.0, 100_000_001.0, "48000", nil] do
      conn = post_json(conn, %{tick: 0, sample_rate: sample_rate})

      assert conn.status == 400

      assert %{"error" => "sample_rate must be a number between 1000.0 and 100000000.0"} =
               Jason.decode!(conn.resp_body)
    end
  end

  test "high-rate sample rates are accepted and change the rendered DSP", %{conn: conn} do
    base = %{tick: 0, scenario: "statistical_tdl", seed: 7, noise_power: 0.0}
    slow = conn |> post_json(Map.put(base, :sample_rate, 48_000)) |> decode_payload()

    for rate <- [10_000_000, 100_000_000] do
      fast = conn |> post_json(Map.put(base, :sample_rate, rate)) |> decode_payload()

      assert fast["metrics"]["path_count"] == slow["metrics"]["path_count"]
      refute fast["dsp"] == slow["dsp"]
    end
  end

  test "out-of-range noise power returns a bad request error", %{conn: conn} do
    for noise_power <- [-0.01, 1.01, "0.01"] do
      conn = post_json(conn, %{tick: 0, noise_power: noise_power})

      assert conn.status == 400
      assert %{"error" => error} = Jason.decode!(conn.resp_body)
      assert is_binary(error)
    end
  end

  test "tx_power boundary values 0 and 30 are accepted", %{conn: conn} do
    for tx_power <- [0, 30] do
      conn = post_json(conn, %{tick: 0, tx_power: tx_power})

      assert conn.status == 200
      payload = Jason.decode!(conn.resp_body)
      assert is_number(payload["metrics"]["received_power"])
    end
  end

  test "the tx_power default matches explicit tx_power 10 exactly", %{conn: conn} do
    request = %{tick: 2, scenario: "orbit", seed: 42, noise_power: 0.05}
    default = conn |> post_json(request) |> decode_payload()
    explicit = conn |> post_json(Map.put(request, :tx_power, 10)) |> decode_payload()

    assert default["metrics"] == explicit["metrics"]
    assert default["dsp"] == explicit["dsp"]
  end

  test "invalid tx_power values return a bad request error", %{conn: conn} do
    for tx_power <- [-1, 31, 10.5, "10", nil] do
      conn = post_json(conn, %{tick: 0, tx_power: tx_power})

      assert conn.status == 400

      assert %{"error" => "tx_power must be an integer between 0 and 30"} =
               Jason.decode!(conn.resp_body)
    end
  end

  test "tx_power scales received power consistently in the link budget", %{conn: conn} do
    base = %{tick: 0, scenario: "open_field", noise_power: 0.0, link_budget: "normalized"}
    reference = conn |> post_json(Map.put(base, :tx_power, 10)) |> decode_payload()
    boosted = conn |> post_json(Map.put(base, :tx_power, 20)) |> decode_payload()
    cut = conn |> post_json(Map.put(base, :tx_power, 0)) |> decode_payload()

    # +10 dB multiplies signal power by 10; -10 dB divides it by 10. With zero
    # noise the metric is pure signal power (float32 rounding tolerance).
    rp = reference["metrics"]["received_power"]
    assert_in_delta boosted["metrics"]["received_power"], rp * 10.0, rp * 1.0e-4
    assert_in_delta cut["metrics"]["received_power"], rp / 10.0, rp * 1.0e-4
  end

  test "the link_budget default matches explicit absolute exactly", %{conn: conn} do
    request = %{tick: 2, scenario: "orbit", seed: 42, noise_power: 0.05}
    default = conn |> post_json(request) |> decode_payload()
    explicit = conn |> post_json(Map.put(request, :link_budget, "absolute")) |> decode_payload()

    normalized =
      conn |> post_json(Map.put(request, :link_budget, "normalized")) |> decode_payload()

    assert default["metrics"] == explicit["metrics"]
    assert default["dsp"] == explicit["dsp"]
    assert default["metrics"]["link_budget_mode"] == "absolute"
    assert normalized["metrics"]["link_budget_mode"] == "normalized"
  end

  test "link_budget physical selects the Friis terms", %{conn: conn} do
    base = %{tick: 0, scenario: "open_field", noise_power: 0.0, link_budget: "normalized"}

    normalized = conn |> post_json(base) |> decode_payload()
    physical = conn |> post_json(Map.put(base, :link_budget, "physical")) |> decode_payload()

    assert physical["metrics"]["link_budget_mode"] == "physical"
    # The wavelength term alone drops the 4 m open-field LOS by ~40 dB in
    # amplitude (16 dB in power) relative to the one-metre normalization.
    assert physical["metrics"]["received_power"] <
             normalized["metrics"]["received_power"] * 1.0e-3

    assert physical["metrics"]["fspl_db"] == normalized["metrics"]["fspl_db"]
  end

  test "link_budget absolute selects the Friis terms and adds the dBm metrics", %{conn: conn} do
    base = %{tick: 0, scenario: "open_field", noise_power: 0.0, sample_rate: 20_000_000}
    absolute = conn |> post_json(Map.put(base, :link_budget, "absolute")) |> decode_payload()

    metrics = absolute["metrics"]
    assert metrics["link_budget_mode"] == "absolute"
    assert_in_delta metrics["noise_power_dbm"], -95.9897, 5.0e-5
    assert is_number(metrics["received_power_dbm"])

    assert_in_delta metrics["snr_db"],
                    metrics["received_power_dbm"] - metrics["noise_power_dbm"],
                    1.0e-9

    assert is_list(metrics["path_received_power_dbm"])
    assert is_list(metrics["path_snr_db"])

    # The bandwidth defaults to the sample rate; an explicit value matches.
    explicit =
      conn
      |> post_json(
        base
        |> Map.put(:link_budget, "absolute")
        |> Map.put(:bandwidth_hz, 20_000_000)
      )
      |> decode_payload()

    assert explicit["metrics"]["noise_power_dbm"] == metrics["noise_power_dbm"]
  end

  test "invalid absolute-power params return a uniform bad request error", %{conn: conn} do
    for {field, value} <- [
          {"noise_figure_db", -1},
          {"noise_figure_db", 101},
          {"noise_figure_db", "5"},
          {"bandwidth_hz", 0},
          {"bandwidth_hz", 1.0e12 + 1.0},
          {"cable_loss_db", -1},
          {"cable_loss_db", 1001}
        ] do
      conn = post_json(conn, Map.put(%{tick: 0}, field, value))

      assert conn.status == 400
      assert %{"error" => error} = Jason.decode!(conn.resp_body)
      assert error =~ field
    end
  end

  test "invalid link_budget values return a uniform bad request error", %{conn: conn} do
    for link_budget <- ["bogus", "", "Normalized", 1, true, nil] do
      conn = post_json(conn, %{tick: 0, link_budget: link_budget})

      assert conn.status == 400

      assert %{"error" => "link_budget must be one of: normalized, physical, absolute"} =
               Jason.decode!(conn.resp_body)
    end
  end

  test "the antenna-gain default matches explicit 0 dBi exactly", %{conn: conn} do
    request = %{
      tick: 2,
      scenario: "open_field",
      seed: 42,
      noise_power: 0.0,
      link_budget: "physical"
    }

    default = conn |> post_json(request) |> decode_payload()

    explicit =
      conn
      |> post_json(Map.merge(request, %{tx_gain_dbi: 0, rx_gain_dbi: 0}))
      |> decode_payload()

    assert default["metrics"] == explicit["metrics"]
    assert default["dsp"] == explicit["dsp"]
  end

  test "antenna-gain boundary values -10 and 30 are accepted", %{conn: conn} do
    for {field, value} <- [
          {"tx_gain_dbi", -10},
          {"tx_gain_dbi", 30},
          {"rx_gain_dbi", -10},
          {"rx_gain_dbi", 30}
        ] do
      conn = post_json(conn, Map.put(%{tick: 0, link_budget: "physical"}, field, value))

      assert conn.status == 200
      payload = Jason.decode!(conn.resp_body)
      assert payload["metrics"][field] == value * 1.0
    end
  end

  test "antenna gains scale received power in physical mode", %{conn: conn} do
    base = %{tick: 0, scenario: "open_field", noise_power: 0.0, link_budget: "physical"}
    reference = conn |> post_json(base) |> decode_payload()

    boosted =
      conn
      |> post_json(Map.merge(base, %{tx_gain_dbi: 10, rx_gain_dbi: 10}))
      |> decode_payload()

    # +10 dBi at each end is +20 dB of antenna gain, i.e. 100x signal power.
    rp = reference["metrics"]["received_power"]
    assert_in_delta boosted["metrics"]["received_power"], rp * 100.0, rp * 1.0e-3
    assert boosted["metrics"]["tx_gain_dbi"] == 10.0
    assert boosted["metrics"]["rx_gain_dbi"] == 10.0
  end

  test "invalid antenna gains return a bad request error", %{conn: conn} do
    for {field, value} <- [
          {"tx_gain_dbi", -10.1},
          {"tx_gain_dbi", 30.1},
          {"tx_gain_dbi", "10"},
          {"rx_gain_dbi", -10.1},
          {"rx_gain_dbi", 30.1},
          {"rx_gain_dbi", nil}
        ] do
      conn = post_json(conn, Map.put(%{tick: 0}, field, value))

      assert conn.status == 400
      assert %{"error" => error} = Jason.decode!(conn.resp_body)
      assert error =~ field
    end
  end

  test "malformed JSON returns a bad request error", %{conn: conn} do
    conn = post_json(conn, "{not valid json")

    assert conn.status == 400
    assert %{"error" => "malformed JSON body"} = Jason.decode!(conn.resp_body)
  end

  test "malformed JSON on a percent-encoded simulation path returns a JSON error", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/%73imulate", "{not valid json")

    assert conn.status == 400
    assert %{"error" => "malformed JSON body"} = Jason.decode!(conn.resp_body)
    assert ["application/json" <> _] = get_resp_header(conn, "content-type")
  end

  test "a non-JSON content type returns a bad request error", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "text/plain")
      |> post("/api/simulate", Jason.encode!(%{tick: 0}))

    assert conn.status == 400
    assert %{"error" => "content type must be application/json"} = Jason.decode!(conn.resp_body)
  end

  test "unknown request fields are ignored", %{conn: conn} do
    conn = post_json(conn, %{tick: 0, unknown: "value", another: 123})

    assert conn.status == 200
    assert %{"tick" => 0} = Jason.decode!(conn.resp_body)
  end

  test "reserved request fields are rejected consistently", %{conn: conn} do
    for {field, value} <- [{"_method", "DELETE"}, {"_format", "csv"}, {"_foo", "value"}] do
      conn = post_json(conn, Map.put(%{tick: 0}, field, value))

      assert conn.status == 400
      assert %{"error" => "reserved field"} = Jason.decode!(conn.resp_body)
      assert ["application/json" <> _] = get_resp_header(conn, "content-type")
    end
  end

  test "query strings are rejected on the POST endpoint", %{conn: conn} do
    for query <- ["?tick=0", "?_format=html", "?_method=get", "?foo=bar"] do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/simulate" <> query, Jason.encode!(%{tick: 0}))

      assert conn.status == 400
      assert %{"error" => error} = Jason.decode!(conn.resp_body)
      assert error =~ "query parameters"
      assert ["application/json" <> _] = get_resp_header(conn, "content-type")
    end
  end

  test "a query tick cannot satisfy the required body field", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/simulate?tick=0", "{}")

    assert conn.status == 400
    assert %{"error" => error} = Jason.decode!(conn.resp_body)
    assert error =~ "query parameters"
  end

  test "reserved fields in the query string are rejected on GET", %{conn: conn} do
    conn = get(conn, "/api/simulate?_format=html")
    assert conn.status == 400
    assert %{"error" => "reserved field"} = Jason.decode!(conn.resp_body)
  end

  test "unknown API paths return a JSON 404", %{conn: conn} do
    conn = get(conn, "/api/missing")
    assert conn.status == 404
    assert %{"error" => "Not Found"} = Jason.decode!(conn.resp_body)
    assert ["application/json" <> _] = get_resp_header(conn, "content-type")
  end

  test "a wrong method on the simulation path returns a JSON error", %{conn: conn} do
    conn = get(conn, "/api/simulate")
    assert conn.status == 404
    assert %{"error" => "Not Found"} = Jason.decode!(conn.resp_body)
    assert ["application/json" <> _] = get_resp_header(conn, "content-type")
  end

  test "an unsupported non-HTML Accept header returns a JSON 406" do
    # RenderErrors renders the response and then reraises non-NoRouteError
    # exceptions, so ConnTest surfaces the raise; exercise the real test
    # server to assert what an actual client receives. json is the first
    # render_errors fallback format, so non-HTML API clients get JSON.
    {status, headers, body} =
      HttpTestClient.post_json(@port, "/api/simulate", Jason.encode!(%{tick: 0}), [
        {"accept", "application/xml"}
      ])

    assert status == 406
    assert {_, "application/json" <> _} = List.keyfind(headers, "content-type", 0)
    assert %{"error" => "Not Acceptable"} = Jason.decode!(body)
  end

  test "a browser Accept header still gets an HTML 406 error page" do
    {status, headers, _body} =
      HttpTestClient.post_json(@port, "/api/simulate", Jason.encode!(%{tick: 0}), [
        {"accept", "text/html"}
      ])

    assert status == 406
    assert {_, "text/html" <> _} = List.keyfind(headers, "content-type", 0)
  end

  test "an oversized body returns a JSON 413" do
    body = Jason.encode!(%{tick: 0, pad: String.duplicate("x", 8_400_000)})

    {status, headers, resp_body} =
      HttpTestClient.post_json(@port, "/api/simulate", body, [{"accept", "application/json"}])

    assert status == 413
    assert {_, "application/json" <> _} = List.keyfind(headers, "content-type", 0)
    assert %{"error" => error} = Jason.decode!(resp_body)
    assert is_binary(error)
  end

  defp decode_payload(conn), do: Jason.decode!(conn.resp_body)

  defp post_json(conn, payload) do
    body = if is_binary(payload), do: payload, else: Jason.encode!(payload)

    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/simulate", body)
  end
end
