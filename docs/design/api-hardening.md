# API Hardening and Streaming — Design Lock

Status: locked · issue #23 · 2026-12-06

This is the settled design for the anonymous JSON API's abuse bounds and for
WebSocket streaming to non-LiveView clients. It is grounded in the
rate-limit research (`docs/research/api-rate-limits.md`, branch
`research/api-rate-limits`) and the public-showcase posture of
[ADR 0001](../adr/0001-public-showcase-posture.md). The decision record is
[ADR 0005](../adr/0005-api-hardening-and-streaming.md).

The deployment assumption throughout: one BEAM node behind a TLS-terminating
edge proxy (Fly.io or Render), no authentication, and per-request cost already
bounded by the scenario/path/sample/scene caps from earlier slices. Rate
limiting bounds aggregate abuse; it does not replace those per-request caps.

## Scope

Locked here:

1. Rate-limit mechanism, keys, budgets, and the 429 contract.
2. Client-IP trust behind Fly/Render.
3. Request hardening: body/query caps, Cowboy protocol options, Ranch
   connection limits, JSON nesting.
4. WebSocket streaming: endpoint, subscribe shape, frame contract,
   backpressure, lifecycle parity with `Chronos.SimServer`.
5. API versioning and OpenAPI documentation.
6. The uniform error contract.

## 1. Rate limiting

### 1.1 Mechanism

**Hammer 7 (ETS backend) in a small endpoint plug**, configured with the
`:fix_window_per_key` algorithm. Reasons:

- It is maintained, has zero runtime dependencies, and its counters are plain
  ETS `update_counter` operations (no GenServer round-trip per request).
- `:fix_window_per_key` anchors each key's window to its first hit, so
  boundaries are not globally synchronized. The theoretical 2× boundary burst
  remains (documented by Hammer) but is acceptable for a showcase.
- ETS is single-node, which matches ADR 0001 exactly. If the posture ever
  becomes multi-node, the backend changes to `Hammer.Redis` or the
  distributed-ETS guide; no application code changes.

Rejected: `plug_attack` (dormant since 2021, defaults to `403` not `429`, and
needs its own proxy-IP fix), a custom ETS plug (Hammer is the same code,
already tested), and Cowboy/Ranch built-ins (they bound connections and
message sizes, not request rate).

`Chronos.RateLimit` is started in the application supervision tree with a
one-minute cleanup period.

### 1.2 Keys and budgets

Every `/api/*` request is charged to **two** keys:

| Key | Window | Limit | Purpose |
| --- | --- | --- | --- |
| `{:api, "simulate", ip}` | 60 s | 60 | interactive demo use is bursty but human-scale |
| `{:api, "export", ip}` | 60 s | 10 | CPU-bound CSV generation |
| `{:api, "scenes", ip}` | 60 s | 20 | write/delete churn and disk churn |
| `{:api, "api", ip}` | 60 s | 60 | generic bucket for any other `/api/*` route |
| `{:api, :global}` | 60 s | 600 | **aggregate backstop** regardless of source-IP count |

The global key is the piece that actually protects a small VM from
distributed low-and-slow abuse; the per-IP keys provide fairness. Both keys
are charged even when one denies, so the backstop sees every attempt. On
denial the retry hint is the larger of the two buckets' remaining windows.

WebSocket connects get a separate connect-time brake (the long-lived
connection itself is bounded by Ranch, §3.3):

| Key | Window | Limit |
| --- | --- | --- |
| `{:ws, :connect, ip}` | 60 s | 10 |
| `{:ws, :connect, :global}` | 60 s | 60 |

These are starting points. They are runtime configuration
(`:chronos, :rate_limit`) and should be calibrated with a load test before a
public launch; the per-request caps make the worst case bounded in the
meantime.

### 1.3 Placement and ordering

The endpoint pipeline is:

```
ClientIp -> RateLimitPlug -> Plug.Parsers -> ApiParams.RequestPlug -> Router
```

Rate limiting runs **before** `Plug.Parsers`, so an over-budget request is
rejected before its body is read or JSON-decoded. WebSocket upgrades bypass
endpoint plugs (Phoenix dispatches sockets first), which is why the socket's
`connect/1` performs its own connect check using `connect_info`.

Only `/api/*` paths are limited. `/healthz` and `/readyz` stay unthrottled so
platform probes cannot be starved by API traffic.

### 1.4 429 contract

A denied request gets:

- status `429 Too Many Requests`;
- `Retry-After: max(ceil(retry_after_ms / 1000), 1)` (whole seconds, rounded
  up, floored at 1 so clients never see `Retry-After: 0`);
- `Cache-Control: no-store`;
- the uniform JSON body `{"error":"rate limited"}`.

The same shape is used for a denied WebSocket connect (via the socket's
`error_handler`), except that there is no response body over an upgraded
connection; the handshake response carries the JSON 429.

## 2. Client IP trust

