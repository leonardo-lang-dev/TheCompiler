# cluster.custom_metrics — developer-defined Prometheus metrics
# (docs/k8s-autoscaling-metrics-design.md), on top of the built-in gauges
# driver.metrics already exposes (runtime/default-driver-src/metrics.leo,
# docs/driver-model.md §8). Where driver.metrics is a *driver-level*
# capability (its own package, dispatched via the extern FFI in
# cluster.observability.leo, resolved dynamically at load time — a
# concept the compiled app never sees the source of), this module is
# ordinary application-facing SDK: a developer implements `CustomMetric`,
# builds an `Array(CustomMetric)`, and hands it — indirectly, via a
# polling lambda — to `begin_polling()` below.
#
# Design history (see docs/status.md for the full narrative): the first
# two designs considered were rejected before this one. A per-metric
# "register a getter closure" API was rejected outright — a growing,
# unbounded registry of closures has no place to live (`static Array(T):
# x = []` fails at codegen — E016, module statics must be link-time
# literal-initialized) without inventing new compiler machinery for it.
# The next iteration — `Array(CustomMetric)` built once by the app and
# handed to a rendering helper directly — was closer, but exposed a real,
# previously-undocumented gap in the compiler: reading a trait-typed value
# back out of a container with no dynamic dispatch mechanism silently
# called the trait's own placeholder body instead of the concrete
# override (docs/ownership.md §9c). Fixed at the root (a genuine
# vtable/trait-object mechanism, entirely compiler-side, zero runtime
# changes) rather than routed around — see that section for the full
# design and the two further bugs (`.__clone` correctness, `Cursor(T)`
# capture) that surfaced building this feature end to end.
#
# The final shape: a STREAM, not a one-shot call. `Array(T)` cannot be a
# module-level `static` (same E016 constraint above), so there is no
# place to cache "the app's current metrics" between HTTP scrapes other
# than by continuously refreshing it. `begin_polling(poll, interval_ms)`
# starts two inline streams: one calls `poll` on a timer and PUSHES each
# batch through a real, independently-subscribable `Stream(Array(
# CustomMetric))` (`producer` below) — the same first-class mechanism
# every other background loop in this codebase uses (cluster.gossip's
# ticker, cluster.observability's own accept loop); the second
# (`cache_updater`) is this module's own internal subscriber, rendering
# each pushed batch to Prometheus text and caching it in a module-level
# `static String` — the one thing that CAN be a plain static, since it's
# scalar-shaped. `render_cached()` then serves that cache synchronously,
# with no lock/wait on the scrape path.
module cluster.custom_metrics

import os.time

# CustomMetric — the trait developers implement for their own metric
# types. Structural conformance (docs/leonardo-spec.md's "Structural
# conformance" section): any interface with these four methods satisfies
# it, no explicit "implements" declaration needed. Every method needs a
# placeholder body — the grammar has no signature-only ("abstract")
# method declaration (that section's own "Known limitation" note) — but
# unlike the pre-trait-object world, these bodies are not merely dead
# code: a value read back out of an `Array(CustomMetric)` (as
# `render`/`render_one` below do) dispatches through a real per-instance
# vtable to the CONCRETE override, never these defaults.
public interface CustomMetric
    fn name() -> String
        return ""

    fn help() -> String
        return ""

    fn metric_type() -> String
        return "gauge"

    fn value() -> Float
        return 0.0

