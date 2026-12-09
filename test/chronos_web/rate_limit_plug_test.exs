defmodule ChronosWeb.RateLimitPlugTest do
  @moduledoc """
  With the Fly `CLIENT_IP_SOURCE` configuration (`headers: ["fly-client-ip"]`,
  as `config/runtime.exs` derives from `CLIENT_IP_SOURCE=fly`), two distinct
  `fly-client-ip` values behind the same proxy peer address must get distinct
  per-IP rate-limit buckets: exhausting client IP A returns 429 for A while
  client IP B still succeeds in its own bucket.
  """

  use ChronosWeb.ConnCase, async: false

  alias Chronos.RateLimit
  alias ChronosWeb.RateLimitPlug

  @proxy_peer {127, 0, 0, 1}

  setup do
    Chronos.TestHelpers.reset_rate_limit_on_exit()

    original_client_ip = Application.get_env(:chronos, :client_ip)

    on_exit(fn -> Application.put_env(:chronos, :client_ip, original_client_ip) end)

    :ok
  end

  # Mirrors ChronosWeb.RateLimitTest.put_limits/1: merge small budgets over the
  # effective config, reset the Hammer buckets, session-scoped for this test.
  defp put_limits(overrides) do
    config =
      RateLimitPlug.config()
      |> Map.merge(Map.new(overrides))
      |> Map.to_list()

    Application.put_env(:chronos, :rate_limit, config)
    RateLimit.reset()
  end

  # Every request shares the same socket peer (the Fly proxy); only the
  # Fly-Client-IP header distinguishes clients.
  defp simulate_via_fly(client_ip) do
    build_conn()
    |> Map.put(:remote_ip, @proxy_peer)
    |> put_req_header("fly-client-ip", client_ip)
    |> put_req_header("content-type", "application/json")
    |> post("/api/simulate", Jason.encode!(%{tick: 0}))
  end

  test "two fly-client-ip values behind one proxy peer get distinct rate-limit buckets" do
    Application.put_env(:chronos, :client_ip, headers: ["fly-client-ip"])
    put_limits(classes: %{"simulate" => 1, "api" => 1}, global: 100)

    # Client IP A exhausts its own bucket.
    assert %{status: 200} = simulate_via_fly("203.0.113.10")
    assert %{status: 429} = simulate_via_fly("203.0.113.10")

    # Client IP B, behind the same proxy peer, still succeeds in its bucket.
    assert %{status: 200} = simulate_via_fly("203.0.113.20")
    assert %{status: 429} = simulate_via_fly("203.0.113.20")

    # A is still denied; B's traffic did not share or reset A's bucket.
    assert %{status: 429} = simulate_via_fly("203.0.113.10")
  end
end
