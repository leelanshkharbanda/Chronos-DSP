# API hardening: Hammer rate limits, proxy client IPs, bounded requests, raw WebSocket streaming

Status: accepted

Chronos locks API abuse bounds and the streaming design from the rate-limit
research while keeping the single-node, no-auth showcase posture (ADR 0001,
[docs/design/api-hardening.md](../design/api-hardening.md)). The decisions:

- **Hammer 7 on ETS is the rate limiter**, with `:fix_window_per_key`
  windows. Each `/api/*` request charges a per-IP endpoint-class key
  (`simulate` 60/min, `export` 10/min, `scenes` 20/min, generic `api`
  60/min) and one global backstop (`600/min`). WebSocket connects get a
  separate 10/min per-IP and 60/min global brake. Denial is `429` with
  `Retry-After` (milliseconds rounded up to seconds, floor 1), `no-store`,
  and `{"error":"rate limited"}`.
- **Client IPs come from `remote_ip` only when a proxy is configured.**
  Fly trusts `fly-client-ip`; Render uses `x-forwarded-for` with known proxy
  ranges (or an explicit `cf-connecting-ip` header). Forwarded headers are
  disabled by default because trusting them without a proxy lets clients
  spoof their address.
- **Requests are bounded at the transport and parser layers.** The body cap
  drops from 8 MB to 1 MB and the query-string cap to 8 KiB; Cowboy uses
  `idle_timeout: 30_000` and `max_keepalive: 100`; Ranch uses
  `num_conns_sups: 1, max_connections: 2_048` so the connection cap is
  global for HTTP and WebSocket together instead of plug_cowboy's effective
  ~1.6M. Jason's iterative decoder means the body cap, not a depth option,
  bounds JSON nesting.
- **Non-LiveView streaming is a raw `Phoenix.Socket.Transport` handler** at
  `/api/socket/websocket`, owning one `Chronos.SimServer` session with
  `subscribe`/`stop`/`ping` ops and a frame JSON contract that reuses
  `Chronos.SimFrame`. Inbound frames are capped at 64 KiB, outbound frames
  at 256 KiB, and the tick chain schedules the next frame only after the
  previous push completes (halt on a slow consumer, never an unbounded
  queue). Session lifecycle is the LiveView lifecycle: the socket process
  owns the session, the session monitors its owner, and the socket pushes a
  `closed` frame when the session goes down.
- **No URL API version prefix and no OpenAPI document yet.** Changes stay
  additive under `/api/*`; the CSV contract keeps its explicit `version`
  query parameter; a breaking JSON change starts `/api/v2`. A spec is
  deferred until a third-party client exists, to avoid a hand-maintained
  document drifting from the controllers.

## Considered options

- `plug_attack`: maintained only nominally (last release 2021), defaults to
  `403` instead of `429`, and still needs the proxy-IP fix. Rejected.
- A custom ETS limiter: ~40 lines to own correctness, cleanup, and IPv6
  formatting that Hammer already tests. Rejected.
- Redis or distributed ETS now: extra infrastructure for a single-node
  showcase; the backend can change if the posture does. Deferred.
- Trusting `X-Forwarded-For` unconditionally: simplest, but spoofable when
  directly exposed, and wrong on Render without proxy ranges. Rejected.
- A Jason nesting-depth option: Jason has none, and its iterative decoder
  makes the body cap sufficient. Not needed.
- Phoenix channels for streaming: a serializer/join protocol for a single
  stream per connection. Raw transport is smaller. Rejected.
- Drop-oldest frame coalescing: the tick chain already keeps at most one
  frame in flight, so there is no queue to coalesce. Not implemented.
- Versioned URLs and a generated OpenAPI spec now: no third-party consumer
  yet; the cost is maintenance without a user. Deferred.

## Consequences

- The per-IP budgets are only correct if `CLIENT_IP_SOURCE` matches the
  deployment; a misconfigured proxy setting throttles the proxy or trusts
  spoofed headers. `docs/DEPLOYMENT.md` documents the flags and
  `docs/SECURITY.md` the trust warning.
- Hammer's ETS counters are per node: a multi-node deployment would need a
  shared backend, matching the existing single-node caveat for scenes.
- Budgets are starting points; a load test should calibrate them before a
  public launch.
- `/api/socket/websocket` is unauthenticated like the rest of the API; the
  Ranch cap and connect brake bound it, and the session caps bound per-frame
  cost.
- The 1 MB body cap is generous for every legitimate request (the scene
  store caps a scene at 64 KiB); clients sending larger bodies now get a
  JSON `413`.
