defmodule ChronosWeb.LiveSocketTest do
  @moduledoc """
  The `/live` socket's connect-time brake: same per-IP + global Hammer keys and
  the same JSON 429 refusal as `/api/socket` (ADR 0005).
  """

  use ExUnit.Case, async: false

  alias Chronos.RateLimit
  alias ChronosWeb.LiveSocket
  alias ChronosWeb.RateLimitPlug

  setup do
    Chronos.TestHelpers.reset_rate_limit_on_exit()
  end

  defp put_limits(overrides) do
    config =
      RateLimitPlug.config()
      |> Map.merge(Map.new(overrides))
      |> Map.to_list()

    Application.put_env(:chronos, :rate_limit, config)
    RateLimit.reset()
  end

  defp connect_info(ip) do
    %{peer_data: %{address: ip, port: 1234}, x_headers: [], session: %{}}
  end

  test "an over-limit /live connect is refused with the shared brake" do
    put_limits(ws_connect: 1, ws_connect_global: 100)
    socket = %Phoenix.Socket{}

    assert {:ok, _socket} = LiveSocket.connect(%{}, socket, connect_info({203, 0, 113, 1}))

    assert {:error, {:rate_limited, retry_after_ms}} =
             LiveSocket.connect(%{}, socket, connect_info({203, 0, 113, 1}))

    assert retry_after_ms > 0

    # Another client IP still has its own budget.
    assert {:ok, _socket} = LiveSocket.connect(%{}, socket, connect_info({198, 51, 100, 2}))
  end

  test "the /live and /api/socket brakes share the same keys" do
    put_limits(ws_connect: 1, ws_connect_global: 100)

    assert {:ok, _socket} =
             LiveSocket.connect(%{}, %Phoenix.Socket{}, connect_info({203, 0, 113, 7}))

    assert {:deny, _} = RateLimitPlug.check_ws_connect({203, 0, 113, 7})
  end

  test "the global connect backstop denies across different IPs" do
    put_limits(ws_connect: 100, ws_connect_global: 1)
    socket = %Phoenix.Socket{}

    assert {:ok, _socket} = LiveSocket.connect(%{}, socket, connect_info({203, 0, 113, 1}))

    assert {:error, {:rate_limited, _}} =
             LiveSocket.connect(%{}, socket, connect_info({198, 51, 100, 2}))
  end

  test "disabled limits let every connect through" do
    put_limits(enabled: false, ws_connect: 1, ws_connect_global: 1)
    socket = %Phoenix.Socket{}

    for _ <- 1..3 do
      assert {:ok, _socket} = LiveSocket.connect(%{}, socket, connect_info({203, 0, 113, 1}))
    end
  end

  test "connect errors render the JSON 429 shape with Retry-After and no-store" do
    conn = Plug.Test.conn(:get, "/live/websocket")
    conn = LiveSocket.handle_error(conn, {:rate_limited, 1_500})

    assert conn.status == 429
    assert Plug.Conn.get_resp_header(conn, "retry-after") == ["2"]
    assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
    assert Jason.decode!(conn.resp_body) == %{"error" => "rate limited"}
  end

  test "non-rate-limited connect errors stay a plain 403" do
    conn = Plug.Test.conn(:get, "/live/websocket")
    conn = LiveSocket.handle_error(conn, :unauthorized)

    assert conn.status == 403
  end

  describe "over a real WebSocket handshake" do
    @port 4001

    defp handshake do
      {:ok, sock} =
        :gen_tcp.connect(~c"127.0.0.1", @port, [:binary, active: false, packet: :raw], 5_000)

      key = Base.encode64(:crypto.strong_rand_bytes(16))

      request =
        "GET /live/websocket?vsn=2.0.0 HTTP/1.1\r\n" <>
          "Host: 127.0.0.1:#{@port}\r\n" <>
          "Upgrade: websocket\r\n" <>
          "Connection: Upgrade\r\n" <>
          "Sec-WebSocket-Key: #{key}\r\n" <>
          "Sec-WebSocket-Version: 13\r\n\r\n"

      :ok = :gen_tcp.send(sock, request)
      {:ok, response} = :gen_tcp.recv(sock, 0, 5_000)
      :gen_tcp.close(sock)
      [head | _] = String.split(response, "\r\n\r\n", parts: 2)
      [status | headers] = String.split(head, "\r\n")
      {status, headers}
    end

    test "the N+1th /live connect is answered 429 with Retry-After" do
      put_limits(ws_connect: 1, ws_connect_global: 100)

      assert {"HTTP/1.1 101 Switching Protocols", _headers} = handshake()

      assert {"HTTP/1.1 429 Too Many Requests", headers} = handshake()
      assert Enum.any?(headers, &String.starts_with?(&1, "retry-after:"))
      assert Enum.any?(headers, &(&1 == "cache-control: no-store"))
    end
  end
end
