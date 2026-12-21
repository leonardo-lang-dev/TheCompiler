# cluster.observability — §12 observability layer
# (docs/distributed-scheduler-architecture.md §12): "Local socket / CLI /
# API per node: GET /metrics, GET /tasks, GET /peers. Reads directly from
# §9's four in-memory structures — no new distributed mechanism, a local
# read-only view."
#
# Also serves GET /health/live and GET /health/ready — the two K8s probe
# paths from docs/leonardo-deployment-spec.md's Health Checks section
# (`livenessProbe`/`readinessProbe` hit this same port, 7701 in the spec's
# example). No new server: same route() dispatch, same JSON style.
#
# Pure Leonardo on top of net.tcp + cluster.state, same pattern every
# cluster.* module since §7 has used. A minimal HTTP/1.1 server, not a
# full one: parses only the request line (method is ignored — every route
# here is read-only, so treating any request as a GET is harmless), never
# reads a body (every route takes none), and closes after one response
# ("Connection: close" — matches this being a low-traffic diagnostic
# endpoint, not a hot path). Request-line splitting reuses
# core.strings.lines/split_whitespace directly — no new parsing primitive
# needed. JSON encoding goes through the compiler's declarative codec
# (docs/status.md, "JSON codec") via a handful of small fixed-shape
# `type` DTOs (MetricsSummary below; PeerInfo/TaskInfo from cluster.state)
# — each route's own array framing ("[" ... "]") is still hand-rolled,
# since the codec only covers object-shaped values.
#
# The background accept loop is a stream (Stream(T)'s intended role,
# same reuse cluster.gossip already established) — `stream server(Int)`
# pushes 1/0/-1 per request served/failed/accept-failed for basic
# scalar observability. A pointer-typed element would be safe here too:
# `.read()` gives an independent copy (see cluster.gossip's header
# comment and `tests/sdk_stream_pointer_clone_test.leo`); a plain Int is
# all this stream needs to carry.
#
# Every function in this module is `sync` — not a style choice, a
# correctness requirement the §12 line above ("a local read-only view")
# already stated in prose but the code never actually enforced. Two
# distinct hazards, both closed by the same fix: (1) `handle_one` takes a
# raw `TcpConnection` — a bare Int handle meaningful only on the node
# that accepted it (docs/driver-model.md §7's exact "TcpConnection can
# never be smuggled onto another node" hazard, which is WHY net.tcp's own
# `TcpConnection.with()` is `sync`); a default-modifier `handle_one`
# would have made this module vulnerable to the identical class of bug.
# (2) every response body reads process-local state (`cluster.state`,
# now itself `sync` for the same reason — see that module's own header
# comment for the full incident) — a default-modifier `route`/
# `metrics_json`/`prometheus_metrics_response`/etc. call site would still
# be legally schedulable to a different node the moment ordinary
# default-modifier calls actually cross nodes (they don't yet in the
# current runtime — `runtime/scheduler.c`'s dispatch trampoline only ever
# offloads to an idle thread in this SAME process — but the language's
# own documented contract for the default modifier is "any node in the
# cluster," and the compiler already builds the full dispatch-pointer/
# trampoline machinery for it regardless of visibility, private helpers
# included; matching the contract now is the fix, not waiting for a
# future runtime change to make it exploitable first).
module cluster.observability

import net.tcp
import cluster.state
import cluster.custom_metrics
import core.strings
import core.bytes
import os.time

# driver.metrics dispatch primitives (runtime/scheduler.c, docs/driver-
# model.md §8) — resolved via the Symbol Table against whatever driver
# package is currently loaded, if any. Declared locally, matching net.tcp.
# leo's own local-extern-block precedent for driver.network: this FFI
# surface is specific to this module's own driver-dispatch wiring, not a
# general-purpose shared binding.
#
# Both entry points write a status code through their `*Int` out-param —
# 0 = success (return value populated), non-zero = driver.metrics absent
# or misconfigured (1 = no driver.metrics at all, the normal/expected case
# for a driver package that never opts in; 2/3 = present but broken). This
# module only ever branches on "zero vs non-zero" (matching net.tcp's own
# found_out-style simplification) — there is no direct-FFI fallback to
# offer for a genuinely new capability like this one, so every non-zero
# status degrades the same way: a 404 on the Prometheus route.
extern sync
    fn leo_driver_metrics_render(status_out: *Int) -> String
    fn leo_driver_metrics_content_type(status_out: *Int) -> String

type ObsError(message: String)

# Fixed-shape DTO for the /metrics route, via the compiler's declarative
# JSON codec (docs/status.md, "JSON codec") — `PeerInfo`/`TaskInfo`
# (cluster.state.leo) are serialized the same way, per-element, in
# peers_json/tasks_json below.
type MetricsSummary(peer_count: Int, token_count: Int, task_count: Int)

