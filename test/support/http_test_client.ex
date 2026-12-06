defmodule Chronos.HttpTestClient do
  @moduledoc """
  Minimal raw HTTP/1.1 client for endpoint tests.

  Sends a request over TCP and parses the response, tolerating a server that
  answers (e.g. 413) and closes before reading the whole body. Shared by the
  hardening and simulation controller tests.
  """

  @timeout 5_000

  @doc """
  Sends `method path HTTP/1.1` to `127.0.0.1:port`.

  Returns `{status, headers, body}` with lower-cased header names.
  """
  def request(port, method, path, headers, body) do
    {:ok, sock} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, packet: :raw])

    extra = Enum.map_join(headers, "", fn {k, v} -> "#{k}: #{v}\r\n" end)

    request =
      "#{method} #{path} HTTP/1.1\r\n" <>
        "Host: 127.0.0.1:#{port}\r\n" <>
        extra <>
        "Content-Length: #{byte_size(body)}\r\n" <>
        "Connection: close\r\n\r\n" <> body

    send_request(sock, request)
    response = recv_response(sock, [])
    :gen_tcp.close(sock)
    parse_response(response)
  end

  @doc "Posts `body` as JSON, with any extra headers appended."
  def post_json(port, path, body, headers \\ []) do
    request(port, "POST", path, [{"content-type", "application/json"} | headers], body)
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
      case :gen_tcp.recv(sock, 0, @timeout) do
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
