defmodule ChronosWeb.RateLimitTest do
  @moduledoc """
  Per-IP and global budgets for the anonymous API, exercised through the real
  endpoint plug pipeline with runtime-tuned limits.
  """

  use ChronosWeb.ConnCase, async: false

  alias Chronos.RateLimit
  alias ChronosWeb.RateLimitPlug

  setup do
    original = Application.get_env(:chronos, :rate_limit)
    RateLimit.reset()

    on_exit(fn ->
      Application.put_env(:chronos, :rate_limit, original)
      RateLimit.reset()
    end)

    :ok
  end

  defp put_limits(overrides) do
    config =
      RateLimitPlug.config()
      |> Map.merge(Map.new(overrides))
      |> Map.to_list()

    Application.put_env(:chronos, :rate_limit, config)
    RateLimit.reset()
  end

  defp simulate(ip) do
    build_conn()
    |> Map.put(:remote_ip, ip)
    |> put_req_header("content-type", "application/json")
    |> post("/api/simulate", Jason.encode!(%{tick: 0}))
  end

  test "the N+1th request in a window from one IP is 429 with Retry-After" do
    put_limits(classes: %{"simulate" => 2, "api" => 2}, global: 100)

    assert %{status: 200} = simulate({203, 0, 113, 1})
    assert %{status: 200} = simulate({203, 0, 113, 1})

    denied = simulate({203, 0, 113, 1})

    assert denied.status == 429
    assert [retry_after] = get_resp_header(denied, "retry-after")
    assert String.to_integer(retry_after) >= 1
    assert get_resp_header(denied, "cache-control") == ["no-store"]
    assert json_response(denied, 429) == %{"error" => "rate limited"}
  end

  test "another IP is unaffected by one IP's denial" do
    put_limits(classes: %{"simulate" => 1, "api" => 1}, global: 100)

    assert %{status: 200} = simulate({203, 0, 113, 1})
    assert %{status: 429} = simulate({203, 0, 113, 1})
    assert %{status: 200} = simulate({198, 51, 100, 2})
  end

  test "the global backstop denies across different IPs" do
    put_limits(classes: %{"simulate" => 100, "api" => 100}, global: 2)

    assert %{status: 200} = simulate({203, 0, 113, 1})
    assert %{status: 200} = simulate({198, 51, 100, 2})
    assert %{status: 429} = simulate({192, 0, 2, 3})
  end

  test "endpoint classes have independent budgets" do
    put_limits(classes: %{"simulate" => 1, "export" => 5, "scenes" => 5, "api" => 5}, global: 100)

    assert %{status: 200} = simulate({203, 0, 113, 1})
    assert %{status: 429} = simulate({203, 0, 113, 1})

    conn =
      build_conn()
      |> Map.put(:remote_ip, {203, 0, 113, 1})
      |> get("/api/scenes")

    assert conn.status == 200
  end

  test "non-API paths are not rate limited" do
    put_limits(classes: %{"api" => 1}, global: 1)

    assert %{status: 200} = get(build_conn(), "/healthz")
    assert %{status: 200} = get(build_conn(), "/healthz")
  end

  test "disabled limits let every request through" do
    put_limits(enabled: false, classes: %{"simulate" => 1}, global: 1)

    assert %{status: 200} = simulate({203, 0, 113, 1})
    assert %{status: 200} = simulate({203, 0, 113, 1})
  end

  test "WebSocket connect checks share the per-IP and global buckets" do
    put_limits(ws_connect: 1, ws_connect_global: 100)

    assert :allow = RateLimitPlug.check_ws_connect({203, 0, 113, 1})
    assert {:deny, retry_after_ms} = RateLimitPlug.check_ws_connect({203, 0, 113, 1})
    assert retry_after_ms > 0
    assert :allow = RateLimitPlug.check_ws_connect({198, 51, 100, 2})
  end

  test "Retry-After rounds milliseconds up to whole seconds, floor 1" do
    assert RateLimitPlug.retry_after_seconds(0) == 1
    assert RateLimitPlug.retry_after_seconds(1) == 1
    assert RateLimitPlug.retry_after_seconds(999) == 1
    assert RateLimitPlug.retry_after_seconds(1_000) == 1
    assert RateLimitPlug.retry_after_seconds(1_001) == 2
    assert RateLimitPlug.retry_after_seconds(2_500) == 3
  end
end
