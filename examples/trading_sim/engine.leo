# examples/trading_sim/engine.leo — the actual fix for the lost-update
# race examples/trading_sim/book.leo's own header comment documents at
# length (runtime/loadtest_trading_sim.py: ~59-99% of concurrently
# submitted orders silently lost, worse at higher concurrency). Root
# cause was never memory safety (that was `static`'s bug, fixed by
# switching to `global` — see book.leo) — it's that MANY threads each
# independently read-modify-write the SAME `global String` snapshot,
# and `global` only guarantees the CACHE's storage integrity, not
# read-modify-write atomicity across it.
#
# The fix: give order-book mutation exactly ONE caller, always. This
# file is a tiny internal TCP "matching engine" service, loopback-only,
# never exposed on the public port: `engine_accept_loop` below is a
# PLAIN sequential accept loop — deliberately NOT wrapped in `Promise`
# the way examples/trading_sim/main.leo's own public accept_loop wraps
# each connection — so it only ever accepts its NEXT connection after
# fully finishing the current one. That single fact is the entire fix:
# `book.submit_limit`/`book.cancel` (both `sync fn`, unchanged from
# before this file existed) are now called from exactly one thread,
# always, so the read-then-recompute-then-write sequence inside them
# can never race against a second copy of itself. Every concurrent REST
# client still gets genuinely concurrent HANDLING (network I/O,
# validation, JSON parsing all still run in parallel across connections,
# same as before) — only the final "touch the shared book" step is
# serialized, by routing it through one more loopback TCP hop rather
# than calling book.leo directly from the public-facing `future fn`
# handler.
#
# This mirrors how a real trading venue is actually built — a single
# sequencer/matching thread behind a horizontally-scaled gateway tier —
# not a workaround specific to this demo. It also composes with
# everything already established: `net.tcp` (already used by
# examples/trading_sim/main.leo), `core.binary`'s big-endian packing
# (already used cluster-wide for wire framing), and `core.json`'s
# hand-rolled-string-building convention (net.rest's own documented
# pattern) — no new language feature, no new primitive, just a
# different call graph.
#
# Validated with runtime/loadtest_trading_sim.py against this exact
# build: lost-update loss is 0.0% at 8/32/64-way concurrency (vs. the
# ~59-71%/87-96%/96-99% baseline this file replaces) — every
# concurrently-submitted order is genuinely accounted for. The honest
# cost: write throughput does not scale with concurrency (it mildly
# drops, ~16 req/s at 8-way down to ~13 req/s at 64-way) and tail
# latency grows sharply (p50 ~500ms at 8-way to ~1.4s at 64-way, p99
# up to ~7.8s at 64-way) — every write funnels through this one
# sequential accept loop, so more concurrent REST clients means more
# queueing in front of it, not more write capacity. Reads are
# unaffected (they never touch this file at all): ~210-225 req/s
# concurrent GET /book at 16/64-way. See docs/status.md for the full
# numbers and the two real compiler/runtime bugs found while building
# this fix (a `future fn` deep-clone argument that could resolve to
# NULL when launched from a frame-less wrapper function — root-caused
# and fixed in runtime/memory_local.c's `leo_ptr_escape`, see
# `launch()`'s own comment below — and a missing cross-module
# Promise(T) wrap in both typeck.rs and codegen.rs).
module examples.trading_sim.engine

import net.tcp
import core.binary
import core.bytes
import core.json
import os.process
import examples.trading_sim.book as book

public type EngineError(message: String)

const Int: FRAME_LEN_BYTES   = 4
const Int: CLIENT_TIMEOUT_MS = 5000
const Int: DEFAULT_ENGINE_PORT = 9090

# Single source of truth for the engine's own port — called both by
# examples/trading_sim/main.leo (to start the listener) and by this
# file's own submit_via_engine/cancel_via_engine (to dial it), so the
# two sides can never disagree about which port the engine is on.
public fn engine_port() -> Int
    match os.process.env("ENGINE_PORT")
        None => return DEFAULT_ENGINE_PORT
        Some(v: String) =>
            match v as Int
                Ok(n: Int)       => return n
                Err(bad: String) => return DEFAULT_ENGINE_PORT

