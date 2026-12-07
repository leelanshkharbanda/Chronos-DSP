defmodule ChronosWeb.WebSocketClient do
  @moduledoc """
  Minimal RFC 6455 client for endpoint tests: handshake, masked text frames,
  and unmasked server frame parsing (including ping/close control frames).
  """

  defstruct [:sock, :buffer]

  @type t :: %__MODULE__{sock: :gen_tcp.socket(), buffer: binary()}

  @doc "Opens a WebSocket connection to `127.0.0.1:port` at `path`."
  @spec connect(:inet.port_number(), String.t()) :: {:ok, t()}
  def connect(port, path) do
    {:ok, sock} =
      :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, packet: :raw], 5_000)

    key = Base.encode64(:crypto.strong_rand_bytes(16))

    request =
      "GET #{path} HTTP/1.1\r\n" <>
        "Host: 127.0.0.1:#{port}\r\n" <>
        "Upgrade: websocket\r\n" <>
        "Connection: Upgrade\r\n" <>
        "Sec-WebSocket-Key: #{key}\r\n" <>
        "Sec-WebSocket-Version: 13\r\n\r\n"

    :ok = :gen_tcp.send(sock, request)
    {:ok, buffer} = read_handshake(sock, "")
    {:ok, %__MODULE__{sock: sock, buffer: buffer}}
  end

  defp read_handshake(sock, acc) do
    case :binary.split(acc, "\r\n\r\n") do
      [headers, rest] ->
        unless headers =~ "101 Switching Protocols" do
          raise "WebSocket upgrade failed: #{headers}"
        end

        {:ok, rest}

      [_incomplete] ->
        case :gen_tcp.recv(sock, 0, 5_000) do
          {:ok, data} -> read_handshake(sock, acc <> data)
          {:error, reason} -> raise "WebSocket handshake failed: #{inspect(reason)}"
        end
    end
  end

  @doc "Sends a JSON text frame."
  @spec send_json(t(), map()) :: t()
  def send_json(client, payload), do: send_text(client, Jason.encode!(payload))

  @doc "Sends a text frame."
  @spec send_text(t(), String.t()) :: t()
  def send_text(client, text), do: send_frame(client, 0x1, text)

  @doc "Sends a close frame and closes the TCP socket."
  @spec close(t()) :: :ok
  def close(client) do
    _ = :gen_tcp.send(client.sock, encode_frame(0x8, <<1000::16>>))
    :gen_tcp.close(client.sock)
    :ok
  end

  @doc """
  Receives the next text message, answering ping frames transparently.

  Returns `{text, client}` or `{:closed, client}` for a close frame.
  """
  @spec recv_text(t(), timeout()) :: {String.t() | :closed, t()}
  def recv_text(client, timeout \\ 10_000) do
    case next_frame(client, timeout) do
      {:text, text, client} ->
        {text, client}

      {:ping, payload, client} ->
        client = send_frame(client, 0xA, payload)
        recv_text(client, timeout)

      {:pong, _payload, client} ->
        recv_text(client, timeout)

      {:close, _payload, client} ->
        {:closed, client}
    end
  end

  @doc "Receives the next text message and decodes it as JSON."
  @spec recv_json(t(), timeout()) :: {map(), t()}
  def recv_json(client, timeout \\ 10_000) do
    case recv_text(client, timeout) do
      {:closed, client} ->
        raise "WebSocket closed before a JSON message arrived (#{inspect(client)})"

      {text, client} ->
        {Jason.decode!(text), client}
    end
  end

  defp send_frame(client, opcode, payload) do
    :ok = :gen_tcp.send(client.sock, encode_frame(opcode, payload))
    client
  end

  defp encode_frame(opcode, payload) do
    length = byte_size(payload)
    key = :crypto.strong_rand_bytes(4)
    masked = apply_mask(payload, key)

    header =
      case length do
        n when n < 126 -> <<1::1, 0::3, opcode::4, 1::1, n::7>>
        n when n < 65_536 -> <<1::1, 0::3, opcode::4, 1::1, 126::7, n::16>>
        n -> <<1::1, 0::3, opcode::4, 1::1, 127::7, n::64>>
      end

    [header, key, masked]
  end

  defp apply_mask(payload, key) do
    repeats = div(byte_size(payload), 4) + 1
    repeated = :binary.copy(key, repeats) |> binary_part(0, byte_size(payload))
    :crypto.exor(payload, repeated)
  end

  defp next_frame(client, timeout) do
    case parse_frame(client.buffer) do
      {:ok, opcode, payload, rest} ->
        client = %{client | buffer: rest}
        type = frame_type(opcode)
        {type, payload, client}

      :incomplete ->
        case :gen_tcp.recv(client.sock, 0, timeout) do
          {:ok, data} -> next_frame(%{client | buffer: client.buffer <> data}, timeout)
          {:error, reason} -> raise "WebSocket recv failed: #{inspect(reason)}"
        end
    end
  end

  defp frame_type(0x1), do: :text
  defp frame_type(0x8), do: :close
  defp frame_type(0x9), do: :ping
  defp frame_type(0xA), do: :pong
  defp frame_type(opcode), do: raise("unexpected WebSocket opcode #{opcode}")

  defp parse_frame(buffer) do
    case buffer do
      <<_fin::1, _rsv::3, opcode::4, masked::1, length7::7, rest::binary>> ->
        case payload_length(length7, rest) do
          {:ok, length, rest} ->
            mask_size = if masked == 1, do: 4, else: 0

            case rest do
              <<key::binary-size(^mask_size), payload::binary-size(^length), tail::binary>> ->
                payload = if masked == 1, do: apply_mask(payload, key), else: payload
                {:ok, opcode, payload, tail}

              _incomplete ->
                :incomplete
            end

          :incomplete ->
            :incomplete
        end

      _incomplete ->
        :incomplete
    end
  end

  defp payload_length(126, <<length::16, rest::binary>>), do: {:ok, length, rest}
  defp payload_length(127, <<length::64, rest::binary>>), do: {:ok, length, rest}
  defp payload_length(length, rest) when length < 126, do: {:ok, length, rest}
  defp payload_length(_length, _rest), do: :incomplete
end
