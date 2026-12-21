# PWA + native REST + cluster + hot-deploy — one app, one running process, zero downtime

Leonardo's four biggest independent pieces of infrastructure work,
combined into one small app:

- **A real, installable PWA** (`fixture/`) — manifest, a two-strategy
  service worker (cache-first shell, network-first-with-cache-fallback
  for `/api/`), served via `net.http_server.serve_static_cached` +
  `maybe_gzip` (same pattern as `examples/pwa_server.leo`/
  `examples/cluster_dashboard.leo`).
- **`driver.rest_gateway`** — three `callable public fn`s reachable from
  any external client (curl, a mobile app, another service) over plain
  HTTP/1.1 + JSON, no server-side bootstrap module needed (same pattern
  as `examples/rest_callable_demo`): `greeting()`, `primes(start, end)`
  (prime counting over a range), and `sort(numbers)` (quicksort). The
  latter two are backed by `compute.leo`'s ordinary, unmarked `public
  fn`s — no `local`/`sync`, no `import cluster.*` — so they're
  transparently cluster-dispatchable, same convention as
  `examples/rest_cluster_demo`. gRPC works exactly the same way, see
  `examples/grpc_callable_demo` — not wired into this particular demo to
  keep the story focused, but the same split applies verbatim.
- **`driver.cluster`** — a real 2-node cluster; the second node's
  presence shows up live in the PWA's own dashboard with no
  dashboard-specific propagation code (`cluster.state.peer_count()` is
  already cluster-wide).
- **Hot-deployment** (`docs/hot-deployment-design.md`) — the ONE
  function every consumer of this app calls into,
  `examples.pwa_live_demo.logic.greeting_message()`, gets swapped for a
  new build **while the process keeps running**, and every consumer
  (the PWA's own dashboard AND the native REST door) observes the new
  value on its very next request. No restart, no reload, no downtime.
- **Observability** (`cluster.custom_metrics`) — every call to
  `greeting`/`primes`/`sort` increments a counter (`stats.leo`) exposed
  two ways with zero extra server code: inline in the PWA dashboard's own
  `/api/dashboard` JSON, and as genuine Prometheus counters on
  `--obs-port`'s `GET /metrics/prometheus`, merged automatically with
  `driver.metrics`' own built-in cluster gauges (`peer_count`,
  `token_count`, `task_count`, `capacity_available_slots`).

## Screenshots

Real headless Chromium sessions against a live running cluster — no
mockups, every number and state below was genuinely produced by the app
(see `docs/status.md` for how each one was captured, including two real
gaps found and root-caused along the way rather than faked around).

| | |
|---|---|
| ![Dashboard with observability tiles, desktop dark](../../docs/screenshots/pwa-live-demo/observability-desktop-dark.png) | ![Dashboard with observability tiles, mobile light](../../docs/screenshots/pwa-live-demo/observability-mobile-light.png) |
| Dashboard — desktop, dark theme. Live peer/token/task tiles plus the `greeting`/`primes`/`sort` request-count tiles fed by `cluster.custom_metrics`. | Same view, mobile width, light theme — responsive layout, no separate mobile build. |
| ![Native REST door + Prometheus counters in a terminal](../../docs/screenshots/pwa-live-demo/terminal-primes-sort-observability.png) | ![Install button genuinely active via a real beforeinstallprompt](../../docs/screenshots/pwa-live-demo/install-prompt-desktop-dark.png) |
| `curl`ing `/api/primes/{a}/{b}` and `POST /api/sort` on the native REST door, then scraping `--obs-port`'s `/metrics/prometheus` — the counters match what's on the dashboard. | The app's own `Install` button, shown active because Chrome's real installability check passed (zero errors) and fired a genuine `beforeinstallprompt` — not a simulated click. |
| ![Install button, mobile light](../../docs/screenshots/pwa-live-demo/install-prompt-mobile-light.png) | ![Fully offline, shell + last-known dashboard served entirely from cache](../../docs/screenshots/pwa-live-demo/offline-cached-shell.png) |
| Same real install flow, mobile width, light theme. | Fully offline (every request blocked at the browser level, none reaching the server) — shell and last-known dashboard data served entirely from the service worker's own cache, pill correctly reading "offline — last known state". |
| ![Greeting flashing accent color right after a real hot-deploy](../../docs/screenshots/pwa-live-demo/hotdeploy-flash.png) | |
| Captured mid-transition right after `leonardo-c cluster hot-deploy` swapped `logic.leo` for `logic_v2.leo` on the already-running node-a — the greeting flashes accent-teal as it updates, node-b visible in the peer table, `Tokens: 2` reflecting the real admin RPC that just landed. Same process throughout, no restart. | |

## Why two ports, not one

The PWA's own same-origin API (`server.leo`'s `/api/dashboard` route)
and the native REST-callable API (`api.leo`'s `driver.rest_gateway`
door) are genuinely **separate listeners on separate ports**, not one
multiplexed server — `driver.rest_gateway`'s activation is entirely
runner-orchestrated (`--enable-rest --rest-port=<port>`), independent of
whatever TCP listener the app opens itself. A browser `fetch()` across
ports is cross-origin, and this SDK has no CORS support yet, so the PWA
polls its own same-origin route (`server.leo`) rather than the native
REST door directly. Both routes call the exact same underlying
`logic.greeting_message()`, so this is purely a "who's allowed to read
the response" concern, not a duplication of logic — see `api.leo`'s own
header comment for the full reasoning.

## Files

| File | Role |
|---|---|
| `logic.leo` / `logic_v2.leo` | The ONE hot-deployable module (`examples.pwa_live_demo.logic`) — same module name, two different bodies. `logic.leo` ships in the main app package; `logic_v2.leo` is built standalone and hot-deployed into the running node. |
| `compute.leo` | The actual work behind `/api/primes`/`/api/sort` — prime counting and an in-place quicksort, plain unmarked `public fn`s (transparently cluster-dispatchable). |
| `stats.leo` | Request counters for `greeting`/`primes`/`sort`, exposed both as plain ints (for the dashboard JSON) and as `CustomMetric` implementations polled into a Prometheus cache (`cluster.custom_metrics`). |
| `api.leo` | The native REST-callable front door (`callable public fn greeting()/primes()/sort()`, `driver.rest_gateway`) — a separate, external-facing surface calling `logic.greeting_message()`/`compute.*`, recording each call via `stats.leo`. |
| `server.leo` | The app's entry point: serves the PWA (`fixture/`) plus its own same-origin `/api/dashboard` route (live greeting + cluster stats + request counts, one fetch), and starts the metrics polling stream. |
| `fixture/` | The PWA itself — `index.html`, `manifest.webmanifest`, `sw.js`, `styles.css`, `app.js` (polls `/api/dashboard` every 2s, flashes the greeting text when it changes, shows live request counts). |
| `../../runtime/demo_pwa_live_hotdeploy.sh` | Starts a real 2-node cluster, curls all three REST endpoints, hot-deploys `logic` live, curls both doors again, and checks `--obs-port`'s health/metrics/Prometheus endpoints. |

## Run the full demo

```bash
runtime/demo_pwa_live_hotdeploy.sh
```

The script:

1. builds the main app package (`server.leo` + `api.leo` + `logic.leo` +
   `compute.leo` + `stats.leo`, `--cluster=enabled`) and the hot-deploy
   target (`logic_v2.leo` alone);
2. starts node-a — cluster seed, PWA on `:58180`, native REST on
   `:58903`, observability on `:58902`;
3. starts node-b — a pure cluster peer (`SERVE=0`, never binds the PWA
   or REST port), joins node-a via gossip;
4. asserts the PWA serves `index.html`, its own `/api/dashboard` shows
   `v1`'s greeting, `peer_count:1` (node-b's join, propagated with no
   extra code), and zero request counters; then calls the native REST
   door's `greeting`/`primes`/`sort` endpoints and checks their results
   (25 primes below 100, correct sort order);
5. runs `leonardo-c cluster hot-deploy <logic_v2.zip> --node=...` — a
   real mTLS admin-RPC round trip against the already-running node-a —
   and asserts it reports `examples.pwa_live_demo.logic` as `CHANGED`;
6. asserts BOTH doors now return `v2`'s greeting, that the dashboard's
   request counters reflect the calls made in step 4, and that the PWA's
   own `index.html` still serves fine — same process throughout, no
   restart;
7. checks `--obs-port`'s `GET /health/ready`, `GET /metrics`, and
   `GET /metrics/prometheus` — the latter polled for a few seconds since
   `cluster.custom_metrics.begin_polling()` caches on a 2s timer, not on
   every scrape — and asserts the app's own `leonardo_pwa_*_requests_total`
   counters show up alongside `driver.metrics`' built-in gauges.

## Run it by hand / open it in a browser

```bash
PWA_ROOT=examples/pwa_live_demo/fixture leonardo-c run examples/pwa_live_demo/server.leo
open http://127.0.0.1:8080/
```

Cluster-wide, same convention as `pwa_server.leo`/`cluster_dashboard.leo`'s
own header comments — see `server.leo`'s header for the exact two-node
invocation. Add `--enable-rest --rest-port=<port>` to the seed node to
also open the native REST door:

```bash
curl http://127.0.0.1:<port>/api/greeting
curl http://127.0.0.1:<port>/api/primes/0/100
curl -X POST -H 'Content-Type: application/json' \
    -d '{"numbers":[5,3,8,1,9,2,7,4,6]}' \
    http://127.0.0.1:<port>/api/sort
```

Add `--obs-port=<port>` to also open the observability surface (fully
automatic — no app code needed beyond the `begin_polling()` call already
in `server.leo`):

```bash
curl http://127.0.0.1:<port>/health/ready
curl http://127.0.0.1:<port>/metrics
curl http://127.0.0.1:<port>/metrics/prometheus
```

## Prerequisites

This repo built: `cargo build` (compiler) and `make -C runtime` (SDK +
runtime + default-driver zip, which already bundles both
`driver.rest_gateway` and `driver.rpc_gateway`) from the repo root.