# A raw Int handle, not a stored TcpListener/TcpConnection instance —
# `stream server` below has no parameter-passing mechanism (a stream's
# declared "params" are its element-type annotation, not real call
# args), so it can only read config from statics; the stream body
# re-wraps this raw handle via net.tcp.wrap_listener_handle() (TcpListener
# now has a `private construct` — that function is the sanctioned way
# back in from outside net.tcp, not a bare constructor call). 0 is a harmless placeholder before
# bind() runs — serve_background() is only ever meant to be called after
# a successful bind(), same "caller does setup in order" convention
# cluster.scheduler.configure()/place_and_dispatch already rely on with
# no defensive "was configure() called" check either. (Module-level
# statics must be literal-initialized — link-time resolved, not
# Leonardo-executed — so an actual sentinel like -1 can't be the
# initializer here; see E016.)
static Int: g_listener_handle = 0

# Binds the listening socket synchronously so a caller sees a real
# Result — bind failures (port already in use, etc.) need to be reported
# to whoever is standing up this node, not swallowed inside a background
# thread with nowhere to report to.
public sync fn bind(port: Int) -> Result(Bool)
    TcpListener: l = net.tcp.listen(port) bail fn(e: NetError) => ObsError("listen failed: " + e.message)
    g_listener_handle = l.handle
    return Ok(true)

# A node counts as ready once it has at least one known peer — a
# freshly-started, still-isolated node (gossip handshake in flight) is
# alive but not yet meaningfully part of the cluster. This is why the
# deployment spec's readiness probe carries a longer
# `initialDelaySeconds` than the liveness probe: it gives the gossip
# exchange time to populate cluster.state before K8s starts routing
# traffic here. Public so tools.deploy.health's non-HTTP readiness()
# check can reuse the exact same definition instead of duplicating it.
public sync fn is_ready() -> Bool
    return cluster.state.peer_count() > 0

sync fn live_json() -> String
    return "{\"alive\":true}"

sync fn ready_json() -> String
    return "{\"ready\":" + bool_str(is_ready()) + "}"

sync fn bool_str(b: Bool) -> String
    match b
        true => return "true"
        false => return "false"

sync fn metrics_json() -> String
    return MetricsSummary(cluster.state.peer_count(), cluster.state.token_count(), cluster.state.task_count()).serialize_json()

# The comma-join logic lives once in core.strings.join — peers_json and
# tasks_json each just render their elements into an Array(String) via
# PeerInfo/TaskInfo's own `.serialize_json()` (the compiler's declarative
# JSON codec, docs/status.md). No top-level JSON array codec exists (only
# object-shaped `type`/`interface` values), so the "[" ... "]" framing
# still has to be hand-rolled here.
sync fn peers_json() -> String
    Array(PeerInfo): peers = cluster.state.list_peers()
    Array(String): parts = []
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        parts.append(peers.get(i).serialize_json())
        i = i + 1
    return "[" + core.strings.join(parts, ",") + "]"

sync fn tasks_json() -> String
    Array(TaskInfo): tasks = cluster.state.list_tasks()
    Array(String): parts = []
    Int: i = 0
    Int: n = tasks.len()
    loop
        match i >= n
            true => break
            false => ()
        parts.append(tasks.get(i).serialize_json())
        i = i + 1
    return "[" + core.strings.join(parts, ",") + "]"

sync fn http_response_ct(status_line: String, content_type: String, body: String) -> Array(Byte)
    String: head = "HTTP/1.1 " + status_line + "\r\nContent-Type: " + content_type + "\r\nConnection: close\r\nContent-Length: " + (body.len() as String) + "\r\n\r\n"
    return core.bytes.from_string(head + body)

sync fn http_response(status_line: String, body: String) -> Array(Byte)
    return http_response_ct(status_line, "application/json", body)

# GET /metrics/prometheus — Prometheus text-exposition format, for
# GKE Managed Service for Prometheus / KEDA's Prometheus scaler / any
# other Prometheus-compatible scraper (docs/driver-model.md §8,
# docs/k8s-autoscaling-metrics-design.md). Deliberately a SEPARATE path
# from the existing GET /metrics above — that one stays JSON, unchanged,
# for whatever already reads it; this is new surface, not a replacement.
#
# No driver.metrics active is the normal, expected state for a driver
# package that never opts in (default driver DOES bundle one — see
# runtime/default-driver-src/metrics.leo — so out of the box this just
# works, but a custom --global-driver package need not carry it), so a
# 404 here is a configuration fact, not a crash — exactly the same
# "status 1 == fall back/degrade" philosophy net.tcp.leo already applies
# to driver.network. `cluster.custom_metrics` (application-defined
# metrics — see that module's own header for the full design) is
# APPENDED to whatever driver.metrics produced, never gating it: an app
# that calls `cluster.custom_metrics.begin_polling(...)` gets its own
# metrics merged into this same response with zero extra wiring: no
# driver package involvement (custom metrics are ordinary SDK code,
# compiled into the app itself, not a separate dlopen'd package), and no
# change to this route's own dispatch. An app with custom metrics but NO
# active driver.metrics still gets a 200 (custom metrics alone are a
# complete response); an app with neither still gets the pre-existing 404
# — `render_cached()` returns `""` until `begin_polling` is ever called,
# so this degrades to the exact behavior every existing test already
# covers.
sync fn prometheus_metrics_response() -> Array(Byte)
    Int: status = 0
    String: body = leo_driver_metrics_render(&status)
    String: custom = cluster.custom_metrics.render_cached()
    match status == 0
        false =>
            match custom == ""
                true => return http_response("404 Not Found", "{\"error\":\"driver.metrics not active\"}")
                false => return http_response_ct("200 OK", "text/plain; version=0.0.4; charset=utf-8", custom)
        true =>
            Int: ct_status = 0
            String: ct = leo_driver_metrics_content_type(&ct_status)
            String: combined = body + custom
            match ct_status == 0
                true => return http_response_ct("200 OK", ct, combined)
                false => return http_response_ct("200 OK", "text/plain; version=0.0.4; charset=utf-8", combined)