`conn.remote_ip` is the proxy's address behind Fly/Render, so a naive per-IP
key throttles the proxy (everyone or no one). `ChronosWeb.ClientIp` wraps the
maintained `remote_ip` plug (1.3) and is enabled only when configured:

| `CLIENT_IP_SOURCE` | Headers | Notes |
| --- | --- | --- |
| unset / `none` / `direct` | none (disabled) | local dev and direct exposure; peer address is correct |
| `fly` | `fly-client-ip` | Fly Proxy overwrites the header; trust requires the app be reachable only through Fly |
| `render` | `x-forwarded-for` | Render appends to client-supplied XFF, so `CLIENT_IP_PROXIES` must list the Cloudflare/Render ranges; alternatively set `CLIENT_IP_HEADERS=cf-connecting-ip` |

`CLIENT_IP_HEADERS` (comma-separated) overrides the header list and
`CLIENT_IP_PROXIES` (comma-separated CIDRs) adds trusted proxies. RemoteIp
walks addresses last-to-first and stops at the first untrusted one, so
client-supplied leftmost entries are never trusted. **Never enable forwarded
headers when the app is directly reachable**, or clients can spoof their IP.

For WebSockets, endpoint plugs do not run; the endpoint declares
`connect_info: [:peer_data, :x_headers]` and `ChronosWeb.ApiSocket.connect/1`
resolves the address with the same parser (`ChronosWeb.ClientIp.socket_address/1`),
falling back to the transport peer.

## 3. Request hardening

### 3.1 Body and query caps

`Plug.Parsers` is configured with:

- `length: 1_000_000` (1 MB) instead of the 8 MB default. Over the cap raises
  `Plug.Parsers.RequestTooLargeError` → JSON `413`. Every legitimate request
  is far below this; the scene store's per-scene cap is 64 KiB.
- `query_string_length: 8_192` instead of the 1 MB default. Over the cap
  raises `Plug.Conn.InvalidQueryError` with `plug_status: 414`. Cowboy's
  default 8 000-byte request-line limit already rejects longer URLs, so this
  is defense-in-depth rather than the first line.

The global parser list stays `[:urlencoded, :multipart, :json]` because
LiveView form posts need urlencoded; scoping the API pipeline to JSON-only is
a documented follow-up, not part of this lock.

### 3.2 JSON nesting

Jason has no nesting-depth option, and does not need one: its decoder is
iterative (explicit stack, tail-recursive), so deep nesting grows the heap
linearly with input size rather than the BEAM call stack. The body cap is the
effective nesting bound (each level costs at least one byte). Atom keys
(`keys: :atoms`) are never used on user input.

### 3.3 Cowboy and Ranch

Endpoint `http` config:

```elixir
protocol_options: [idle_timeout: 30_000, max_keepalive: 100],
transport_options: [num_acceptors: 100, num_conns_sups: 1, max_connections: 2_048]
```

- `idle_timeout` 60 s → 30 s halves slow-connection hoarding.
- `max_keepalive` 1000 → 100 cycles proxy→app connections more often; cheap
  behind a proxy.
- Cowboy's header/line limits (8 000-byte request line, 100 headers, 4 KiB
  header value, 5 s request timeout, 1 MB `max_skip_body_length`) stay at
  their already-tight defaults; they produce `414`/`431` before app code.
- plug_cowboy defaults to `num_conns_sups = num_acceptors` and
  `max_connections = 16_384`, an effective ceiling of ~1.6M connections.
  `num_conns_sups: 1` makes `max_connections: 2_048` a real global cap for
  HTTP **and** WebSocket connections together (a WS upgrade is an in-process
  protocol takeover and stays one Ranch connection). Ranch's limit is soft
  under accept concurrency; 2 048 is generous for the showcase and far below
  file-descriptor limits.

## 4. WebSocket streaming

### 4.1 Endpoint and transport

`ChronosWeb.ApiSocket` is a raw `Phoenix.Socket.Transport` handler mounted at:

```
ws://<host>/api/socket/websocket
```

It is a raw handler rather than a Phoenix channel because there is exactly
one stream per connection and no topic multiplexing; a channel would add a
serializer and join protocol without a benefit. WebSocket options:

- `connect_info: [:peer_data, :x_headers]` for per-IP decisions at connect;
- `max_frame_size: 65_536` bounds inbound frames;
- `timeout: 60_000` reaps dead connections;
- `error_handler: {ChronosWeb.ApiSocket, :handle_error, []}` maps a
  rate-limited connect to a JSON 429.

The Ranch cap from §3.3 is the hard connection bound. `check_origin` keeps
its secure default (browser CSWSH protection); non-browser clients that send
no `Origin` header are allowed.

### 4.2 Subscribe shape

All client messages are JSON objects with an `"op"` field:

```json
{"op": "subscribe", "scenario": "orbit", "tick_ms": 100, "seed": 7}
```

