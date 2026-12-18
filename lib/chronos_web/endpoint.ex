defmodule ChronosWeb.LiveSocket do
  @moduledoc """
  The `/live` LiveView socket, with the same connect-time brake as
  `/api/socket`.

  WebSocket upgrades bypass endpoint plugs, so `/live` charges its connects to
  the same Hammer keys as `ChronosWeb.ApiSocket` (`{:ws, :connect, ip}` and
  `{:ws, :connect, :global}`, see `ChronosWeb.RateLimitPlug.check_ws_connect/2`)
  in `connect/3`. That bounds reconnect churn per client IP and across all
  clients before a LiveView process is ever spawned; the Ranch connection cap
  remains the hard bound on concurrent connections (ADR 0005).

  A denied connect returns `{:error, {:rate_limited, retry_after_ms}}`, which
  the transport's `:error_handler` renders as the API's JSON 429 (with
  `Retry-After` and `no-store`) instead of Phoenix's default empty 403.
  """

  use Phoenix.LiveView.Socket

  alias ChronosWeb.ClientIp
  alias ChronosWeb.RateLimitPlug

  # No `@impl` here: `use Phoenix.LiveView.Socket` also generates `id/1`
  # without an `@impl`, and mixing the two would make the compiler warn.
  def connect(_params, socket, connect_info) do
    if ChronosWeb.DesktopAccess.allow_live?(connect_info) do
      case RateLimitPlug.check_ws_connect(ClientIp.socket_address(connect_info)) do
        :allow -> {:ok, socket}
        {:deny, retry_after_ms} -> {:error, {:rate_limited, retry_after_ms}}
      end
    else
      :error
    end
  end

  @doc """
  Renders a refused connect: a rate-limited one gets the JSON 429 shape shared
  with the HTTP API and `/api/socket`; anything else stays a plain 403.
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
end

defmodule ChronosWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :chronos

  # Phoenix compiles `force_ssl` into the endpoint pipeline at build time, but
  # this app needs FORCE_SSL/PHX_SCHEME to be runtime settings (the same image
  # runs locally with TLS off and behind a TLS-terminating proxy in production).
  # This plug applies Plug.SSL from the runtime config instead.
  plug(:runtime_force_ssl)

  @force_ssl_cache_key {__MODULE__, :force_ssl_state}

  # `:peer_data` and `:x_headers` feed the connect brake's per-IP key
  # (ChronosWeb.LiveSocket), exactly as on `/api/socket`.
  socket("/live", ChronosWeb.LiveSocket,
    websocket: [
      connect_info: [
        :peer_data,
        :x_headers,
        session: {__MODULE__, :runtime_session_options, []}
      ],
      error_handler: {ChronosWeb.LiveSocket, :handle_error, []}
    ]
  )

  socket("/api/socket", ChronosWeb.ApiSocket,
    websocket: [
      connect_info: [:peer_data, :x_headers],
      max_frame_size: 65_536,
      timeout: 60_000,
      error_handler: {ChronosWeb.ApiSocket, :handle_error, []}
    ]
  )

  plug(:runtime_session)
  plug(ChronosWeb.DesktopAccess)

  plug(Plug.Static,
    at: "/",
    from: :chronos,
    gzip: false,
    only: ~w(favicon.svg)
  )

  plug(Plug.Static,
    at: "/assets",
    from: :chronos,
    gzip: true,
    # `:only` matches the first path segment, so serve the whole vendor dir.
    only: ~w(app.js app.css local_projects.css local_sweeps.css js vendor)
  )

  plug(Plug.Static,
    at: "/phoenix",
    from: :phoenix,
    gzip: true,
    only: ~w(phoenix.js phoenix.min.js)
  )

  plug(Plug.Static,
    at: "/live",
    from: :phoenix_live_view,
    gzip: true,
    only: ~w(phoenix_live_view.js phoenix_live_view.min.js)
  )

  plug(Plug.RequestId)
  plug(Plug.Telemetry, event_prefix: [:phoenix, :endpoint])
  plug(ChronosWeb.TelemetryPlug)
  plug(ChronosWeb.ClientIp)
  plug(ChronosWeb.RateLimitPlug)

  @parsers [
    parsers: [:urlencoded, :multipart, ChronosWeb.ApiParams.JSONParser],
    pass: ["*/*"],
    query_string_length: 8_192,
    json_decoder: Phoenix.json_library()
  ]
  @default_parser Plug.Parsers.init([length: 1_000_000] ++ @parsers)
  @project_parser Plug.Parsers.init([length: Chronos.Project.max_bytes() + 65_536] ++ @parsers)
  plug(:request_parsers)

  # This must run before method override and the router's format negotiation.
  plug(ChronosWeb.ApiParams.RequestPlug)
  plug(Plug.MethodOverride)
  plug(Plug.Head)
  plug(ChronosWeb.Router)

  def runtime_session_options do
    :chronos
    |> Application.fetch_env!(__MODULE__)
    |> Keyword.fetch!(:session_options)
  end

  defp runtime_force_ssl(conn, _opts) do
    case :persistent_term.get(@force_ssl_cache_key, :uninitialized) do
      :uninitialized ->
        state = init_force_ssl()
        :persistent_term.put(@force_ssl_cache_key, state)
        apply_force_ssl(conn, state)

      state ->
        apply_force_ssl(conn, state)
    end
  end

  defp init_force_ssl do
    case Application.get_env(:chronos, __MODULE__, [])[:force_ssl] do
      opts when is_list(opts) ->
        opts
        |> Keyword.put_new(:host, {__MODULE__, :host, []})
        |> Plug.SSL.init()

      _ ->
        nil
    end
  end

  defp apply_force_ssl(conn, nil), do: conn
  defp apply_force_ssl(conn, state), do: Plug.SSL.call(conn, state)

  defp request_parsers(
         %{method: "POST", path_info: ["studio", "projects", "import"]} = conn,
         _opts
       ) do
    conn = Plug.Conn.fetch_session(conn)

    opts =
      if ChronosWeb.LocalProjects.local_request?(conn), do: @project_parser, else: @default_parser

    Plug.Parsers.call(conn, opts)
  end

  defp request_parsers(conn, _opts), do: Plug.Parsers.call(conn, @default_parser)

  defp runtime_session(conn, _opts) do
    opts = runtime_session_options()
    Plug.Session.call(conn, Plug.Session.init(opts))
  end
end