# One HELP + one TYPE + one sample line — the same minimal legal
# Prometheus text-exposition shape driver.metrics' own gauge_block uses
# (runtime/default-driver-src/metrics.leo), generalized to whatever
# `metric_type()` the developer's override reports (gauge/counter/…)
# instead of hardcoding "gauge".
#
# `sync`, not the default modifier, on every function below whose
# signature carries a `CustomMetric`/`Array(CustomMetric)` value —
# load-bearing, not stylistic. A trait BOX (`emit_trait_box`,
# docs/ownership.md §9c) is a `{ vtable ptr, data ptr }` cell holding a
# raw FUNCTION POINTER — meaningless outside this process, the same
# category of value `*T` already is ("non serializabile — non
# attraversa i confini dei nodi," CLAUDE.md's FFI section). A
# default-modifier function is scheduler-dispatchable, which means
# codegen also generates a `.__wire` thunk for it (`docs/sdk-runtime.md`)
# in case the scheduler ever routes the call to another node — that
# thunk SERIALIZES every argument, including walking an `Array(Trait)`
# argument element-by-element through the trait's own generated
# `.__deserialize`. That generated deserializer is exactly as wrong for
# a boxed value as the `.__clone` bug this module's header already
# describes (docs/status.md has the full writeup): sized from the
# trait's own EMPTY field list, it allocates a garbage 0-byte "instance"
# and completely ignores the real bytes — silently corrupting every
# element, surfacing downstream as garbage `.value()` reads (nonsense
# floats, not a crash) the moment the call takes the wire path instead of
# a direct one. Root-caused via a cross-module repro that only broke
# when the array crossed a function-return boundary before reaching a
# CROSS-MODULE call — same-module calls, and every case that only ever
# takes the JIT's direct-dispatch path, never observably hit it, which is
# what makes `sync` here a genuine fix rather than a coincidence: it
# removes the wire thunk from existence for these functions, not just
# from this particular call pattern. The known compiler-level gap this
# exposes — no diagnostic yet rejects a trait-typed value in a
# default-modifier signature, unlike the analogous, already-enforced
# restriction for `*T`/C-ABI types (E018) — is documented in
# docs/status.md as unresolved follow-up work; every function here is
# marked `sync` today specifically so that gap is never reachable from
# this module's own public API.
sync fn render_one(m: CustomMetric) -> String
    String: block = "# HELP " + m.name() + " " + m.help() + "\n"
    block = block + "# TYPE " + m.name() + " " + m.metric_type() + "\n"
    block = block + m.name() + " " + (m.value() as String) + "\n"
    return block

# Renders a whole batch to Prometheus text-exposition format. Public so
# an app that wants to assemble its own scrape response directly (rather
# than going through begin_polling/render_cached below) can call it with
# a freshly-built Array(CustomMetric) at request time instead.
public sync fn render(metrics: Array(CustomMetric)) -> String
    String: body = ""
    Int: i = 0
    Int: n = metrics.len()
    loop
        match i >= n
            true => break
            false => ()
        body = body + render_one(metrics.get(i))
        i = i + 1
    return body

# "" until the first poll completes (or forever, if begin_polling is
# never called) — matching driver.metrics' own "absent is a
# configuration fact, not an error" philosophy: cluster.observability's
# prometheus_metrics_response() below treats an empty cache as "this app
# has no custom metrics," never as a failure.
static String: g_rendered_cache = ""

# Starts the background polling loop described in this module's own
# header comment. `poll` is called once per `interval_ms` on its own
# detached thread (`producer`'s body) — never on the caller's thread, so
# this function itself returns immediately after wiring both streams up.
# Not named `start` — that identifier is an unconditional grammar
# keyword (the stream-start postfix operator, `x.start`/`start stream
# NAME` — see cluster.gossip.leo's own header comment for the exact trap
# this avoids; confirmed empirically here too during development).
public sync fn begin_polling(poll: fn() -> Array(CustomMetric), interval_ms: Int) -> ()
    stream producer(Array(CustomMetric))
        loop
            Array(CustomMetric): batch = poll()
            push batch
            os.time.sleep_millis(interval_ms)

    Cursor(Array(CustomMetric)): cur = producer.subscribe()
    producer.start

    stream cache_updater(Int)
        loop
            match cur.read()
                Some(batch: Array(CustomMetric)) =>
                    g_rendered_cache = render(batch)
                    push 1
                None =>
                    push 0
                    close
    cache_updater.start
    return ()

# Synchronous read of the latest rendered batch — no lock, no wait; the
# scrape path (cluster.observability.prometheus_metrics_response) just
# reads whatever begin_polling's background loop last wrote. `sync` for
# the same reason cluster.state's own public API is sync (see that
# module's header comment): `g_rendered_cache` is this NODE's own cache
# — a scheduler-dispatched read landing on a different node would
# silently return that node's cache instead, a correctness bug wearing
# the same shape as the trait-serialization one described above, just
# for a plain `static String` instead of a trait-boxed array.
public sync fn render_cached() -> String
    return g_rendered_cache
