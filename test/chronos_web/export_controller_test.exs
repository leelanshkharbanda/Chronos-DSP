defmodule ChronosWeb.ExportControllerTest do
  use ChronosWeb.ConnCase, async: false

  alias Chronos.Export
  alias Chronos.Scenario
  alias Chronos.SimFrame

  @samples_header "index,re,im"
  @metrics_header "tick,time_s,rx_id,path_count,received_power,ber"
  @metrics_v2_header @metrics_header <>
                       ",link_budget_mode,fspl_db,tx_gain_dbi,rx_gain_dbi"
  @metrics_v3_header @metrics_v2_header <> ",rx_power_dbm,noise_power_dbm,snr_db"

  test "metrics endpoint returns the full expected CSV body", %{conn: conn} do
    conn =
      get(conn, "/api/export/metrics", %{
        "scenario" => "open_field",
        "seed" => "7",
        "ticks" => "3"
      })

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["text/csv; charset=utf-8"]

    assert get_resp_header(conn, "content-disposition") == [
             ~s(attachment; filename="metrics.csv")
           ]

    assert conn.resp_body == expected_metrics_csv("open_field", 7, 3)
  end

  test "version defaults to 3 and version=3 is byte-identical", %{conn: conn} do
    params = %{"scenario" => "open_field", "seed" => "7", "ticks" => "3"}

    default = get(conn, "/api/export/metrics", params)
    explicit = get(conn, "/api/export/metrics", Map.put(params, "version", "3"))

    assert default.status == 200
    assert explicit.status == 200
    assert explicit.resp_body == default.resp_body
    assert hd(String.split(default.resp_body, "\n")) == @metrics_v3_header
  end

  test "explicit version=1 returns the legacy columns", %{conn: conn} do
    params = %{"scenario" => "open_field", "seed" => "7", "ticks" => "3"}

    default = get(conn, "/api/export/metrics", params)
    v1 = get(conn, "/api/export/metrics", Map.put(params, "version", "1"))

    assert v1.status == 200
    assert hd(String.split(v1.resp_body, "\n")) == @metrics_header

    [_v1_header, v1_row] = String.split(v1.resp_body, "\n", trim: true)
    [_v3_header, v3_row] = String.split(default.resp_body, "\n", trim: true)
    assert String.starts_with?(v3_row, v1_row <> ",")
  end

  test "version=2 appends link-budget columns matching SimFrame metrics", %{conn: conn} do
    params = %{"scenario" => "open_field", "seed" => "7", "ticks" => "3"}

    v1 = get(conn, "/api/export/metrics", Map.put(params, "version", "1"))
    v2 = get(conn, "/api/export/metrics", Map.put(params, "version", "2"))

    assert v2.status == 200
    [_v1_header, v1_row] = String.split(v1.resp_body, "\n", trim: true)
    [v2_header, v2_row] = String.split(v2.resp_body, "\n", trim: true)

    assert v2_header == @metrics_v2_header
    assert String.starts_with?(v2_row, v1_row <> ",")

    appended =
      v2_row
      |> String.replace_prefix(v1_row <> ",", "")
      |> String.split(",")

    assert appended == expected_link_fields("open_field", 7, 3)
  end

  test "version=3 appends rx/noise/SNR columns matching SimFrame metrics", %{conn: conn} do
    params = %{"scenario" => "open_field", "seed" => "7", "ticks" => "3"}

    v2 = get(conn, "/api/export/metrics", Map.put(params, "version", "2"))
    v3 = get(conn, "/api/export/metrics", Map.put(params, "version", "3"))

    assert v3.status == 200
    [_v2_header, v2_row] = String.split(v2.resp_body, "\n", trim: true)
    [v3_header, v3_row] = String.split(v3.resp_body, "\n", trim: true)

    assert v3_header == @metrics_v3_header
    assert String.starts_with?(v3_row, v2_row <> ",")

    appended =
      v3_row
      |> String.replace_prefix(v2_row <> ",", "")
      |> String.split(",")

    assert appended == expected_power_fields("open_field", 7, 3)
  end

  test "history version=2 keeps the legacy prefix on every row", %{conn: conn} do
    params = %{
      "scenario" => "open_field",
      "seed" => "7",
      "from" => "0",
      "to" => "6",
      "step" => "2"
    }

    v1 = get(conn, "/api/export/history", Map.put(params, "version", "1"))
    v2 = get(conn, "/api/export/history", Map.put(params, "version", "2"))

    assert v2.status == 200
    v1_rows = String.split(v1.resp_body, "\n", trim: true)
    v2_rows = String.split(v2.resp_body, "\n", trim: true)

    assert hd(v2_rows) == @metrics_v2_header
    assert length(v2_rows) == length(v1_rows)
    assert length(v2_rows) - 1 == 4

    for {v1_row, v2_row} <- Enum.zip(tl(v1_rows), tl(v2_rows)) do
      assert String.starts_with?(v2_row, v1_row <> ",")
    end
  end

  test "invalid version returns a JSON error on metrics and history", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history"],
        version <- ["0", "4", "abc", "1.5"] do
      response = get(conn, path, %{"version" => version})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "version"
      assert error =~ "1 and 3"
    end
  end

  test "statistical_tdl exports use the default delay scale", %{conn: conn} do
    conn =
      get(conn, "/api/export/metrics", %{
        "scenario" => "statistical_tdl",
        "seed" => "7",
        "ticks" => "3"
      })

    assert conn.status == 200
    assert conn.resp_body == expected_metrics_csv("statistical_tdl", 7, 3)

    samples =
      build_conn()
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/samples", %{
        "scenario" => "statistical_tdl",
        "seed" => "7",
        "limit" => "8"
      })

    assert samples.status == 200
    assert length(String.split(samples.resp_body, "\n", trim: true)) == 9
  end

  test "high-rate sample_rate is accepted by every export endpoint", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"] do
      response = get(conn, path, %{"sample_rate" => "100000000"})
      assert response.status == 200
      assert ["text/csv; charset=utf-8"] = get_resp_header(response, "content-type")
    end
  end

  test "sample_rate changes the exported samples", %{conn: conn} do
    export = fn sample_rate ->
      conn
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/samples", %{
        "scenario" => "statistical_tdl",
        "seed" => "7",
        "limit" => "8",
        "sample_rate" => sample_rate
      })
      |> Map.fetch!(:resp_body)
    end

    # Same seed and scenario: only the tap resolution changes.
    assert export.("48000") != export.("100000000")
  end

  test "invalid sample_rate returns a JSON error on every export endpoint", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"],
        sample_rate <- ["0", "-1", "999", "100000001", "abc"] do
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get(path, %{"sample_rate" => sample_rate})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "sample_rate"
    end
  end

  test "samples endpoint returns the requested rows with an exact first row", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/samples", %{
        "scenario" => "open_field",
        "seed" => "7",
        "ticks" => "2",
        "limit" => "16",
        "link_budget" => "normalized"
      })

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["text/csv; charset=utf-8"]

    assert get_resp_header(conn, "content-disposition") == [
             ~s(attachment; filename="samples.csv")
           ]

    rows = String.split(conn.resp_body, "\n", trim: true)
    assert hd(rows) == @samples_header
    assert length(rows) - 1 == 16

    assert hd(tl(rows)) == "0,-0.080927,-0.051775"
  end

  test "ticks changes the exported simulation time", %{conn: conn} do
    zero = get(conn, "/api/export/metrics", %{"ticks" => "0"})
    three = get(conn, "/api/export/metrics", %{"ticks" => "3"})

    zero_time = metric_time(zero.resp_body)
    three_time = metric_time(three.resp_body)

    assert zero_time == "0.000000"
    assert three_time == "0.300000"
    assert zero_time != three_time
  end

  test "invalid ticks values return JSON errors", %{conn: conn} do
    for ticks <- ["abc", "-1", "100001"] do
      response = get(conn, "/api/export/metrics", %{"ticks" => ticks})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "ticks"
      assert error =~ "100000"
    end
  end

  test "invalid scenario returns a JSON error", %{conn: conn} do
    response = get(conn, "/api/export/metrics", %{"scenario" => "unknown"})

    assert response.status == 400
    assert ["application/json" <> _] = get_resp_header(response, "content-type")
    assert %{"error" => error} = Jason.decode!(response.resp_body)
    assert error =~ "scenario"
  end

  test "invalid sample limits return JSON errors", %{conn: conn} do
    for limit <- ["0", "513"] do
      response = get(conn, "/api/export/samples", %{"limit" => limit})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "limit"
    end
  end

  test "invalid seed returns a JSON error", %{conn: conn} do
    for seed <- ["-1", "4294967296"] do
      response = get(conn, "/api/export/metrics", %{"seed" => seed})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "seed"
      assert error =~ "4294967295"
    end
  end

  test "invalid tx_power returns a JSON error on every export endpoint", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"],
        tx_power <- ["-1", "31", "10.5", "abc"] do
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get(path, %{"tx_power" => tx_power})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "tx_power"
      assert error =~ "30"
    end
  end

  test "explicit tx_power 10 keeps the golden samples row", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/samples", %{
        "scenario" => "open_field",
        "seed" => "7",
        "ticks" => "2",
        "limit" => "16",
        "tx_power" => "10",
        "link_budget" => "normalized"
      })

    assert conn.status == 200
    rows = String.split(conn.resp_body, "\n", trim: true)
    assert hd(tl(rows)) == "0,-0.080927,-0.051775"
  end

  test "tx_power scales exported metrics and samples", %{conn: conn} do
    powers =
      for tx_power <- ["0", "10", "30"] do
        response =
          get(conn, "/api/export/metrics", %{
            "scenario" => "open_field",
            "seed" => "7",
            "tx_power" => tx_power
          })

        assert response.status == 200
        [_header, row] = String.split(response.resp_body, "\n", trim: true)
        row |> String.split(",") |> Enum.at(4) |> String.to_float()
      end

    assert powers == Enum.sort(powers)
    assert hd(powers) < List.last(powers)

    # The first rendered sample is noise-only (the fractional path delay gives
    # the signal zero weight at n=0), so the golden row survives any tx_power;
    # the second sample carries signal and must scale.
    samples_at = fn tx_power ->
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get("/api/export/samples", %{
          "scenario" => "open_field",
          "seed" => "7",
          "ticks" => "2",
          "limit" => "16",
          "tx_power" => tx_power,
          "link_budget" => "normalized"
        })

      assert response.status == 200
      String.split(response.resp_body, "\n", trim: true)
    end

    default_rows = samples_at.("10")
    boosted_rows = samples_at.("30")

    assert hd(tl(default_rows)) == "0,-0.080927,-0.051775"
    assert hd(tl(boosted_rows)) == "0,-0.080927,-0.051775"
    refute Enum.at(default_rows, 2) == Enum.at(boosted_rows, 2)
  end

  test "history rows match single-frame metrics at the same tx_power", %{conn: conn} do
    history =
      conn
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/history", %{
        "scenario" => "open_field",
        "seed" => "7",
        "from" => "1",
        "to" => "2",
        "step" => "1",
        "tx_power" => "20"
      })

    assert history.status == 200
    rows = history.resp_body |> String.split("\n", trim: true) |> tl()

    for {row, tick} <- Enum.zip(rows, [1, 2]) do
      single =
        get(conn, "/api/export/metrics", %{
          "scenario" => "open_field",
          "seed" => "7",
          "ticks" => Integer.to_string(tick),
          "tx_power" => "20"
        })

      [_header, single_row] = String.split(single.resp_body, "\n", trim: true)
      assert row == single_row
    end
  end

  test "maximum ticks and seed values are accepted", %{conn: conn} do
    response =
      get(conn, "/api/export/metrics", %{
        "seed" => "4294967295",
        "ticks" => "100000"
      })

    assert response.status == 200
  end

  test "history exports one row per sampled tick", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/history", %{
        "scenario" => "open_field",
        "seed" => "7",
        "from" => "0",
        "to" => "6",
        "step" => "2"
      })

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["text/csv; charset=utf-8"]

    assert get_resp_header(conn, "content-disposition") == [
             ~s(attachment; filename="history.csv")
           ]

    rows = String.split(conn.resp_body, "\n", trim: true)
    assert hd(rows) == @metrics_v3_header
    assert length(rows) - 1 == 4
    ticks = Enum.map(tl(rows), fn row -> row |> String.split(",") |> hd() end)
    assert ticks == ["0.000000", "2.000000", "4.000000", "6.000000"]
  end

  test "history rows match independently stepped single-frame metrics", %{conn: conn} do
    history =
      get(conn, "/api/export/history", %{
        "scenario" => "open_field",
        "seed" => "7",
        "from" => "1",
        "to" => "3",
        "step" => "1"
      })

    assert history.status == 200
    rows = history.resp_body |> String.split("\n", trim: true) |> tl()

    for {row, tick} <- Enum.zip(rows, [1, 2, 3]) do
      single =
        get(conn, "/api/export/metrics", %{
          "scenario" => "open_field",
          "seed" => "7",
          "ticks" => Integer.to_string(tick)
        })

      [_header, single_row] = String.split(single.resp_body, "\n", trim: true)
      assert row == single_row
    end
  end

  test "history defaults produce a bounded multi-row export", %{conn: conn} do
    response = get(conn, "/api/export/history", %{})

    assert response.status == 200
    rows = String.split(response.resp_body, "\n", trim: true)
    assert length(rows) - 1 == 101
  end

  test "history accepts a single tick when from equals to", %{conn: conn} do
    response = get(conn, "/api/export/history", %{"from" => "4", "to" => "4"})

    assert response.status == 200
    rows = String.split(response.resp_body, "\n", trim: true)
    assert length(rows) - 1 == 1
    assert hd(tl(rows)) |> String.split(",") |> hd() == "4.000000"
  end

  test "history rejects to below from", %{conn: conn} do
    response = get(conn, "/api/export/history", %{"from" => "5", "to" => "2"})

    assert response.status == 400
    assert %{"error" => error} = Jason.decode!(response.resp_body)
    assert error =~ "to must be greater than or equal to from"
  end

  test "history rejects ranges exceeding the row cap", %{conn: conn} do
    response =
      get(conn, "/api/export/history", %{"from" => "0", "to" => "100000", "step" => "1"})

    assert response.status == 400
    assert %{"error" => error} = Jason.decode!(response.resp_body)
    assert error =~ "1000"
  end

  test "export endpoints are CSV-only and reject a JSON Accept header", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"] do
      error =
        assert_raise Phoenix.NotAcceptableError, fn ->
          conn
          |> put_req_header("accept", "application/json")
          |> get(path)
        end

      assert error.plug_status == 406
    end
  end

  test "health endpoints retain JSON-only content negotiation", %{conn: conn} do
    for path <- ["/healthz", "/readyz"] do
      error =
        assert_raise Phoenix.NotAcceptableError, fn ->
          conn
          |> put_req_header("accept", "text/csv")
          |> get(path)
        end

      assert error.plug_status == 406
    end
  end

  defp metric_time(body) do
    [_header, row] = String.split(body, "\n", trim: true)
    [_tick, time_s | _rest] = String.split(row, ",")
    time_s
  end

  test "noise_power changes metrics and samples in normalized mode", %{conn: conn} do
    base = %{
      "scenario" => "open_field",
      "seed" => "7",
      "ticks" => "2",
      "link_budget" => "normalized"
    }

    metrics_at = fn noise_power ->
      response =
        get(conn, "/api/export/metrics", Map.put(base, "noise_power", noise_power))

      assert response.status == 200
      [_header, row] = String.split(response.resp_body, "\n", trim: true)
      row |> String.split(",") |> Enum.at(4) |> String.to_float()
    end

    assert metrics_at.("0.0") != metrics_at.("1.0")

    samples_at = fn noise_power ->
      conn
      |> put_req_header("accept", "text/csv")
      |> get(
        "/api/export/samples",
        base |> Map.put("noise_power", noise_power) |> Map.put("limit", "16")
      )
      |> Map.fetch!(:resp_body)
    end

    assert samples_at.("0.0") != samples_at.("1.0")
  end

  test "invalid noise_power returns a JSON error on every export endpoint", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"],
        noise_power <- ["-0.1", "1.1", "abc"] do
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get(path, %{"noise_power" => noise_power})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "noise_power"
    end
  end

  test "delay_scale changes statistical samples and is rejected elsewhere", %{conn: conn} do
    base = %{
      "scenario" => "statistical_tdl",
      "seed" => "7",
      "limit" => "8"
    }

    samples_at = fn delay_scale ->
      conn
      |> put_req_header("accept", "text/csv")
      |> get("/api/export/samples", Map.put(base, "delay_scale", delay_scale))
      |> Map.fetch!(:resp_body)
    end

    assert samples_at.("1.0") != samples_at.("10.0")

    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"] do
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get(path, %{"scenario" => "open_field", "delay_scale" => "2.0"})

      assert response.status == 400
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "delay_scale"
    end
  end

  test "invalid delay_scale returns a JSON error on statistical exports", %{conn: conn} do
    for path <- ["/api/export/metrics", "/api/export/history", "/api/export/samples"],
        delay_scale <- ["0.05", "1001", "abc"] do
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get(path, %{"scenario" => "statistical_tdl", "delay_scale" => delay_scale})

      assert response.status == 400
      assert ["application/json" <> _] = get_resp_header(response, "content-type")
      assert %{"error" => error} = Jason.decode!(response.resp_body)
      assert error =~ "delay_scale"
    end
  end

  test "non-statistical exports succeed without delay_scale", %{conn: conn} do
    for {path, params} <- [
          {"/api/export/metrics", %{"scenario" => "open_field"}},
          {"/api/export/history", %{"scenario" => "open_field"}},
          {"/api/export/samples", %{"scenario" => "open_field"}}
        ] do
      response =
        conn
        |> put_req_header("accept", "text/csv")
        |> get(path, params)

      assert response.status == 200
    end
  end

  test "tx_power sensitivity is live on v3 rx_power_dbm", %{conn: conn} do
    base = %{"scenario" => "open_field", "seed" => "7", "ticks" => "3"}

    rx_at = fn tx_power ->
      response = get(conn, "/api/export/metrics", Map.put(base, "tx_power", tx_power))
      assert response.status == 200
      [_header, row] = String.split(response.resp_body, "\n", trim: true)
      fields = String.split(row, ",")
      # v3 columns: rx_power_dbm is field 10, snr_db is field 12.
      {Enum.at(fields, 10), Enum.at(fields, 12)}
    end

    {rx10, snr10} = rx_at.("10")
    {rx30, _snr30} = rx_at.("30")

    assert rx10 != ""
    assert rx30 != ""
    assert String.to_float(rx30) > String.to_float(rx10)
    assert snr10 != ""
  end

  test "non-absolute v3 rows emit empty power fields", %{conn: conn} do
    response =
      get(conn, "/api/export/metrics", %{
        "scenario" => "open_field",
        "seed" => "7",
        "ticks" => "3",
        "link_budget" => "normalized"
      })

    assert response.status == 200
    [_header, row] = String.split(response.resp_body, "\n", trim: true)
    assert String.ends_with?(row, ",,,")
  end

  test "version=2 forwards link_budget and antenna gains on metrics, history, and samples", %{
    conn: conn
  } do
    params = %{
      "scenario" => "open_field",
      "seed" => "7",
      "ticks" => "3",
      "link_budget" => "physical",
      "tx_gain_dbi" => "6.0",
      "rx_gain_dbi" => "-3.0",
      "version" => "2"
    }

    resp = get(conn, "/api/export/metrics", params)
    assert resp.status == 200
    assert resp.resp_body =~ ",physical,"
    assert resp.resp_body =~ ",6.000000,-3.000000\n"

    bad = get(conn, "/api/export/metrics", Map.put(params, "link_budget", "bogus"))
    assert bad.status == 400
    bad_gain = get(conn, "/api/export/samples", Map.put(params, "tx_gain_dbi", "999"))
    assert bad_gain.status == 400
  end

  defp stepped_sim_world(scenario, ticks) do
    Enum.reduce(1..ticks//1, Scenario.world(scenario), fn _tick, current ->
      Scenario.step(current, scenario, 0.1)
    end)
  end

  defp default_channel_opts do
    [
      sample_rate: 48_000.0,
      model_version: "chronos-propagation-1",
      noise_power: 0.01,
      delay_scale: 1.0,
      tx_power: 10,
      link_budget: ChronosWeb.ApiParams.default_link_budget(),
      tx_gain_dbi: ChronosWeb.ApiParams.default_antenna_gain(),
      rx_gain_dbi: ChronosWeb.ApiParams.default_antenna_gain(),
      noise_figure_db: Scenario.absolute_noise_opts()[:noise_figure_db],
      bandwidth_hz: Scenario.absolute_noise_opts()[:bandwidth_hz],
      cable_loss_db: Chronos.Channel.Physics.default_cable_loss_db()
    ]
  end

  defp expected_link_fields(scenario, seed, ticks) do
    world = stepped_sim_world(scenario, ticks)

    metrics =
      SimFrame.metrics(
        world,
        [tick: ticks, seed: seed] ++ default_channel_opts() ++ Scenario.channel_opts(scenario)
      )

    [
      metrics.link_budget_mode,
      format_metric(metrics.fspl_db),
      format_metric(metrics.tx_gain_dbi),
      format_metric(metrics.rx_gain_dbi)
    ]
  end

  defp expected_power_fields(scenario, seed, ticks) do
    case expected_link_fields(scenario, seed, ticks) do
      [mode | _] when mode != "absolute" ->
        ["", "", ""]

      _ ->
        world = stepped_sim_world(scenario, ticks)

        metrics =
          SimFrame.metrics(
            world,
            [tick: ticks, seed: seed] ++ default_channel_opts() ++ Scenario.channel_opts(scenario)
          )

        rx_dbm = 10.0 + 10.0 * :math.log10(metrics.received_power)
        noise_dbm = metrics.noise_power_dbm

        [
          to_string(rx_dbm),
          to_string(noise_dbm),
          to_string(rx_dbm - noise_dbm)
        ]
    end
  end

  defp format_metric(value), do: :erlang.float_to_binary(value * 1.0, decimals: 6)

  defp expected_metrics_csv(scenario, seed, ticks) do
    world = stepped_sim_world(scenario, ticks)

    frame =
      SimFrame.from_world(
        world,
        [tick: ticks, seed: seed] ++ default_channel_opts() ++ Scenario.channel_opts(scenario)
      )

    metric = Map.merge(frame.metrics, %{tick: frame.tick, time_s: frame.time_s})
    Export.metrics_csv([metric], 3)
  end
end
