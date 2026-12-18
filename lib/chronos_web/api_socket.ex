defmodule ChronosWeb.ApiSocket do
  @moduledoc """
  Raw WebSocket streaming endpoint for non-LiveView clients.

  Mounted at `/api/socket/websocket` (see `ChronosWeb.Endpoint`). The socket
  owns one `Chronos.SimServer` session: `subscribe` starts it, a timer renders
  frames through the same server the dashboard uses, and `stop` (or a socket
  close) ends it. Session lifecycle matches the LiveView path because it is
  the same process and the same owner-monitor backstop.

  ## Client protocol

  Every message is a JSON object with an `"op"` field.

      {"op": "subscribe", "scenario": "orbit", "tick_ms": 100, "seed": 7}

  `scenario` (default `orbit`), `tick_ms` (20..2000, default 100), `seed`
  (0..4_294_967_295, default `1` - shared with the dashboard and the JSON API
  via `Chronos.RunState`), `sample_rate`, `noise_power`,
  `tx_power`, `link_budget`, `tx_gain_dbi`, `rx_gain_dbi`, `noise_figure_db`,
  `bandwidth_hz`, `cable_loss_db`, `delay_scale`, `max_bounces`,
  `diffraction_model`, and `channel_model` are optional. Every option is
  resolved by `Chronos.RunState` before forwarding to the session. Unversioned
  `delay_scale` requests require the `statistical_tdl` scenario. Version 1
  inputs share the studio's effective settings and include them in the ack. Unknown fields are rejected so typos fail
  loudly. A second `subscribe` on a live session is an error; send `stop`
  first.

      {"op": "stop"}
      {"op": "ping"}

  ## Server frames

    * `{"type": "subscribed", "session_id": "...", "scenario": "...", "tick_ms": 100}`
    * `{"type": "frame", "tick": 0, "time_s": 0.0, ...}` - a `Chronos.SimFrame`
      with a `type` discriminator; same fields as the dashboard frame.
    * `{"type": "stopped"}`
    * `{"type": "pong"}`
    * `{"type": "closed", "reason": "session_down"}` - the session exited; the
      socket closes right after this frame.
    * `{"type": "error", "code": "...", "message": "..."}` - structured
      protocol/validation error; the connection stays open unless the code is
      terminal.

  ## Backpressure

  The next tick is scheduled only after the previous frame has been handed to
  the transport, so at most one frame is in flight and no unbounded outbound
  queue can grow. A slow consumer blocks the socket process; the WebSocket
  idle timeout and Ranch connection cap bound the damage (halt, not drop).
  Inbound frames are capped by the endpoint's `max_frame_size` (64 KiB);
  outbound frames are bounded by the scene/DSP caps and checked against
  `@max_frame_bytes` before sending.
  """

  @behaviour Phoenix.Socket.Transport

  alias Chronos.RunState
  alias Chronos.SimFrame
  alias Chronos.SimServer
  alias Chronos.SimSupervisor
  alias ChronosWeb.ApiParams
  alias ChronosWeb.ClientIp
  alias ChronosWeb.RateLimitPlug

  @default_tick_ms 100
  @min_tick_ms 20
  @max_tick_ms 2_000
  @max_frame_bytes 262_144
  @impl true
  def child_spec(_opts), do: :ignore

  @impl true
  def connect(transport_info) do
    connect_info = Map.get(transport_info, :connect_info, %{})
    ip = ClientIp.socket_address(connect_info)

    if Chronos.Desktop.Session.enabled?() do
      :error
    else
      case RateLimitPlug.check_ws_connect(ip) do
        :allow ->
          {:ok, %{ip: ip}}

        {:deny, retry_after_ms} ->
          {:error, {:rate_limited, retry_after_ms}}
      end
    end
  end

  @doc """
  WebSocket connect error handler: a rate-limited connect gets the same JSON
  429 shape as the HTTP API instead of Phoenix's default empty 403.
  """
  def handle_error(conn, {:rate_limited, retry_after_ms}) do
    conn
    |> Plug.Conn.put_resp_header(
      "retry-after",
      Integer.to_string(RateLimitPlug.retry_after_seconds(retry_after_ms))
    )
    |> Plug.Conn.put_resp_header("cache-control", "no-store")
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(429, Jason.encode!(ChronosWeb.ErrorJSON.render("429.json", %{})))
  end

  def handle_error(conn, _reason), do: Plug.Conn.send_resp(conn, 403, "")

  @impl true
  def init(state) do
    {:ok,
     Map.merge(state, %{
       session: nil,
       monitor: nil,
       scenario: nil,
       tick_ms: nil,
       versioned_seed: nil,
       timer: nil,
       closing: false
     })}
  end

  @impl true
  def handle_in({message, _opts}, state) do
    case Jason.decode(message) do
      {:ok, %{"op" => "subscribe"} = params} ->
        subscribe(params, state)

      {:ok, %{"op" => "stop"}} ->
        stop(state)

      {:ok, %{"op" => "ping"}} ->
        {:reply, :ok, {:text, encode!(%{type: "pong"})}, state}

      {:ok, %{"op" => op}} ->
        error_reply(state, "unknown_op", "unknown op #{inspect(op)}")

      {:ok, _params} ->
        error_reply(state, "missing_op", "message must be a JSON object with an \"op\" field")

      {:error, _error} ->
        error_reply(state, "invalid_json", "message must be valid JSON")
    end
  end

  @impl true
  def handle_control({payload, opts}, state) do
    case Keyword.get(opts, :opcode) do
      :ping -> {:reply, :ok, {:pong, payload || ""}, state}
      _other -> {:ok, state}
    end
  end

  @impl true
  def handle_info(:tick, %{session: nil} = state), do: {:ok, state}

  def handle_info(:tick, state) do
    case next_frame(state.session) do
      {:ok, frame} ->
        case encode_frame(with_provenance(frame, state.versioned_seed)) do
          {:ok, payload} ->
            timer = Process.send_after(self(), :tick, state.tick_ms)
            {:push, {:text, payload}, %{state | timer: timer}}

          {:error, message} ->
            send(self(), :close)

            {:push, {:text, error_payload("frame_too_large", message)},
             %{state | timer: nil, closing: true}}
        end

      {:error, reason} ->
        send(self(), :close)
        payload = closed_payload(reason)

        {:push, {:text, payload},
         %{state | session: nil, monitor: nil, timer: nil, closing: true}}
    end
  end

  def handle_info({:DOWN, ref, :process, pid, reason}, %{monitor: ref, session: pid} = state) do
    send(self(), :close)

    {:push, {:text, closed_payload(reason)},
     %{state | session: nil, monitor: nil, timer: nil, closing: true}}
  end

  def handle_info(:close, state), do: {:stop, :normal, state}
  def handle_info(_message, state), do: {:ok, state}

  @impl true
  def terminate(_reason, state) do
    cancel_timer(state.timer)

    if is_pid(state.session) do
      if state.monitor, do: Process.demonitor(state.monitor, [:flush])
      SimSupervisor.stop_sim(state.session)
    end

    :ok
  end

  defp subscribe(_params, %{session: pid} = state) when is_pid(pid) do
    error_reply(state, "already_subscribed", "a session is already running; send stop first")
  end

  defp subscribe(params, state) do
    with {:ok, opts, settings} <- validate_subscribe(params),
         {:ok, pid} <- SimSupervisor.start_sim(opts) do
      monitor = Process.monitor(pid)

      ack = %{
        type: "subscribed",
        session_id: pid_to_string(pid),
        scenario: opts[:scenario],
        tick_ms: opts[:tick_ms],
        seed: opts[:seed],
        sample_rate: opts[:sample_rate],
        noise_power: opts[:noise_power],
        tx_power: opts[:tx_power],
        link_budget: Atom.to_string(opts[:link_budget]),
        tx_gain_dbi: opts[:tx_gain_dbi],
        rx_gain_dbi: opts[:rx_gain_dbi],
        noise_figure_db: opts[:noise_figure_db],
        bandwidth_hz: opts[:bandwidth_hz],
        cable_loss_db: opts[:cable_loss_db],
        delay_scale: opts[:delay_scale],
        max_bounces: opts[:max_bounces],
        diffraction_model: Atom.to_string(opts[:diffraction_model]),
        channel_model: channel_model_string(opts[:channel_model])
      }

      ack = if settings, do: Map.put(ack, :settings, settings), else: ack

      send(self(), :tick)

      {:reply, :ok, {:text, encode!(ack)},
       %{
         state
         | session: pid,
           monitor: monitor,
           scenario: opts[:scenario],
           tick_ms: opts[:tick_ms],
           versioned_seed: if(settings, do: opts[:seed])
       }}
    else
      {:error, :rate_limited} ->
        error_reply(state, "rate_limited", "too many sessions; retry later")

      {:error, message} when is_binary(message) ->
        error_reply(state, "invalid_subscribe", message)

      {:error, reason} ->
        error_reply(state, "session_failed", inspect(reason))
    end
  end

  defp stop(%{session: nil} = state) do
    error_reply(state, "not_subscribed", "no session is running")
  end

  defp stop(state) do
    state = stop_session(state)
    {:reply, :ok, {:text, encode!(%{type: "stopped"})}, state}
  end

  defp stop_session(state) do
    cancel_timer(state.timer)

    if state.monitor, do: Process.demonitor(state.monitor, [:flush])
    if is_pid(state.session), do: SimSupervisor.stop_sim(state.session)

    %{
      state
      | session: nil,
        monitor: nil,
        timer: nil,
        scenario: nil,
        tick_ms: nil,
        versioned_seed: nil
    }
  end

  defp cancel_timer(nil), do: :ok
  defp cancel_timer(ref), do: Process.cancel_timer(ref)

  defp next_frame(pid) do
    if Process.alive?(pid) do
      try do
        SimServer.next_frame(pid)
      catch
        :exit, _reason -> {:error, :session_down}
      end
    else
      {:error, :session_down}
    end
  end

  defp validate_subscribe(params) do
    with :ok <- validate_legacy_fields(params),
         {:ok, tick_ms} <- validate_tick_ms(params),
         {:ok, state, profile} <-
           ApiParams.run_settings(params, :legacy_stream, :json, ~w(op tick_ms)) do
      settings = if profile == :studio, do: RunState.effective_settings(state)

      {:ok, [tick_ms: tick_ms] ++ RunState.session_opts(state), settings}
    end
  end

  defp validate_legacy_fields(%{"settings_version" => _version}), do: :ok

  defp validate_legacy_fields(params) do
    fields = ["op", "tick_ms" | RunState.option_fields(:legacy_stream)]

    case Map.keys(params) -- fields do
      [] -> :ok
      fields -> {:error, "unknown fields: #{fields |> Enum.sort() |> Enum.join(", ")}"}
    end
  end

  defp validate_tick_ms(params) do
    case Map.get(params, "tick_ms", @default_tick_ms) do
      value when is_integer(value) and value >= @min_tick_ms and value <= @max_tick_ms ->
        {:ok, value}

      _other ->
        {:error, "tick_ms must be an integer between #{@min_tick_ms} and #{@max_tick_ms}"}
    end
  end

  defp with_provenance(frame, nil) do
    frame
    |> Map.drop([:display_path_sets, :model_version])
    |> Map.update!(:metrics, &Map.delete(&1, :dsp_path_set))
  end

  defp with_provenance(frame, seed) do
    Map.merge(frame, %{
      effective_seed: SimFrame.effective_seed(seed, frame.tick),
      engine: Chronos.DSP.provenance(frame.metrics.radio.engine)
    })
  end

  defp encode_frame(frame) do
    payload = frame |> Map.put(:type, "frame") |> Jason.encode!()

    if byte_size(payload) > @max_frame_bytes do
      {:error,
       "frame is #{byte_size(payload)} bytes, over the #{@max_frame_bytes}-byte outbound cap"}
    else
      {:ok, payload}
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp encode!(payload), do: Jason.encode!(payload)

  defp closed_payload(reason) do
    encode!(%{type: "closed", reason: close_reason(reason)})
  end

  defp close_reason(:normal), do: "session_stopped"
  defp close_reason(:shutdown), do: "session_stopped"
  defp close_reason({:shutdown, _}), do: "session_stopped"
  defp close_reason(_reason), do: "session_down"

  defp error_reply(state, code, message) do
    {:reply, :ok, {:text, error_payload(code, message)}, state}
  end

  defp error_payload(code, message) do
    encode!(%{type: "error", code: code, message: message})
  end

  defp pid_to_string(pid), do: pid |> :erlang.pid_to_list() |> to_string()

  defp channel_model_string(:geometric), do: "geometric"

  defp channel_model_string({:statistical, profile}),
    do: "statistical:" <> Atom.to_string(profile)
end
