defmodule ChronosWeb.ClientIpTest do
  @moduledoc """
  Forwarded-header trust rules: disabled by default, Fly's client header, and
  right-to-left X-Forwarded-For parsing with known proxies.
  """

  use ChronosWeb.ConnCase, async: false

  alias ChronosWeb.ClientIp

  setup do
    original = Application.get_env(:chronos, :client_ip)

    on_exit(fn -> Application.put_env(:chronos, :client_ip, original) end)

    :ok
  end

  test "is disabled by default and keeps the socket peer address" do
    Application.put_env(:chronos, :client_ip, [])

    conn =
      build_conn()
      |> Map.put(:remote_ip, {127, 0, 0, 1})
      |> put_req_header("fly-client-ip", "203.0.113.9")
      |> ClientIp.call([])

    assert conn.remote_ip == {127, 0, 0, 1}
    assert ClientIp.from_headers([{"fly-client-ip", "203.0.113.9"}]) == nil
  end

  test "Fly deployments trust Fly-Client-IP" do
    Application.put_env(:chronos, :client_ip, headers: ["fly-client-ip"])

    conn =
      build_conn()
      |> Map.put(:remote_ip, {127, 0, 0, 1})
      |> put_req_header("fly-client-ip", "203.0.113.9")
      |> ClientIp.call([])

    assert conn.remote_ip == {203, 0, 113, 9}
  end

  test "X-Forwarded-For is walked right-to-left past known proxies" do
    Application.put_env(:chronos, :client_ip,
      headers: ["x-forwarded-for"],
      proxies: ["10.0.0.0/8", "172.16.0.0/12"]
    )

    headers = [{"x-forwarded-for", "203.0.113.9, 10.0.0.5, 172.16.1.2"}]

    assert ClientIp.from_headers(headers) == {203, 0, 113, 9}
  end

  test "client-supplied leftmost entries are not trusted" do
    Application.put_env(:chronos, :client_ip,
      headers: ["x-forwarded-for"],
      proxies: ["10.0.0.0/8"]
    )

    # An attacker prepended 9.9.9.9; the first untrusted address from the
    # right is the real client as seen by the proxy.
    headers = [{"x-forwarded-for", "9.9.9.9, 203.0.113.9, 10.0.0.5"}]

    assert ClientIp.from_headers(headers) == {203, 0, 113, 9}
  end

  test "socket connects prefer forwarding headers and fall back to the peer" do
    Application.put_env(:chronos, :client_ip, headers: ["fly-client-ip"])

    connect_info = %{
      peer_data: %{address: {127, 0, 0, 1}, port: 1234},
      x_headers: [{"fly-client-ip", "203.0.113.9"}]
    }

    assert ClientIp.socket_address(connect_info) == {203, 0, 113, 9}

    Application.put_env(:chronos, :client_ip, [])
    assert ClientIp.socket_address(connect_info) == {127, 0, 0, 1}
  end

  test "formats IPv4 and IPv6 addresses" do
    assert ClientIp.format({203, 0, 113, 9}) == "203.0.113.9"
    assert ClientIp.format({0, 0, 0, 0, 0, 0, 0, 1}) == "::1"
  end
end
