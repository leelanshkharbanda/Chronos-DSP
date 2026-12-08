defmodule ChronosWeb.TimestepConsistencyTest do
  @moduledoc """
  The one timestep must be the same everywhere it is stated: the constant
  module, the glossary, the CSV export and the JSON simulation endpoint.
  """
  use ChronosWeb.ConnCase, async: false

  alias Chronos.Timestep

  @glossary_path Path.expand("../../GLOSSARY.md", __DIR__)
  @ticks 5

  test "GLOSSARY.md states the timestep from Chronos.Timestep" do
    glossary = File.read!(@glossary_path)
    seconds = :erlang.float_to_binary(Timestep.dt_seconds(), decimals: 1)

    assert glossary =~ "One simulation step advancing #{seconds} s of simulation time"
    assert glossary =~ "fixed at #{Timestep.tick_ms()} ms"
  end

  test "the CSV export advances one tick by the timestep", %{conn: conn} do
    conn =
      get(conn, "/api/export/metrics", %{
        "scenario" => "open_field",
        "seed" => "7",
        "ticks" => Integer.to_string(@ticks)
      })

    assert conn.status == 200
    [_header, row] = String.split(conn.resp_body, "\n", trim: true)
    [_tick, time_s | _rest] = String.split(row, ",")

    assert String.to_float(time_s) == @ticks * Timestep.dt_seconds()
  end

  test "the JSON simulation endpoint advances one tick by the timestep", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/simulate", Jason.encode!(%{tick: @ticks, scenario: "open_field"}))

    assert conn.status == 200
    payload = Jason.decode!(conn.resp_body)

    assert payload["tick"] == @ticks
    assert payload["time_s"] == @ticks * Timestep.dt_seconds()
  end

  test "history rows advance one tick by the timestep", %{conn: conn} do
    conn =
      get(conn, "/api/export/history", %{
        "scenario" => "open_field",
        "seed" => "7",
        "from" => "0",
        "to" => "3",
        "step" => "1"
      })

    assert conn.status == 200
    [_header | rows] = String.split(conn.resp_body, "\n", trim: true)

    times =
      Enum.map(rows, fn row ->
        [_tick, time_s | _rest] = String.split(row, ",")
        String.to_float(time_s)
      end)

    assert Enum.map(times, &Float.round(&1, 6)) ==
             Enum.map(0..3, &Float.round(&1 * Timestep.dt_seconds(), 6))
  end
end
