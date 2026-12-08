import Config

config :logger, level: :info

config :chronos,
  require_nif: false,
  build_env: config_env(),
  runtime_env: Atom.to_string(config_env())

config :chronos, ChronosWeb.Endpoint,
  url: [host: "localhost"],
  http: [
    ip: {127, 0, 0, 1},
    port: 4000,
    # Bound slowloris-style connection hoarding and per-connection request
    # counts. Header/line limits stay at Cowboy's already-tight defaults.
    protocol_options: [idle_timeout: 30_000, max_keepalive: 100],
    # plug_cowboy defaults to num_conns_sups = num_acceptors and
    # max_connections = 16_384, i.e. an effective ceiling of ~1.6M
    # connections. One connection supervisor makes max_connections a real
    # global cap for HTTP and WebSocket connections together.
    transport_options: [num_acceptors: 100, num_conns_sups: 1, max_connections: 2_048]
  ],
  render_errors: [
    formats: [json: ChronosWeb.ErrorJSON, html: ChronosWeb.ErrorHTML],
    layout: false
  ],
  pubsub_server: Chronos.PubSub,
  live_view: [signing_salt: "dev_live_view_signing_salt"],
  session_options: [
    store: :cookie,
    key: "_chronos_key",
    signing_salt: "dev_session_signing_salt"
  ]

# Anonymous API rate limits (see ChronosWeb.RateLimitPlug and
# docs/design/api-hardening.md). Runtime configuration, so a deployment can
# tune budgets without recompiling and tests can lower them.
config :chronos, :rate_limit,
  enabled: true,
  window_ms: 60_000,
  classes: %{"simulate" => 60, "export" => 10, "scenes" => 20, "api" => 60},
  global: 600,
  ws_connect: 10,
  ws_connect_global: 60

# Hard bound on concurrent simulation sessions (one per browser tab or raw
# WebSocket subscriber), enforced by Chronos.SimSupervisor. 512 is protective
# rather than a capacity target: it is above the ADR 0004 capacity estimate
# (>= 100 sessions per scheduler at 10 fps) on small hosts and a quarter of
# the 2 048-connection Ranch cap, leaving room for HTTP and static traffic.
# An over-cap start is refused with {:error, :max_children}.
config :chronos, :sim_max_children, 512

# Forwarded-header trust for client IPs. Empty means "not behind a proxy":
# conn.remote_ip stays the socket peer. Production sets this from
# CLIENT_IP_SOURCE / CLIENT_IP_HEADERS / CLIENT_IP_PROXIES.
config :chronos, :client_ip, []

config :phoenix, :json_library, Jason

erlang_root =
  System.get_env("ERLANG_ROOT") ||
    :code.root_dir()
    |> to_string()

config :chronos, Chronos.DSP.Native,
  env: [
    {"ERL_EI_INCLUDE_DIR",
     System.get_env("ERL_EI_INCLUDE_DIR") || Path.join(erlang_root, "usr/include")},
    {"ERL_EI_LIBDIR", System.get_env("ERL_EI_LIBDIR") || Path.join(erlang_root, "usr/lib")}
  ]

import_config "#{config_env()}.exs"