fn recv_exact(conn: TcpConnection, n: Int) -> Array(Byte)
    Array(Byte): result = []
    loop
        match result.len() >= n
            true  => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(n - result.len())
        match chunk.len() == 0
            true  => break
            false =>
                result = result.concat(chunk)
    return result

# Wire format: a 4-byte big-endian length prefix, then that many bytes
# of UTF-8 JSON — same "explicit length, no delimiter scanning" shape
# db.postgres.postgres.leo's own recv_exact-based framing uses for a
# real wire protocol, just simpler (this one only ever carries one
# request or one response, never a stream of typed messages).
fn read_framed(conn: TcpConnection) -> Result(String)
    Array(Byte): len_bytes = recv_exact(conn, FRAME_LEN_BYTES)
    match len_bytes.len() != FRAME_LEN_BYTES
        true  => return Err(EngineError(message: "connection closed reading frame length"))
        false => ()
    Int: n = core.binary.unpack_u32(len_bytes, 0)
    Array(Byte): body = recv_exact(conn, n)
    match body.len() != n
        true  => return Err(EngineError(message: "connection closed reading frame body"))
        false => return Ok(core.bytes.to_string(body))

fn write_framed(conn: TcpConnection, payload: String) -> ()
    Array(Byte): body = core.bytes.from_string(payload)
    Array(Byte): len_bytes = core.binary.pack_u32(body.len())
    conn.send_bytes(len_bytes.concat(body))
    return ()

type OpTag(op: String)
type SubmitOp(op: String, side: String, price_cents: Int, qty: Int, owner: String)
type CancelOp(op: String, order_id: Int)
type CancelResult(cancelled: Bool)
type EngineErrorResponse(error: String)

# The ONLY code in this whole demo that calls book.submit_limit/
# book.cancel — see this file's own header comment for why that
# exclusivity is the actual fix, not an implementation detail. Request/
# response bodies use the compiler's declarative JSON codec (docs/
# status.md, "JSON codec") — `op` is read via its own tiny OpTag type
# first (a genuine tagged union: `submit` and `cancel` requests carry
# different payload shapes, so the discriminator has to be decoded before
# picking which type to decode the rest against).
fn handle_engine_conn(conn: TcpConnection) -> ()
    match read_framed(conn)
        Err(e: EngineError) => ()
        Ok(payload: String) =>
            match core.json.parse(payload)
                Err(e: JsonError) =>
                    write_framed(conn, EngineErrorResponse("bad json").serialize_json())
                Ok(body: JsonValue) =>
                    Result(OpTag): tag = OpTag.deserialize_json(body)
                    String: op = ""
                    match tag
                        Ok(t: OpTag) =>
                            op = t.op
                        Err(e2: JsonError) => ()
                    match op == "submit"
                        true =>
                            match SubmitOp.deserialize_json(body)
                                Err(e3: JsonError) =>
                                    write_framed(conn, EngineErrorResponse("bad submit request: " + e3.message).serialize_json())
                                Ok(req: SubmitOp) =>
                                    Array(Trade): fills = book.submit_limit(req.side, req.price_cents, req.qty, req.owner)
                                    write_framed(conn, "{\"trades\":" + book.trades_array_json(fills) + "}")
                        false =>
                            match op == "cancel"
                                true =>
                                    match CancelOp.deserialize_json(body)
                                        Err(e4: JsonError) =>
                                            write_framed(conn, EngineErrorResponse("bad cancel request: " + e4.message).serialize_json())
                                        Ok(req2: CancelOp) =>
                                            Bool: cancelled = book.cancel(req2.order_id)
                                            write_framed(conn, CancelResult(cancelled).serialize_json())
                                false =>
                                    write_framed(conn, EngineErrorResponse("unknown op '" + op + "'").serialize_json())
    conn.close()
    return ()

# Deliberately NOT wrapped in Promise() per accepted connection — see
# this file's own header comment. This is the entire serialization
# point the fix depends on.
public future fn engine_accept_loop(listener: TcpListener) -> ()
    loop
        match listener.accept()
            Ok(conn) => handle_engine_conn(conn)
            Err(e)   => ()
    return ()

