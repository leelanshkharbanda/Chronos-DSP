defmodule ChronosWeb.ClientIp do
  @moduledoc """
  Rewrites `conn.remote_ip` from the forwarding headers of the edge proxy.

  Behind Fly.io or Render the TCP peer is the proxy, so per-IP decisions must
  use the forwarded client address instead. Configuration lives in
  `:chronos, :client_ip` and is normally set from `CLIENT_IP_SOURCE` at boot:

      config :chronos, :client_ip, headers: ["fly-client-ip"]

  An empty configuration disables the plug and keeps the socket peer address,
  which is correct for local development and direct deployments. The same
  header parsing is exposed as `from_headers/1` for WebSocket connects, where
  endpoint plugs do not run.
  """

  @behaviour Plug

  @doc """
  Returns the configured RemoteIp options, or `[]` when the plug is disabled.
  """
  @spec options() :: keyword()
  def options do
    :chronos
    |> Application.get_env(:client_ip, [])
    |> normalize()
  end

  defp normalize(opts) when is_list(opts), do: opts
  defp normalize(_opts), do: []

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    case options() do
      [] -> conn
      opts -> RemoteIp.call(conn, RemoteIp.init(opts))
    end
  end

  @doc """
  Resolves a client IP from a list of request headers, or `nil` when no
  trusted client address can be determined (or the plug is disabled).
  """
  @spec from_headers([{String.t(), String.t()}]) :: :inet.ip_address() | nil
  def from_headers(headers) when is_list(headers) do
    case options() do
      [] -> nil
      opts -> RemoteIp.from(headers, opts)
    end
  end

  @doc """
  Resolves the client address for a socket connect.

  Prefers the forwarding headers (the same trust rules as HTTP requests) and
  falls back to the transport peer address. Sockets bypass endpoint plugs, so
  this is the per-IP hook at connect time.
  """
  @spec socket_address(map()) :: :inet.ip_address()
  def socket_address(connect_info) do
    headers = Map.get(connect_info, :x_headers, [])

    from_headers(headers) || peer_address(Map.get(connect_info, :peer_data)) || {0, 0, 0, 0}
  end

  defp peer_address(%{address: address}), do: address
  defp peer_address(_peer_data), do: nil

  @doc """
  Formats an IP tuple for use in a rate-limit key or log line.
  """
  @spec format(:inet.ip_address()) :: String.t()
  def format(ip) when is_tuple(ip), do: ip |> :inet.ntoa() |> to_string()
end