sync fn route(path: String) -> Array(Byte)
    match path == "/health/live"
        true => return http_response("200 OK", live_json())
        false =>
            match path == "/health/ready"
                true => return http_response("200 OK", ready_json())
                false =>
                    match path == "/metrics"
                        true => return http_response("200 OK", metrics_json())
                        false =>
                            match path == "/metrics/prometheus"
                                true => return prometheus_metrics_response()
                                false =>
                                    match path == "/peers"
                                        true => return http_response("200 OK", peers_json())
                                        false =>
                                            match path == "/tasks"
                                                true => return http_response("200 OK", tasks_json())
                                                false => return http_response("404 Not Found", "{\"error\":\"not found\"}")

# Handles ONE already-accepted request/response. Public so a caller (or a
# test) can drive it directly without needing the background stream —
# same shape as cluster.rpc.handle_one.
public sync fn handle_one(conn: TcpConnection) -> Result(Bool)
    # The request line can arrive split across TCP segments — a single
    # recv saw only the first fragment and answered a spurious 400
    # (flagged in code review). Accumulate until the first line is
    # complete (a "\n" byte arrives — "\n" is a single byte, so checking
    # each chunk suffices), the peer closes, or a 16 KB cap. Only the
    # request line is ever parsed (see header comment), so waiting for
    # the full \r\n\r\n header terminator would trade this bug for a
    # hang on clients that pause after sending the line.
    # The newline check runs before the concat. Historical note: this
    # ordering used to be LOAD-BEARING — Array.concat consumed its argument
    # (reading `chunk` after `raw.concat(chunk)` silently yielded an EMPTY
    # array, so a check placed after the concat never saw the newline and
    # blocked forever on a second recv — found here, with a standalone
    # repro). concat's argument semantics were fixed as part of the
    # compiler-debt pass (scalar-element arguments are left intact; see
    # docs/status.md), so either ordering is correct now.
    Array(Byte): raw = []
    loop
        match raw.len() >= 16384
            true => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(4096)
        match chunk.len() == 0
            true => break
            false =>
                Bool: line_done = core.strings.contains(core.bytes.to_string(chunk), "\n")
                raw = raw.concat(chunk)
                match line_done
                    true => break
                    false => ()
    match raw.len() == 0
        true => return Err(ObsError("connection closed before request"))
        false =>
            String: text = core.bytes.to_string(raw)
            Array(String): ls = core.strings.lines(text)
            match ls.len() == 0
                true =>
                    conn.send_bytes(http_response("400 Bad Request", "{}"))
                    return Ok(false)
                false =>
                    Array(String): parts = core.strings.split_whitespace(ls.get(0))
                    match parts.len() < 2
                        true =>
                            conn.send_bytes(http_response("400 Bad Request", "{}"))
                            return Ok(false)
                        false =>
                            String: path = parts.get(1)
                            conn.send_bytes(route(path))
                            return Ok(true)

# Background accept loop — the actual always-on server, started via
# serve_background() below. Not named `serve`/`start`/anything colliding
# with a stream postfix keyword (see cluster.gossip's own doc comment for
# the exact trap: `x.start` is unconditionally the stream-start postfix
# operator regardless of what follows it).
stream server(Int)
    loop
        TcpListener: l = net.tcp.wrap_listener_handle(g_listener_handle)
        match l.accept()
            Err(e: NetError) =>
                push (0 - 1)
                # accept() normally blocks, so this arm only runs when it
                # failed IMMEDIATELY — and a persistent failure (fd
                # closed, EMFILE, serve_background before bind) would
                # otherwise spin this detached thread at 100% CPU
                # (flagged in code review). Bounded backoff, not a
                # break: transient failures (EMFILE recovering) should
                # keep the endpoint alive.
                os.time.sleep_millis(200)
            Ok(conn: TcpConnection) =>
                match handle_one(conn)
                    Ok(v: Bool) =>
                        push 1
                    Err(e: ObsError) =>
                        push 0
                conn.close()

public sync fn serve_background() -> ()
    start stream server
    return ()
