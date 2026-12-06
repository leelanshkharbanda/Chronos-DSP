defmodule ChronosWeb.RateLimitPlug do
  @moduledoc """
  Per-IP and global rate limiting for the anonymous JSON API.

  Runs at the endpoint before `Plug.Parsers`, so an over-budget request is
  rejected before its body is read or decoded. Every `/api/*` request is
  charged to two Hammer keys:

    * `{:api, class, ip}` - fairness: one bucket per client IP per endpoint
      class (`simulate`, `export`, `scenes`, or the generic `api` class);
    * `{:api, :global}` - the aggregate backstop that bounds node CPU no
      matter how many source IPs an attacker uses.

  The client IP is `conn.remote_ip`, already rewritten by
  `ChronosWeb.ClientIp` when the deployment runs behind Fly or Render. The
  algorithm is per-key fixed windows (`Chronos.RateLimit`), so each key's
  window is anchored to its first hit.

  Limits are runtime configuration (`:chronos, :rate_limit`), which keeps
  tests able to exercise denial with small budgets without recompiling.
  """

  @behaviour Plug

  alias ChronosWeb.ClientIp

  @defaults %{
    enabled: true,
    window_ms: 60_000,
    classes: %{"simulate" => 60, "export" => 10, "scenes" => 20, "api" => 60},
    global: 600,
    ws_connect: 10,
    ws_connect_global: 60
  }

  @doc """
  The effective rate-limit policy: defaults overlaid with
  `:chronos, :rate_limit` configuration.
  """
  @spec config() :: map()
  def config do
    :chronos
    |> Application.get_env(:rate_limit, [])
    |> Enum.reduce(@defaults, fn {key, value}, acc -> Map.put(acc, key, value) end)
  end

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    config = config()

    if config.enabled and ChronosWeb.ApiParams.api_request?(conn) do
      class = classify(conn.path_info)

      case check(ClientIp.format(conn.remote_ip), class, config) do
        :allow -> conn
        {:deny, retry_after_ms} -> deny(conn, retry_after_ms)
      end
    else
      conn
    end
  end

  @doc """
  Charges one API request to the per-IP class bucket and the global bucket.

  Returns `:allow` or `{:deny, retry_after_ms}`. Both buckets are charged even
  when one denies, so the global backstop sees every attempt.
  """
  @spec check(String.t(), String.t(), map()) :: :allow | {:deny, non_neg_integer()}
  def check(ip, class, config \\ config()) do
    window = config.window_ms
    class_limit = Map.get(config.classes, class, Map.get(config.classes, "api", 60))

    per_ip = Chronos.RateLimit.hit({:api, class, ip}, window, class_limit)
    global = Chronos.RateLimit.hit({:api, :global}, window, config.global)

    combine(per_ip, global)
  end

  @doc """
  Charges one WebSocket connect to the per-IP and global connect buckets.

  This is a connect-time brake on reconnect churn, not a session cap: the
  Ranch `max_connections` limit in the endpoint config bounds concurrent
  HTTP + WebSocket connections.
  """
  @spec check_ws_connect(:inet.ip_address() | String.t(), map()) ::
          :allow | {:deny, non_neg_integer()}
  def check_ws_connect(ip, config \\ config()) do
    if config.enabled do
      key = if is_binary(ip), do: ip, else: ClientIp.format(ip)
      window = config.window_ms

      per_ip = Chronos.RateLimit.hit({:ws, :connect, key}, window, config.ws_connect)

      global =
        Chronos.RateLimit.hit({:ws, :connect, :global}, window, config.ws_connect_global)

      combine(per_ip, global)
    else
      :allow
    end
  end

  defp combine({:allow, _}, {:allow, _}), do: :allow
  defp combine({:deny, ms}, {:allow, _}), do: {:deny, ms}
  defp combine({:allow, _}, {:deny, ms}), do: {:deny, ms}
  defp combine({:deny, ms}, {:deny, other}), do: {:deny, max(ms, other)}

  @doc """
  Converts Hammer's millisecond retry hint to whole `Retry-After` seconds,
  rounding up and flooring at 1 so clients never see `Retry-After: 0`.
  """
  @spec retry_after_seconds(non_neg_integer()) :: pos_integer()
  def retry_after_seconds(retry_after_ms), do: max(ceil(retry_after_ms / 1000), 1)

  defp deny(conn, retry_after_ms) do
    conn
    |> Plug.Conn.put_resp_header(
      "retry-after",
      Integer.to_string(retry_after_seconds(retry_after_ms))
    )
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.put_status(:too_many_requests)
    |> Phoenix.Controller.json(ChronosWeb.ErrorJSON.render("429.json", %{}))
    |> Plug.Conn.halt()
  end

  defp classify(path_info) do
    case decode_path_info(path_info) do
      ["api", "simulate" | _] -> "simulate"
      ["api", "export" | _] -> "export"
      ["api", "scenes" | _] -> "scenes"
      _ -> "api"
    end
  end

  defp decode_path_info(path_info) do
    Enum.map(path_info, &URI.decode/1)
  rescue
    ArgumentError -> path_info
  end
end
