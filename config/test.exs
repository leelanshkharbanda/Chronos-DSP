import Config

config :chronos, :require_nif, false

config :chronos, ChronosWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4001],
  server: true

# Keep the limiter in the pipeline but out of the way for the rest of the
# suite; rate-limit tests lower these budgets explicitly (and run sync).
config :chronos, :rate_limit,
  enabled: true,
  window_ms: 60_000,
  classes: %{"simulate" => 100_000, "export" => 100_000, "scenes" => 100_000, "api" => 100_000},
  global: 1_000_000,
  ws_connect: 100_000,
  ws_connect_global: 100_000
