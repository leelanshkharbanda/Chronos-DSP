defmodule ChronosWeb.HardeningTest do
  @moduledoc """
  Request-size and connection-limit hardening configured on the endpoint.
  """

  use ExUnit.Case, async: true

  alias Chronos.HttpTestClient

  @port 4001

  test "Cowboy protocol and Ranch transport limits are in the compiled config" do
    http = Application.get_env(:chronos, ChronosWeb.Endpoint)[:http]

    assert http[:protocol_options] == [idle_timeout: 30_000, max_keepalive: 100]

    assert http[:transport_options] == [
             num_acceptors: 100,
             num_conns_sups: 1,
             max_connections: 2_048
           ]
  end

  test "a body over the 1 MB cap returns a JSON 413 instead of crashing" do
    body = Jason.encode!(%{tick: 0, pad: String.duplicate("x", 1_100_000)})

    {status, headers, response_body} =
      HttpTestClient.request(
        @port,
        "POST",
        "/api/simulate",
        [{"content-type", "application/json"}],
        body
      )

    assert status == 413
    assert {_, "application/json" <> _} = List.keyfind(headers, "content-type", 0)
    assert %{"error" => error} = Jason.decode!(response_body)
    assert is_binary(error)
  end

  test "a body under the cap is parsed normally" do
    body = Jason.encode!(%{tick: 0, pad: String.duplicate("x", 900_000)})

    {status, _headers, _response_body} =
      HttpTestClient.request(
        @port,
        "POST",
        "/api/simulate",
        [{"content-type", "application/json"}],
        body
      )

    assert status == 200
  end

  test "an over-long request line is rejected by Cowboy before app code" do
    {status, _headers, _body} =
      HttpTestClient.request(
        @port,
        "GET",
        "/api/scenes?" <> String.duplicate("a", 9_000),
        [],
        ""
      )

    assert status == 414
  end
end