| Field | Default | Validation |
| --- | --- | --- |
| `scenario` | `orbit` | one of `Chronos.Scenario.ids/0` |
| `tick_ms` | 100 | integer 20..2000 |
| `seed` | 7 | integer 0..4 294 967 295 |
| `sample_rate` | 48 000 | `Chronos.SampleRate` range |
| `noise_power` | 0.01 | number 0.0..1.0 |
| `tx_power` | 10 | integer 0..30 |

Unknown fields are rejected so typos fail loudly. One session per
connection: a second `subscribe` is an error until `stop`. `{"op":"stop"}`
ends the session and keeps the socket open for a new subscribe;
`{"op":"ping"}` answers `{"type":"pong"}`.

### 4.3 Frame contract

Server messages:

```json
{"type": "subscribed", "session_id": "<node-local pid string>", "scenario": "orbit", "tick_ms": 100}
{"type": "frame", "tick": 0, "time_s": 0.0, "bounds": {...}, "nodes": [...], "walls": [...], "paths": [...], "metrics": {...}, "dsp": {...}}
{"type": "stopped"}
{"type": "pong"}
{"type": "closed", "reason": "session_down" | "session_stopped"}
{"type": "error", "code": "...", "message": "..."}
```

A frame is exactly `Chronos.SimFrame.from_world/2` (the dashboard frame) with
a `type: "frame"` discriminator: same geometry, paths, metrics, and DSP
snapshot. `session_id` is opaque and node-local; clients must not parse it
beyond using it as an identifier.

Error codes: `invalid_json`, `missing_op`, `unknown_op`, `invalid_subscribe`,
`already_subscribed`, `not_subscribed`, `frame_too_large`, `session_failed`.

### 4.4 Lifecycle parity with SimServer

The socket process is the session owner, exactly like a LiveView process:

- `subscribe` starts a `Chronos.SimServer` through `Chronos.SimSupervisor`
  with `owner: self()`;
- `SimServer` monitors its owner and exits when the socket dies;
- the socket monitors the session and pushes `{"type":"closed"}` before
  closing when it goes down;
- `stop` terminates the session through the supervisor and flushes the
  monitor;
- `terminate/2` cancels the tick timer and stops any owned session (the owner
  monitor is the backstop for abnormal exits).

The session is `:temporary`, so a crashed session is never restarted; the
client reconnects and subscribes again.

### 4.5 Backpressure

**Halt, don't queue.** The next tick is scheduled only after the previous
frame has been handed to the transport, so at most one frame is in flight and
the outbound queue cannot grow. A slow consumer blocks the socket process;
the WebSocket idle timeout and the Ranch cap bound the damage. A frame larger
than 256 KiB (checked before sending) is replaced by a `frame_too_large`
error and the socket closes. Inbound frames are capped at 64 KiB by
`max_frame_size`; Cowboy closes a connection that exceeds it.

Deliberately not implemented: frame coalescing with drop-oldest (there is no
queue to coalesce), resumable streams, delta compression, and replay. They
add state without improving the showcase's bounded workload.

## 5. API versioning and OpenAPI

**Versioning.** The JSON API stays unversioned under `/api/*` for now:
additive changes only, with deprecated fields documented in the README and
CHANGELOG. The CSV metrics contract already has an explicit `version` query
parameter (1/2) because columns are positional. A breaking change to the JSON
shape will introduce `/api/v2` as a new scope and keep `/api/v1` (or the
current paths) during a transition. The error contract
(`{"error": message}`) is part of the API contract.

**OpenAPI.** No generated OpenAPI document is added in this slice. The API is
consumed by this repository's dashboard/tests and a handful of documented
curl examples; a hand-maintained spec would drift, and `open_api_spex` would
add a dependency and annotations for one consumer. The contract lives in the
README, this document, and the controller tests. If a third-party client
appears, generate the spec from `open_api_spex` annotations rather than
hand-writing it.

## 6. Error contract

Every API error is JSON `{"error": message}` with the appropriate status:

| Status | Source |
| --- | --- |
| 400 | malformed JSON/params, reserved fields, query on a write |
| 404 | unknown route or scene |
| 405 / 406 | method / content negotiation |
| 413 | body over the 1 MB cap |
| 414 | query over the cap or request line too long |
| 429 | rate limit (with `Retry-After`) |
| 500 | unexpected server error |

Successful deletes return `204` with an empty body. The HTML error renderer
stays for browser routes; `/api/*` clients get JSON.

## Deferred / open questions

- Per-IP **concurrent** WebSocket session caps beyond the connect brake
  (Ranch bounds the total; the brake bounds churn).
- Load-test calibration of the budgets above.
- Render proxy CIDRs are an operational input, not a stable published trust
  boundary; prefer Fly if this proves brittle.
- JSON-only `Plug.Parsers` in the `:api` pipeline (removes anonymous
  multipart disk writes).
- Ranch alarms/telemetry for 429 and connection-cap visibility.
- A generated OpenAPI document once a third-party client exists.