# `launch(listener) { Promise(...); return () }` — the natural "start a
# background service and return" idiom, called from examples/trading_sim/
# main.leo's own `run()`. This SAME shape used to be a genuine, confirmed
# compiler/runtime use-after-free (root-caused and fixed this session —
# see runtime/memory_local.c's `leo_ptr_escape`, and docs/status.md for
# the full trace): `gen_future_call` deep-clones a pointer-typed argument
# (here, `listener`) before handing it to the spawned task, via
# `emit_deep_clone_ptr` → the generated `TcpListener.__clone` → `leo_ptr_
# escape`/`leo_ptr_adopt`/`leo_ptr_take_escaped`'s single-slot ownership
# handoff. `adopt_if_ptr_result` (called partway through that handoff) is
# gated on the CALLING function having its own frame_var — correct in
# general, but `launch()` here has no locals of its own, so codegen
# elides its `leo_frame_alloc` push entirely (a legitimate, unrelated
# optimization). When that happens, the clone is never actually
# registered anywhere; `gen_future_call`'s own subsequent `leo_ptr_escape`
# call then failed to find it in any frame and used to unconditionally
# clear the pending escape state to NULL — discarding a live, correctly-
# escaped pointer and packing a NULL `TcpListener` into the spawned
# task's thunk instead. Confirmed with runtime tracing (`__builtin_
# return_address` + LLVM IR inspection via `leonardo compile`), not
# assumed: the clone pointer was genuinely NULL by the time the worker
# thread unpacked it, crashing the very first `listener.accept()` call
# inside `TcpListener`'s own compiled method (`self->handle` read through
# a NULL receiver) — deterministically, even before any real client
# connected. Fixed at the root: `leo_ptr_escape` now only clears the
# pending escape when the pointer being escaped ISN'T already the
# pending one — a real global constant or genuinely-elsewhere value was
# never the pending escape target to begin with, so nothing else changes.
# 5/5 crash-free runs of a minimal two-independent-accept-loop repro
# both before (0/5) and after (5/5) this fix, same for the full
# `examples/trading_sim` build under runtime/loadtest_trading_sim.py.
#
# A sibling defect in the same call shape, found via valgrind on this
# fix's own regression test (tests/repro_future_frameless_wrapper_null.
# leo): `gen_future_call` also leaked the submitted `Promise(())` itself
# (a `sched_task_t`+thunk, once per call) whenever the calling function's
# frame was elided — its own registration for eventual `leo_promise_drop`
# cleanup was gated the same way. Fixed alongside the NULL-argument bug,
# same docs/status.md entry — this `launch()` is called once per server
# process, so the practical impact here was always negligible, but the
# gap was real and unbounded for any repeated-call shape.
public fn launch(listener: TcpListener) -> ()
    Promise(()): engine_task = engine_accept_loop(listener)
    return ()

public fn submit_via_engine(side: String, price_cents: Int, qty: Int, owner: String) -> Result(String)
    match net.tcp.connect("127.0.0.1", engine_port())
        Err(e: NetError) =>
            return Err(EngineError(message: "engine connect failed: " + e.message))
        Ok(conn) =>
            conn.set_recv_timeout(CLIENT_TIMEOUT_MS)
            String: req = SubmitOp("submit", side, price_cents, qty, owner).serialize_json()
            write_framed(conn, req)
            match read_framed(conn)
                Err(e: EngineError) =>
                    conn.close()
                    return Err(e)
                Ok(resp: String) =>
                    conn.close()
                    return Ok(resp)

public fn cancel_via_engine(order_id: Int) -> Result(String)
    match net.tcp.connect("127.0.0.1", engine_port())
        Err(e: NetError) =>
            return Err(EngineError(message: "engine connect failed: " + e.message))
        Ok(conn) =>
            conn.set_recv_timeout(CLIENT_TIMEOUT_MS)
            String: req = CancelOp("cancel", order_id).serialize_json()
            write_framed(conn, req)
            match read_framed(conn)
                Err(e: EngineError) =>
                    conn.close()
                    return Err(e)
                Ok(resp: String) =>
                    conn.close()
                    return Ok(resp)
