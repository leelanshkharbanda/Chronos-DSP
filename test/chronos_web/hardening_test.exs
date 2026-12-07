defmodule ChronosWeb.HardeningTest do
  @moduledoc """
  Request-size and connection-limit hardening configured on the endpoint.
  """

  use ExUnit.Case, async: true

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
      http_request("POST", "/api/simulate", [{"content-type", "application/json"}], body)

    assert status == 413
    assert {_, "application/json" <> _} = List.keyfind(headers, "content-type", 0)
    assert %{"error" => error} = Jason.decode!(response_body)
    assert is_binary(error)
  end

  test "a body under the cap is parsed normally" do
    body = Jason.encode!(%{tick: 0, pad: String.duplicate("x", 900_000)})

    {status, _headers, _response_body} =
      http_request("POST", "/api/simulate", [{"content-type", "application/json"}], body)

    assert status == 200
  end

  test "an over-long request line is rejected by Cowboy before app code" do
    {status, _headers, _body} =
      http_request("GET", "/api/scenes?" <> String.duplicate("a", 9_000), [], "")

    assert status == 414
  end

  defp http_request(method, path, headers, body) do
    {:ok, sock} =
      :gen_tcp.connect(~c"127.0.0.1", @port, [:binary, active: false, packet: :raw])

    extra = Enum.map_join(headers, "", fn {k, v} -> "#{k}: #{v}\r\n" end)

    request =
      "#{method} #{path} HTTP/1.1\r\n" <>
        "Host: 127.0.0.1:#{@port}\r\n" <>
        extra <>
        "Content-Length: #{byte_size(body)}\r\n" <>
        "Connection: close\r\n\r\n" <> body

    send_request(sock, request)
    response = recv_response(sock, [])
    :gen_tcp.close(sock)
    parse_response(response)
  end

  defp send_request(_sock, <<>>), do: :ok

  defp send_request(sock, data) do
    size = min(byte_size(data), 65_536)
    chunk = binary_part(data, 0, size)
    rest = binary_part(data, size, byte_size(data) - size)

    case :gen_tcp.send(sock, chunk) do
      :ok -> send_request(sock, rest)
      {:error, _reason} -> :ok
    end
  end

  defp recv_response(sock, acc) do
    data = IO.iodata_to_binary(acc)

    if complete_response?(data) do
      data
    else
      case :gen_tcp.recv(sock, 0, 5_000) do
        {:ok, more} -> recv_response(sock, [acc, more])
        {:error, _reason} -> data
      end
    end
  end

  defp complete_response?(data) do
    with [head, body] <- String.split(data, "\r\n\r\n", parts: 2),
         [_, length] <- Regex.run(~r/content-length:\s*(\d+)/i, head) do
      byte_size(body) >= String.to_integer(length)
    else
      _ -> false
    end
  end

  defp parse_response(response) do
    [head, body] = String.split(response, "\r\n\r\n", parts: 2)
    [status_line | header_lines] = String.split(head, "\r\n")
    [_http, status, _reason] = String.split(status_line, " ", parts: 3)

    headers =
      Enum.map(header_lines, fn line ->
        [k, v] = String.split(line, ":", parts: 2)
        {String.downcase(String.trim(k)), String.trim(v)}
      end)

    {String.to_integer(status), headers, body}
  end
end
