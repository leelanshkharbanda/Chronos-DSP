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
    original = Application.get_env(:chronos, :rate_limit)
    RateLimit.reset()

    on_exit(fn ->
      Application.put_env(:chronos, :rate_limit, original)
      RateLimit.reset()
    end)

    :ok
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
