defmodule ChronosWeb.ApiSocketTest do
  @moduledoc """
  Raw WebSocket streaming protocol: subscribe/frame/stop lifecycle, structured
  errors, backpressure-safe tick scheduling, and session-down close frames.

  The first half drives the `Phoenix.Socket.Transport` callbacks directly; the
  integration tests open a real socket against the endpoint on port 4001.
  """

  use ExUnit.Case, async: false

  alias Chronos.RateLimit
  alias ChronosWeb.ApiSocket
  alias ChronosWeb.RateLimitPlug
  alias ChronosWeb.WebSocketClient

  @port 4001

  setup do
    Chronos.TestHelpers.reset_rate_limit_on_exit()
  end

  defp connected_state do
    connect_info = %{
      peer_data: %{address: {127, 0, 0, 1}, port: 1234},
      x_headers: []
    }

    {:ok, state} = ApiSocket.connect(%{connect_info: connect_info})
    {:ok, state} = ApiSocket.init(state)
    state
  end

  defp subscribe(state, params \\ %{}) do
    message =
      %{"op" => "subscribe", "tick_ms" => 20}
      |> Map.merge(params)
      |> Jason.encode!()

    {:reply, :ok, {:text, ack}, state} = ApiSocket.handle_in({message, []}, state)
    {Jason.decode!(ack), state}
  end

  defp next_frame(state) do
    {:push, {:text, payload}, state} = ApiSocket.handle_info(:tick, state)
    {Jason.decode!(payload), state}
  end

  defp stop(state) do
    {:reply, :ok, {:text, payload}, state} =
      ApiSocket.handle_in({Jason.encode!(%{op: "stop"}), []}, state)

    {Jason.decode!(payload), state}
  end

  defp error(state, message) do
    {:reply, :ok, {:text, payload}, state} = ApiSocket.handle_in({message, []}, state)
    {Jason.decode!(payload), state}
  end

  test "versioned frames expose DSP attribution without changing legacy frames" do
    for version <- [%{}, %{"settings_version" => 1}] do
      {_ack, state} = subscribe(connected_state(), Map.put(version, "scenario", "open_field"))
      {frame, state} = next_frame(state)
      {_reply, _state} = stop(state)

      if version == %{} do
        refute Map.has_key?(frame, "model_version")
        refute Map.has_key?(frame, "display_path_sets")
        refute Map.has_key?(frame["metrics"], "dsp_path_set")
      else
        assert frame["model_version"] == Chronos.Project.model_version()
        assert frame["engine"]["engine"] == frame["metrics"]["radio"]["engine"]
        assert [%{"receiver_id" => "rx1", "cap" => 64}] = frame["display_path_sets"]
        assert %{"receiver_id" => "rx1", "cap" => 32} = frame["metrics"]["dsp_path_set"]
      end
    end
  end

  test "connect records the client IP and init sets up empty session state" do
    state = connected_state()

    assert state.ip == {127, 0, 0, 1}
    assert state.session == nil
    assert state.timer == nil
  end

  test "subscribe acks, then streams SimFrame JSON frames" do
    state = connected_state()
    {ack, state} = subscribe(state)

    assert ack["type"] == "subscribed"
    assert ack["scenario"] == "orbit"
    assert ack["tick_ms"] == 20
    assert is_binary(ack["session_id"])

    {frame, state} = next_frame(state)

    assert frame["type"] == "frame"
    assert frame["tick"] == 0
    assert is_map(frame["metrics"])
    assert is_map(frame["dsp"])
    assert is_list(frame["nodes"])
    assert is_list(frame["walls"])
    assert is_list(frame["paths"])

    {frame, state} = next_frame(state)
    assert frame["tick"] == 1

    {stopped, _state} = stop(state)
    assert stopped == %{"type" => "stopped"}
  end

  describe "subscribe option parity with POST /api/simulate" do
    test "defaults fill every option in the ack" do
      state = connected_state()
      {ack, state} = subscribe(state)

      assert ack["seed"] == ChronosWeb.ApiParams.default_seed()
      assert ack["sample_rate"] == ChronosWeb.ApiParams.default_sample_rate()
      assert ack["noise_power"] == 0.01
      assert ack["tx_power"] == ChronosWeb.ApiParams.default_tx_power()
      assert ack["link_budget"] == "absolute"
      assert ack["tx_gain_dbi"] == ChronosWeb.ApiParams.default_antenna_gain()
      assert ack["rx_gain_dbi"] == ChronosWeb.ApiParams.default_antenna_gain()
      assert ack["noise_figure_db"] == ChronosWeb.ApiParams.default_noise_figure_db()
      assert ack["bandwidth_hz"] == ChronosWeb.ApiParams.default_sample_rate()
      assert ack["cable_loss_db"] == ChronosWeb.ApiParams.default_cable_loss_db()
      assert ack["delay_scale"] == ChronosWeb.ApiParams.default_delay_scale()
      assert ack["max_bounces"] == ChronosWeb.ApiParams.default_max_bounces()
      assert ack["diffraction_model"] == "knife_edge"
      assert ack["channel_model"] == "geometric"

      {_stopped, _state} = stop(state)
    end

    test "explicit options round-trip into the ack and the first frame" do
      state = connected_state()

      {ack, state} =
        subscribe(state, %{
          "scenario" => "orbit",
          "seed" => 7,
          "sample_rate" => 10_000_000,
          "noise_power" => 0.05,
          "tx_power" => 20,
          "link_budget" => "normalized",
          "tx_gain_dbi" => 5.0,
          "rx_gain_dbi" => -2.5,
          "noise_figure_db" => 9.0,
          "bandwidth_hz" => 20_000_000,
          "cable_loss_db" => 4.5,
          "max_bounces" => 1,
          "diffraction_model" => "utd",
          "channel_model" => "geometric"
        })

      assert ack["seed"] == 7
      assert ack["sample_rate"] == 10_000_000.0
      assert ack["noise_power"] == 0.05
      assert ack["tx_power"] == 20
      assert ack["link_budget"] == "normalized"
      assert ack["tx_gain_dbi"] == 5.0
      assert ack["rx_gain_dbi"] == -2.5
      assert ack["noise_figure_db"] == 9.0
      assert ack["bandwidth_hz"] == 20_000_000.0
      assert ack["cable_loss_db"] == 4.5
      assert ack["max_bounces"] == 1
      assert ack["diffraction_model"] == "utd"
      assert ack["channel_model"] == "geometric"

      {frame, state} = next_frame(state)
      assert frame["sample_rate"] == 10_000_000.0
      assert frame["metrics"]["link_budget_mode"] == "normalized"
      assert frame["metrics"]["tx_gain_dbi"] == 5.0
      assert frame["metrics"]["rx_gain_dbi"] == -2.5
      # max_bounces: 1 admits no second-order reflection paths.
      assert Enum.all?(frame["paths"], &(&1["bounces"] <= 1))

      {_stopped, _state} = stop(state)
    end

    test "bandwidth defaults to the requested sample rate, not the global default" do
      state = connected_state()
      {ack, state} = subscribe(state, %{"sample_rate" => 48_000})

      assert ack["bandwidth_hz"] == 48_000.0

      {_stopped, _state} = stop(state)
    end

    test "invalid new options are rejected before a session starts" do
      state = connected_state()

      invalid = [
        %{"link_budget" => "bogus"},
        %{"tx_gain_dbi" => 31.0},
        %{"rx_gain_dbi" => -11.0},
        %{"noise_figure_db" => 101.0},
        %{"bandwidth_hz" => 0},
        %{"cable_loss_db" => -1},
        %{"max_bounces" => 0},
        %{"max_bounces" => 5},
        %{"max_bounces" => 100},
        %{"max_bounces" => 1.5},
        %{"diffraction_model" => "bogus"},
        %{"channel_model" => "bogus"},
        %{"channel_model" => "statistical:bogus"},
        %{"sample_rate" => "48000"},
        %{"tx_power" => 31}
      ]

      for params <- invalid do
        {resp, state} = error(state, Jason.encode!(Map.put(params, "op", "subscribe")))
        assert resp["code"] == "invalid_subscribe", inspect(params)
        assert state.session == nil
      end
    end

    test "delay_scale is accepted only with the statistical_tdl scenario" do
      state = connected_state()

      {resp, state} =
        error(state, Jason.encode!(%{"op" => "subscribe", "delay_scale" => 2.0}))

      assert resp["code"] == "invalid_subscribe"
      assert resp["message"] =~ "delay_scale"

      {ack, state} =
        subscribe(state, %{
          "scenario" => "statistical_tdl",
          "delay_scale" => 2.0
        })

      assert ack["type"] == "subscribed"
      assert ack["delay_scale"] == 2.0
      # A bare statistical_tdl subscribe implies the scenario channel, so
      # the ack reports the effective model (same as POST /api/simulate).
      assert ack["channel_model"] == "statistical:indoor_a"

      {frame, state} = next_frame(state)
      assert Enum.all?(frame["paths"], &(&1["kind"] == "statistical"))

      {_stopped, _state} = stop(state)
    end

    test "an explicit statistical channel model replaces the geometric paths" do
      state = connected_state()

      {ack, state} =
        subscribe(state, %{
          "scenario" => "orbit",
          "channel_model" => "statistical:pedestrian_a"
        })

      assert ack["channel_model"] == "statistical:pedestrian_a"

      {frame, state} = next_frame(state)
      assert length(frame["paths"]) == 4
      assert Enum.all?(frame["paths"], &(&1["kind"] == "statistical"))

      {_stopped, _state} = stop(state)
    end

    test "cable loss shifts the absolute received power decibel-for-decibel" do
      state = connected_state()

      {_ack, state} =
        subscribe(state, %{"link_budget" => "absolute", "cable_loss_db" => 2.0})

      {frame_lo, state} = next_frame(state)
      {_stopped, state} = stop(state)

      {ack, state} =
        subscribe(state, %{"link_budget" => "absolute", "cable_loss_db" => 10.0})

      assert ack["cable_loss_db"] == 10.0

      {frame_hi, state} = next_frame(state)
      assert frame_hi["metrics"]["link_budget_mode"] == "absolute"
      assert frame_lo["metrics"]["noise_power_dbm"] == frame_hi["metrics"]["noise_power_dbm"]

      assert_in_delta frame_hi["metrics"]["received_power_dbm"],
                      frame_lo["metrics"]["received_power_dbm"] - 8.0,
                      1.0e-6

      {_stopped, _state} = stop(state)
    end
  end

  test "a malformed subscribe is a structured error and does not start a session" do
    state = connected_state()

    {error, state} = error(state, ~s({"op":"subscribe","scenario":"nope"}))
    assert error["type"] == "error"
    assert error["code"] == "invalid_subscribe"
    assert state.session == nil

    {error, state} = error(state, ~s({"op":"subscribe","tick_ms":1}))
    assert error["code"] == "invalid_subscribe"

    {error, state} = error(state, ~s({"op":"subscribe","wat":true}))
    assert error["code"] == "invalid_subscribe"

    {error, _state} = error(state, "not json")
    assert error["code"] == "invalid_json"
  end

  test "unknown and missing ops are structured errors" do
    state = connected_state()

    {error, state} = error(state, ~s({"op":"nope"}))
    assert error["code"] == "unknown_op"

    {error, state} = error(state, ~s({"wat":true}))
    assert error["code"] == "missing_op"

    {error, _state} = error(state, ~s({"op":"stop"}))
    assert error["code"] == "not_subscribed"
  end

  test "a second subscribe on a live session is rejected" do
    state = connected_state()
    {_ack, state} = subscribe(state)

    {error, state} = error(state, ~s({"op":"subscribe"}))

    assert error["code"] == "already_subscribed"
    {_stopped, _state} = stop(state)
  end

  test "a session down pushes a close frame and then stops the socket" do
    state = connected_state()
    {_ack, state} = subscribe(state)
    %{session: pid, monitor: ref} = state

    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 1_000

    {:push, {:text, payload}, state} =
      ApiSocket.handle_info({:DOWN, ref, :process, pid, :killed}, state)

    assert %{"type" => "closed", "reason" => "session_down"} = Jason.decode!(payload)
    assert state.session == nil
    assert {:stop, :normal, _state} = ApiSocket.handle_info(:close, state)
  end

  test "terminate stops the owned session" do
    state = connected_state()
    {_ack, state} = subscribe(state)
    pid = state.session

    assert :ok = ApiSocket.terminate(:normal, state)
    refute Process.alive?(pid)
  end

  test "connect is rate limited per IP" do
    Application.put_env(
      :chronos,
      :rate_limit,
      RateLimitPlug.config()
      |> Map.put(:ws_connect, 1)
      |> Map.put(:ws_connect_global, 100)
      |> Map.to_list()
    )

    RateLimit.reset()
    connect_info = %{peer_data: %{address: {203, 0, 113, 1}, port: 1}, x_headers: []}

    assert {:ok, _state} = ApiSocket.connect(%{connect_info: connect_info})

    assert {:error, {:rate_limited, retry_after_ms}} =
             ApiSocket.connect(%{connect_info: connect_info})

    assert retry_after_ms > 0
  end

  test "control ping frames are answered with pong" do
    state = connected_state()

    assert {:reply, :ok, {:pong, "hello"}, ^state} =
             ApiSocket.handle_control({"hello", [opcode: :ping]}, state)
  end

  test "connect errors render the JSON 429 shape" do
    conn = Plug.Test.conn(:get, "/api/socket/websocket")
    conn = ApiSocket.handle_error(conn, {:rate_limited, 1_500})

    assert conn.status == 429
    assert Plug.Conn.get_resp_header(conn, "retry-after") == ["2"]
    assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    assert Jason.decode!(conn.resp_body) == %{"error" => "rate limited"}
  end

  describe "over a real WebSocket" do
    test "connect, subscribe, receive a frame, and stop" do
      {:ok, client} = WebSocketClient.connect(@port, "/api/socket/websocket")
      client = WebSocketClient.send_json(client, %{op: "subscribe", tick_ms: 20})

      {ack, client} = WebSocketClient.recv_json(client)
      assert ack["type"] == "subscribed"
      assert ack["tick_ms"] == 20

      {frame, client} = WebSocketClient.recv_json(client)
      assert frame["type"] == "frame"
      assert frame["tick"] == 0

      client = WebSocketClient.send_json(client, %{op: "stop"})
      {stopped, client} = WebSocketClient.recv_json(client)
      assert stopped == %{"type" => "stopped"}

      pid = :erlang.list_to_pid(String.to_charlist(ack["session_id"]))
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 1_000

      WebSocketClient.close(client)
    end

    test "a malformed subscribe gets a structured error over the wire" do
      {:ok, client} = WebSocketClient.connect(@port, "/api/socket/websocket")
      client = WebSocketClient.send_json(client, %{op: "subscribe", scenario: "nope"})

      {error, client} = WebSocketClient.recv_json(client)
      assert error["type"] == "error"
      assert error["code"] == "invalid_subscribe"

      WebSocketClient.close(client)
    end

    test "killing the session pushes a closed frame" do
      {:ok, client} = WebSocketClient.connect(@port, "/api/socket/websocket")
      client = WebSocketClient.send_json(client, %{op: "subscribe", tick_ms: 100})

      {ack, client} = WebSocketClient.recv_json(client)
      {_frame, client} = WebSocketClient.recv_json(client)

      pid = :erlang.list_to_pid(String.to_charlist(ack["session_id"]))
      Process.exit(pid, :kill)

      {closed, client} = WebSocketClient.recv_json(client)
      assert closed["type"] == "closed"
      assert closed["reason"] == "session_down"

      WebSocketClient.close(client)
    end
  end
end
