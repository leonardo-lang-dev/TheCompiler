# cluster.scheduler — §10 placement decision
# (docs/distributed-scheduler-architecture.md §10): "placement — whether
# a task executes locally or is routed to a specific peer — remains
# exclusively the scheduler's decision." Composes §8's capacity engine
# (runtime.core.ffi.Capacity), §9's node structures (cluster.state), and
# §7's wire mechanics (cluster.rpc) into the actual decision +
# orchestration flow, plus the real server-side handler functions
# cluster.rpc's handle_one dispatcher needs (Phase E deliberately left
# these as cluster.state's own caller's responsibility — this is that
# caller).
#
# §17 remote execution (v1) lives here on the receiving side: on_dispatch
# resolves DispatchRequest.fn_name in this node's Symbol Table via
# runtime.core.ffi.Remote.leo_task_invoke and executes it under the
# canonical remote-task ABI `public fn f(payload: Array(Byte)) ->
# Array(Byte)`. The payload stays opaque to THIS module — the handler and
# its caller agree on its contents (typically a compiler-generated `type`
# serialization), exactly the boundary dispatch_task always had. fn_name
# "" preserves the pre-§17 ledger-only dispatch (register the task,
# execute nothing). Still future work: arbitrary signatures (sig-driven
# marshalling), checksum-pinned code versions, and async/queued execution
# — v1 executes synchronously on the accept-loop thread, so a handler
# that itself dispatches BACK to its caller synchronously would deadlock
# (same single-thread accept-loop shape the two-node demo's header
# documents); handlers must not re-enter the wire toward their caller.
# "Local placement" from place_and_dispatch is still reported as a
# decision only, not executed by this module (the caller has its own
# local-execution path).
module cluster.scheduler

import runtime.core.ffi.Capacity as Capacity
import runtime.core.ffi.Remote as Remote
import runtime.core.ffi.TaskContext as TaskContext
import runtime.core.ffi.Journal as Journal
import runtime.core.ffi.Lease as Lease
import runtime.core.ffi.HotDeploy as HotDeploy
import cluster.state
import cluster.rpc
import cluster.protocol
import cluster.network
import cluster.gossip
import os.process
import os.time
import io.console

# result: the remote handler's returned bytes when the dispatch executed a
# fn_name; empty for local placement or ledger-only ("" fn_name) dispatch.
type PlacementOutcome(placed_locally: Bool, peer_id: String, token_id: String, result: Array(Byte))
type SchedulerError(message: String)

static String: g_node_id = ""
static String: g_cluster_name = ""
static Int: g_core_weight = 1
static Int: g_mem_weight_mb = 1
# TLS paths, needed for §17 v2's __run_and_push to dial the ORIGINAL
# caller back with the completed result — same structural reason
# cluster.gossip's own ticker stream keeps TLS config in statics rather
# than as parameters: __run_and_push's signature is FIXED to the
# canonical remote-task ABI (fn(Array(Byte)) -> Array(Byte)), so there is
# no room to pass extra arguments through leo_task_spawn/leo_task_invoke.
static String: g_ca_path = ""
static String: g_cert_path = ""
static String: g_key_path = ""

# docs/driver-model.md §3.3: hex SHA256 of THIS node's own loaded
# driver.globalmemory package, compared against every joining peer's
# own JoinRequest.driver_sig in on_join below.
static String: g_driver_sig = ""

# docs/driver-model.md §3.3a: hex SHA256 aggregate over EVERY module
# THIS node's own APPLICATION package bundles, compared against every
# joining peer's own JoinRequest.app_sig in on_join below — same
# rejection contract as g_driver_sig above, just scoped to the
# developer's own deployed code instead of the driver package.
static String: g_app_sig = ""

# Checked by cluster.bootstrap's accept loop each iteration — flipped to
# false by on_admin_shutdown below in response to a `leonardo-c cluster
# shutdown` admin call. Leonardo has no cross-thread atomics primitive
# (see cluster.state's own header comment) — plain `static Bool`, same as
# every other module-level config static here, is safe for this because
# the accept loop only ever READS it (once per iteration, between
# handle_one calls) and on_admin_shutdown only ever WRITES it, both on
# the SAME thread (the accept loop itself, since on_admin_shutdown runs
# synchronously inside handle_one, called from the accept loop) — no
# actual cross-thread race exists despite the lack of a primitive to
# prevent one.
static Bool: g_cluster_running = true

# Test-only hooks for the journal's multi-process tests
# (tests/run_journal_test.sh), read once by configure. Never set in
# production.
#   LEO_TEST_DROP_RESULT=<qualified fn>  on an executor: once that
#       function's completion has been flushed to the journal, the
#       answer is never sent and the task prints "RESULT dropped" and
#       blocks; the test then kills the node. The caller sees a lost
#       call whose result the journal holds.
#   LEO_TEST_NO_TOKENS=1  this node issues no tokens, so no peer sends
#       it work: a test can keep its caller out of the way.
#   LEO_TEST_LAPSE_TOKENS=<n>  this node refuses the first n dispatches of
#       each function in a row for their token (TOKEN_REFUSED), as it does
#       a token that lapsed on the way: the caller must wait for a fresh
#       one, not give up (tests/agents/lapsed).
static String: g_test_drop_result = ""
static Bool: g_test_no_tokens = false
static Int: g_test_lapse_tokens = 0
static Int: g_test_lapsed = 0
static String: g_test_lapsed_fn = ""

# Sets this node's identity, the per-task resource weights used by both
# choose_placement (judging OUR OWN local capacity) and on_slot (judging
# a REMOTE peer's request against our own capacity when we're the one
# being asked), and this node's mTLS identity (needed by call_remote and
# __run_and_push to dial other nodes). Called once at startup, before
# handle_one starts serving or choose_placement/place_and_dispatch get
# called.
public sync fn configure(node_id: String, cluster_name: String, core_weight: Int, mem_weight_mb: Int, ca_path: String, cert_path: String, key_path: String, driver_sig: String, app_sig: String) -> ()
    g_node_id = node_id
    cluster.state.set_self_id(node_id)
    g_cluster_name = cluster_name
    g_core_weight = core_weight
    g_mem_weight_mb = mem_weight_mb
    g_ca_path = ca_path
    g_cert_path = cert_path
    g_key_path = key_path
    g_driver_sig = driver_sig
    g_app_sig = app_sig
    match os.process.env("LEO_TEST_DROP_RESULT")
        Some(v: String) =>
            g_test_drop_result = v
        None => ()
    match os.process.env("LEO_TEST_NO_TOKENS")
        Some(v: String) =>
            g_test_no_tokens = v == "1"
        None => ()
    match os.process.env("LEO_TEST_LAPSE_TOKENS")
        Some(v: String) =>
            g_test_lapse_tokens = (v as Int) otherwise 0
        None => ()
    return ()

# LEO_TEST_LAPSE_TOKENS: whether to refuse this dispatch of fn_name.
sync fn test_lapse(fn_name: String) -> Bool
    match g_test_lapse_tokens > 0
        false => return false
        true => ()
    match fn_name == g_test_lapsed_fn
        false =>
            g_test_lapsed_fn = fn_name
            g_test_lapsed = 0
        true => ()
    match g_test_lapsed < g_test_lapse_tokens
        false => return false
        true =>
            g_test_lapsed = g_test_lapsed + 1
            io.console.println("[test] token of " + fn_name + " refused as lapsed (" + (g_test_lapsed as String) + ")")
            return true

# ── The decision ─────────────────────────────────────────────────────────

# Local-vs-remote placement policy. Checks local capacity first (§8) —
# if this node can already satisfy slots_needed, stay local (None):
# avoids an unnecessary network hop, the same "direct when nothing needs
# offloading" spirit reevaluate_one already applies locally, though this
# is new policy code, not a reuse of that function-pointer mechanism
# (see this module's header comment / docs §10 for why those can't share
# a code path). Otherwise scans the Peer Topography Ledger (§9) for
# peers advertising enough capacity, picking the lowest-RTT candidate;
# Some(node_id) if one qualifies, None (degrade to local) if not — never
# a hard failure, since local execution is always at least attemptable.
public sync fn choose_placement(slots_needed: Int) -> Option(String)
    Int: local_avail = Capacity.leo_capacity_available_slots(g_core_weight, g_mem_weight_mb)
    match local_avail >= slots_needed
        true => return None
        false =>
            Array(PeerInfo): peers = cluster.state.list_peers()
            String: best_id = ""
            Int: best_rtt = 0
            Bool: found = false
            Int: i = 0
            Int: n = peers.len()
            loop
                match i >= n
                    true => break
                    false => ()
                PeerInfo: p = peers.get(i)
                match p.capacity >= slots_needed
                    false => ()
                    true =>
                        match found == false or p.rtt_ms < best_rtt
                            true =>
                                best_id = p.node_id
                                best_rtt = p.rtt_ms
                                found = true
                            false => ()
                i = i + 1
            match found
                true => return Some(best_id)
                false => return None

# ── The orchestration (§10.1) ────────────────────────────────────────────

# The full request_slot -> token -> per-peer-queue -> dispatch_task flow.
# payload is an opaque, caller-supplied blob (see module header) — this
# function only decides where it goes and drives the wire calls that get
# it there; it never inspects payload's contents.
public sync fn place_and_dispatch(ca_path: String, cert_path: String, key_path: String, task_id: String, fn_name: String, payload: Array(Byte), slots_needed: Int) -> Result(PlacementOutcome)
    Array(Byte): no_result = []
    match choose_placement(slots_needed)
        None =>
            return Ok(PlacementOutcome(placed_locally: true, peer_id: "", token_id: "", result: no_result))
        Some(peer_id: String) =>
            match cluster.state.get_peer(peer_id)
                None =>
                    return Ok(PlacementOutcome(placed_locally: true, peer_id: "", token_id: "", result: no_result))
                Some(p: PeerInfo) =>
                    Peer: target = Peer(host: p.host, port: p.port)
                    # on_slot's return type is a plain Token, not
                    # Result(Token) — rejection (peer's own capacity check
                    # failed) is signaled by an empty token_id on an
                    # otherwise-successful RPC exchange, NOT by an
                    # RpcError. Must be checked explicitly here — an Ok
                    # with an empty token_id is a real, expected outcome
                    # (the peer momentarily lacks capacity), not a
                    # transport success.
                    Token: tok = cluster.rpc.request_slot(target, ca_path, cert_path, key_path, g_node_id, slots_needed) bail fn(e: RpcError) => SchedulerError("request_slot to " + peer_id + " failed: " + e.message)
                    match tok.token_id == ""
                        true =>
                            return Err(SchedulerError("peer " + peer_id + " rejected slot request (no capacity)"))
                        false => ()
                    match cluster.state.enqueue_for_peer(peer_id, payload)
                        false =>
                            return Err(SchedulerError("per-peer queue full for " + peer_id))
                        true => ()
                    Array(Byte): queued_payload = cluster.state.dequeue_for_peer(peer_id) bail fn() => SchedulerError("per-peer queue for " + peer_id + " emptied unexpectedly")
                    TaskResult: a = cluster.rpc.dispatch_task(target, ca_path, cert_path, key_path, tok.token_id, task_id, fn_name, queued_payload) bail fn(e: RpcError) => SchedulerError("dispatch_task to " + peer_id + " failed: " + e.message)
                    return when
                        a.ok == false => Err(SchedulerError("peer " + peer_id + " rejected dispatch: " + a.reason))
                        _ => Ok(PlacementOutcome(placed_locally: false, peer_id: peer_id, token_id: tok.token_id, result: a.result))

# ── Real cluster.rpc handle_one handlers ─────────────────────────────────
# Each has exactly the fn(...)->... shape handle_one expects. Config comes
# from the static vars configure() sets, not parameters, so no closures
# are needed to call these. Callers wanting to pass them to handle_one
# directly should wrap each in a one-line same-module lambda
# (fn(r: X) -> return cluster.scheduler.on_x(r)) rather than referencing
# them bare across the module boundary — bare cross-module fn-as-value
# hits an unfixed codegen path distinct from the same-module case Phase
# D's Gap 1 actually fixed (confirmed empirically: E012 "variabile
# esterna ... non trovata", the module-qualified-static-var resolver, not
# the function-value one — see tests/rpc_smoke_server.leo for the
# concrete workaround).

public sync fn on_join(req: JoinRequest) -> PeerExchange
    match req.cluster_name == g_cluster_name
        false =>
            return PeerExchange(accepted: false, node_id: g_node_id, cluster_name: req.cluster_name, reason: "unknown cluster name", network_snapshot: [], ai: "")
        true =>
            match req.driver_sig == g_driver_sig
                false =>
                    return PeerExchange(accepted: false, node_id: g_node_id, cluster_name: req.cluster_name, reason: "driver signature mismatch", network_snapshot: [], ai: "")
                true =>
                    match req.app_sig == g_app_sig
                        false =>
                            return PeerExchange(accepted: false, node_id: g_node_id, cluster_name: req.cluster_name, reason: "application package signature mismatch", network_snapshot: [], ai: "")
                        true =>
                            # Lease settings must agree cluster-wide (E-D8;
                            # cluster.rpc.lease_settings says why).
                            String: mine = cluster.rpc.lease_settings()
                            match req.lease_settings == mine
                                false =>
                                    return PeerExchange(accepted: false, node_id: g_node_id, cluster_name: req.cluster_name, reason: "lease settings mismatch: joiner has " + req.lease_settings + ", this node has " + mine + " (LEO_LEASE_RENEW_MS / LEO_LEASE_MS / LEO_LEASE_DRIFT_PCT / LEO_LEASE_CUTOFF_PCT must be the same on every node)", network_snapshot: [], ai: "")
                                true =>
                                    # One logical model name, one set of weights
                                    # (docs/agent-design.md §1.3 question 3).
                                    String: clash = cluster.state.model_conflict(req.node_id, req.ai)
                                    match clash == ""
                                        false =>
                                            return PeerExchange(accepted: false, node_id: g_node_id, cluster_name: req.cluster_name, reason: clash, network_snapshot: [], ai: "")
                                        true => ()
                                    cluster.state.upsert_peer(req.node_id, req.host, req.port, 0, 0)
                                    cluster.state.set_peer_ai(req.node_id, req.ai)
                                    return PeerExchange(accepted: true, node_id: g_node_id, cluster_name: req.cluster_name, reason: "", network_snapshot: cluster.network.snapshot().serialize(), ai: cluster.state.self_ai())

public sync fn on_slot(req: SlotRequest) -> Token
    # §8's capacity reading is live OS telemetry (/proc/stat, /proc/meminfo
    # sampled on a tick), not a stable value — under real host/CI load it
    # can transiently read fewer free cores than are actually about to be
    # available a moment later (confirmed empirically: 2/3 repeated
    # runtime/rpc_smoke_test.sh runs passed, 1/3 saw a spurious rejection on
    # this exact check). A short bounded retry absorbs that jitter here,
    # server-side, so callers see one RPC round trip and don't need their
    # own retry — a client-side retry would open extra TLS connections,
    # which tests/rpc_smoke_server.leo's fixed accept-count loop isn't
    # sized for. Bounded (5 attempts, 50ms apart => <=200ms of extra
    # latency worst case) so a genuinely saturated node still rejects
    # promptly rather than stalling the caller.
    match g_test_no_tokens
        true => return Token(token_id: "", peer_id: req.node_id, slots: 0, ttl_ms: 0)
        false => ()
    # An AI node's tokens carry agent calls only (runtime/node_state.c:
    # regular work never takes one). Its capacity is the model's, decode
    # concurrency and KV memory, not CPU cores (docs/agent-design.md
    # AI-D8), and driver.ai admits those calls itself: one waits for a
    # free sequence within its timeout_ms. The CPU reading says nothing
    # about that: llama.cpp's threads keep it near 100% while the model
    # writes, and so does any other process on the machine. Checking it
    # here refused every agent token on a busy machine, and an agent call
    # waits for a token without a deadline, so the caller hung (found by
    # the nightly sweep's valgrind stage: part 4's `failures` scenario
    # under a loaded machine, docs/status.md).
    match cluster.state.self_ai() == ""
        false =>
            match cluster.state.issue_token(req.node_id, req.n, 30000, false)
                Err(e: StateError) => return Token(token_id: "", peer_id: req.node_id, slots: 0, ttl_ms: 0)
                Ok(tok: Token) => return tok
        true => ()
    Int: attempts = 5
    Int: i = 0
    Bool: ok = false
    loop
        match i >= attempts
            true => break
            false => ()
        Int: avail = Capacity.leo_capacity_available_slots(g_core_weight, g_mem_weight_mb)
        match avail >= req.n
            true =>
                ok = true
                break
            false => ()
        i = i + 1
        match i >= attempts
            true => ()
            false => os.time.sleep_millis(50)
    match ok
        false =>
            return Token(token_id: "", peer_id: req.node_id, slots: 0, ttl_ms: 0)
        true =>
            match cluster.state.issue_token(req.node_id, req.n, 30000, false)
                Err(e: StateError) => return Token(token_id: "", peer_id: req.node_id, slots: 0, ttl_ms: 0)
                Ok(tok: Token) => return tok

public sync fn on_dispatch(req: DispatchRequest) -> TaskResult
    # Deliberately does NOT revoke the token here: revocation is its own
    # explicit lifecycle operation (§7's separate revoke_token op, §11.2's
    # emergency-throttling broadcast), not an automatic side effect of a
    # successful dispatch. A token authorizes dispatch within its TTL
    # window; it stays valid (and revocable) until it expires or a caller
    # explicitly revokes it.
    #
    # The task ledger entry is kept after a synchronous execution rather
    # than removed — it is what /tasks observability shows ("this node
    # accepted task X"); expiry/failure lifecycle is §11's domain.
    Array(Byte): no_result = []
    match cluster.state.token_valid(req.token_id)
        false =>
            return TaskResult(ok: false, reason: "invalid or expired token", result: no_result, code: cluster.protocol.TASK_CODE_NEVER_RAN)
        true =>
            match cluster.state.register_task(req.task_id, g_node_id)
                false =>
                    return TaskResult(ok: false, reason: "task registry full", result: no_result, code: cluster.protocol.TASK_CODE_NEVER_RAN)
                true =>
                    match req.fn_name == ""
                        true =>
                            # Ledger-only dispatch (pre-§17 behavior).
                            return TaskResult(ok: true, reason: "", result: no_result, code: cluster.protocol.TASK_CODE_OK)
                        false =>
                            # §17 v1 remote execution: resolve + run the
                            # canonical handler. The C side validates the
                            # symbol is public with the exact canonical
                            # signature — the wire name is untrusted.
                            Int: status = 0
                            Array(Byte): out = Remote.leo_task_invoke(req.fn_name, req.payload, &status)
                            Int: code = code_of_invoke_status(status)
                            match code == cluster.protocol.TASK_CODE_OK
                                true => return TaskResult(ok: true, reason: "", result: out, code: code)
                                false => return TaskResult(ok: false, reason: reason_of_invoke_status(status, req.fn_name), result: no_result, code: code)

# leo_task_invoke's status as a cluster.protocol.TASK_CODE_*
# (docs/checkpoint-epic-c.md C-D1): 1-3 mean the body never ran, 4 that it
# ran and failed.
sync fn code_of_invoke_status(status: Int) -> Int
    return when
        status == 0 => cluster.protocol.TASK_CODE_OK
        status == 4 => cluster.protocol.TASK_CODE_RAN_FAILED
        _ => cluster.protocol.TASK_CODE_NEVER_RAN

sync fn reason_of_invoke_status(status: Int, fn_name: String) -> String
    return when
        status == 0 => ""
        status == 1 => "unknown function: " + fn_name
        status == 2 => "signature mismatch (want fn(Array(Byte)) -> Array(Byte)): " + fn_name
        status == 3 => "not a public function: " + fn_name
        _ => fn_name + " " + Remote.leo_task_invoke_last_reason()

# ── §17 v2: async fire-and-forget remote execution ───────────────────────
# Design recap (docs/sdk-runtime.md §17): the caller's trampoline generates
# a UUID (== task_id, one identifier, not two namespaces) and dispatches
# fire-and-forget — the RECEIVING node's accept loop consumes a slot from
# its OWN token (the token was issued by THAT node's own on_slot in the
# first place; the caller never held a local copy to consume) and Acks
# acceptance immediately (on_dispatch_async below), handing execution to
# its OWN worker pool (leo_task_spawn), never running user code on the
# accept-loop thread itself (the exact hazard v1's synchronous on_dispatch
# risked). When that spawned execution finishes
# (__run_and_push), the EXECUTING node dials the ORIGINAL caller back with
# the result as an ordinary inbound request (on_task_result, on the
# caller's own accept loop) — the original dispatch connection already
# closed after its Ack. The caller's own call_remote is parked the whole
# time on leo_pending_wait, which this completion wakes.

# Packs everything the spawned __run_and_push needs into one buffer —
# leo_task_spawn's target must have the canonical fn(Array(Byte)) ->
# Array(Byte) shape (leo_task_invoke enforces this even for internally
# spawned calls), so there is no room for separate parameters the way
# on_dispatch_async itself receives.
type SpawnedCall(task_id: String, caller_node_id: String, fn_name: String, payload: Array(Byte), parent_task_id: String, occurrence: Int, session_id: String)

# Why on_dispatch_async refuses a call whose token this node doesn't hold
# (any more): the reservation lapsed. The caller's gateway tells it apart
# from other refusals (dispatch_token_refused).
const String: TOKEN_REFUSED = "invalid, expired, or exhausted token"

public sync fn on_dispatch_async(req: AsyncDispatch) -> Ack
    match test_lapse(req.fn_name)
        true => return Ack(ok: false, reason: TOKEN_REFUSED)
        false => ()
    match cluster.state.consume_token_slot(req.token_id)
        None =>
            return Ack(ok: false, reason: TOKEN_REFUSED)
        Some(remaining: Int) =>
            match cluster.state.register_task(req.task_id, g_node_id)
                false =>
                    return Ack(ok: false, reason: "task registry full")
                true =>
                    SpawnedCall: sc = SpawnedCall(task_id: req.task_id, caller_node_id: req.caller_node_id, fn_name: req.fn_name, payload: req.payload, parent_task_id: req.parent_task_id, occurrence: req.occurrence, session_id: req.session_id)
                    Remote.leo_task_spawn("cluster.scheduler.__run_and_push", sc.serialize())
                    return Ack(ok: true, reason: "")

# The spawned execution itself — runs on a worker pool thread, never the
# accept loop. Public (required: leo_task_invoke only calls PUBLIC
# symbols) but named with the same "__" convention as compiler-generated
# internals to signal it is not meant to be called directly. Its return
# value is discarded by leo_task_spawn's C side (see runtime.core.ffi.Remote's
# header comment) — the real result travels via notify_task_result below,
# not this fn's return.
public sync fn __run_and_push(packed: Array(Byte)) -> Array(Byte)
    SpawnedCall: sc = SpawnedCall.deserialize(packed)
    Int: status = 0
    # The task's context (docs/checkpoint-epic-d.md D-D2): its own id, its
    # parent and occurrence, current while its body runs, here and in the
    # work it offloads. Its own remote calls are stamped with it.
    TaskContext.leo_task_ctx_enter(sc.task_id, sc.parent_task_id, sc.fn_name, sc.occurrence)
    # The request's HTTP session, as on the caller (docs/http-session-
    # design.md S-D3): net.http_session.current() works here too.
    TaskContext.leo_task_ctx_set_session(sc.session_id)
    # The journal (D-D6, D-D7): started before the body, completed after,
    # with the result kept for a function that touches the world. Both
    # only queue an event (a no-op without a journal driver); the driver's
    # flusher places and sends them.
    String: base_fn = TaskContext.leo_task_ctx_fn()
    Bool: touches = Journal.leo_journal_touches(base_fn) != 0
    Journal.leo_journal_note_started(sc.task_id, sc.parent_task_id, base_fn, sc.occurrence, touches)
    Array(Byte): out = Remote.leo_task_invoke(sc.fn_name, sc.payload, &status)
    # Sealed while it ran (E-D5): its caller decided without it. It may
    # have finished without another I/O, so its gate never refused it; it
    # answers nobody all the same.
    match Lease.leo_lease_current_sealed()
        true =>
            status = 5
        false => ()
    # Fenced by its lease lapsing alone: one of its replicas stopped
    # acknowledging this node, while this node and the caller may both be
    # healthy. Nobody else would ever tell the caller, which waited
    # forever (found by the E10 campaign: kill a replica of a running
    # task). Asked before leaving the task, whose lease record it reads.
    Bool: lapsed = status == 5 and Lease.leo_lease_current_lapsed()
    TaskContext.leo_task_ctx_leave()
    # Fenced (docs/checkpoint-epic-e.md E-D4). Nothing more is journaled,
    # and the node goes on. Sealed or cancelled: its caller has decided
    # without it, or is gone, so no answer is sent. Lapsed: the caller is
    # told the call was lost, and decides as for a lost peer (its decider
    # seals, waits one lease and reads the journal). The task is already
    # stopped, so the decision can't be overtaken by its effects.
    Array(Byte): unused = []
    match status == 5
        true =>
            match lapsed
                true => notify_lost_for_lapse(sc)
                false => ()
            return unused
        false => ()
    Int: code = code_of_invoke_status(status)
    Journal.leo_journal_note_completed(sc.task_id, code, touches, out)
    match g_test_drop_result != "" and g_test_drop_result == base_fn
        true => drop_result_for_test(sc.task_id)
        false => ()
    String: reason = reason_of_invoke_status(status, sc.fn_name)

    # Resolved from OUR OWN Peer Topography Ledger by caller_node_id —
    # never a return address trusted off the wire (see AsyncDispatch's
    # own header comment). A caller that has since left the cluster
    # (get_peer -> None) has nothing to push to; dropped silently, same
    # as any other best-effort notification — the caller's own
    # leo_pending_wait timeout is what bounds that case, not this side.
    match cluster.state.get_peer(sc.caller_node_id)
        None => ()
        Some(p: PeerInfo) =>
            Peer: caller = Peer(host: p.host, port: p.port)
            match cluster.rpc.notify_task_result(caller, g_ca_path, g_cert_path, g_key_path, sc.task_id, code, reason, out)
                Err(e: RpcError) => ()
                Ok(a: Ack) => ()

    return unused

# The answer of a task fenced by its lease lapsing: LOST, so the caller's
# gateway hands it to the decider (or starts a pure callee again).
sync fn notify_lost_for_lapse(sc: SpawnedCall) -> ()
    match cluster.state.get_peer(sc.caller_node_id)
        None => ()
        Some(p: PeerInfo) =>
            Peer: caller = Peer(host: p.host, port: p.port)
            Array(Byte): none = []
            String: why = sc.fn_name + " was fenced on " + g_node_id + ": its lease lapsed (its journal replicas stopped acknowledging that node); the call may or may not have run"
            match cluster.rpc.notify_task_result(caller, g_ca_path, g_cert_path, g_key_path, sc.task_id, cluster.protocol.TASK_CODE_LOST, why, none)
                Err(e: RpcError) => ()
                Ok(a: Ack) => ()
    return ()

# LEO_TEST_DROP_RESULT (see the statics above): waits until the flusher
# has finished a pass that started after the completion was queued, so the
# entry is on its replicas, then never answers.
sync fn drop_result_for_test(task_id: String) -> ()
    Int: before = Journal.leo_journal_flush_count()
    Int: waited = 0
    loop
        match Journal.leo_journal_flush_count() >= before + 2 or waited >= 10000
            true => break
            false => ()
        os.time.sleep_millis(10)
        waited = waited + 10
    io.console.println("RESULT dropped " + task_id)
    loop
        os.time.sleep_millis(1000)
    return ()

public sync fn on_task_result(req: TaskResultNotice) -> Ack
    # A notice from a node without codes (ok false, code 0) still counts
    # as a failure.
    Int: code = req.code
    match req.ok == false and code == cluster.protocol.TASK_CODE_OK
        true =>
            code = cluster.protocol.TASK_CODE_FAILED
        false => ()
    Remote.leo_pending_complete_code(req.task_id, code, req.reason, req.result)
    return Ack(ok: true, reason: "")

# Caller-side entry point: makes an async round trip feel synchronous
# again to ITS caller (register + dispatch + park), matching Leonardo's
# call model (CLAUDE.md: every call blocks the caller) applied across the
# wire. `token_id`/`task_id` come from an already-issued token (see
# place_and_dispatch, which drives the same request_slot flow v1 used) —
# task_id doubles as the pending-call UUID. `token_id` was ISSUED BY THE
# REMOTE PEER (via request_slot/on_slot) and lives entirely in ITS OWN
# cluster.state — this caller holds the id only as a capability to
# present back, never a local copy of its slot count. Consuming a slot is
# therefore the RECEIVING node's job (on_dispatch_async's own
# consume_token_slot call, server-side) — call_remote must not also try
# to consume it from this process's own (unrelated) token table, which
# would always report "unknown token" for a peer-issued id.
#
# With no answer, returns TaskResult(ok: false, code: TASK_CODE_LOST) and
# never runs the function itself (docs/checkpoint-epic-c.md C-D5). Before
# epic C it ran the function locally on a timeout, which executed it twice
# whenever the peer had in fact run it. A call registered with a node
# (the gateway's) only times out once gossip has also evicted that node
# (leo_pending_wait, C-D7); the explicit remote_call builtin has no node
# and keeps its own timeout.
# Whether `s` starts with `p`.
sync fn begins(s: String, p: String) -> Bool
    match s.len() >= p.len()
        false => return false
        true => return s.substring(0, p.len()) == p

# 1 when call_remote came back Err without the call having started on the
# peer, else 0: its table was full (nothing sent), the peer refused it, or
# the connect failed (the request never left: rpc's call says so before
# sending anything). Sending such a call again runs nothing twice. Any
# other transport failure may come after the request went out, and the
# call may be running. The agent gateway (runtime/scheduler.c) calls it by
# name: an agent's call that never ran goes to the same AI node again.
public sync fn dispatch_never_started(r: Result(TaskResult)) -> Int
    match r
        Ok(t: TaskResult) => return 0
        Err(e: SchedulerError) =>
            Bool: unsent = begins(e.message, "duplicate or full pending-call table entry for ")
            Bool: refused = begins(e.message, "peer rejected async dispatch: ")
            Bool: no_connect = begins(e.message, "dispatch_task_async failed: connect to ")
            match unsent or refused or no_connect
                true => return 1
                false => return 0

# 1 when the peer refused the call for its token (TOKEN_REFUSED), else 0.
# The call never started, and the peer isn't failing: the reservation
# lapsed before the peer read it, which an AI node under load does (a
# token lives 30 s from when the AI node issued it, and the call's
# connection can wait longer than that behind the others). The agent
# gateway (runtime/scheduler.c) then waits for a fresh token, as a call to
# a full AI node does (docs/agent-design.md AI-D8), instead of counting it
# as the node failing.
public sync fn dispatch_token_refused(r: Result(TaskResult)) -> Int
    match r
        Ok(t: TaskResult) => return 0
        Err(e: SchedulerError) =>
            match e.message == "peer rejected async dispatch: " + TOKEN_REFUSED
                true => return 1
                false => return 0

# call_remote's Err message, "" for an Ok: for the agent gateway's log.
public sync fn dispatch_error_text(r: Result(TaskResult)) -> String
    match r
        Ok(t: TaskResult) => return ""
        Err(e: SchedulerError) => return e.message

public sync fn call_remote(peer: Peer, token_id: String, task_id: String, fn_name: String, payload: Array(Byte), timeout_ms: Int) -> Result(TaskResult)
    match Remote.leo_pending_register(task_id)
        false =>
            return Err(SchedulerError("duplicate or full pending-call table entry for " + task_id))
        true =>
            # Stamped from this thread's task context (D-D2, D-D3): the
            # task making the call, and which call of fn_name it is.
            String: parent_task_id = TaskContext.leo_task_ctx_current_id()
            Int: occurrence = TaskContext.leo_task_ctx_next_occurrence(fn_name)
            # And the HTTP session the call serves, "" outside a request.
            String: session_id = TaskContext.leo_task_ctx_session()
            match cluster.rpc.dispatch_task_async(peer, g_ca_path, g_cert_path, g_key_path, token_id, task_id, g_node_id, fn_name, payload, parent_task_id, occurrence, session_id)
                Err(e: RpcError) =>
                    Remote.leo_pending_cancel(task_id)
                    return Err(SchedulerError("dispatch_task_async failed: " + e.message))
                Ok(ack: Ack) =>
                    match ack.ok
                        false =>
                            Remote.leo_pending_cancel(task_id)
                            return Err(SchedulerError("peer rejected async dispatch: " + ack.reason))
                        true =>
                            Int: status = 0
                            Array(Byte): out = Remote.leo_pending_wait(task_id, timeout_ms, &status)
                            # An answer came (status 0 or 1) to a call made
                            # outside any task: the request is settled, and
                            # its DONE drops the task's entries and, through
                            # the directory's children records, its
                            # children's (D-D7, design §8.9). A call made
                            # inside a task leaves its child's entries to
                            # that task's own DONE: if the task is lost, its
                            # trail needs them. A lost call keeps them for
                            # the decider, until the TTL.
                            # A LOST notice (a task fenced by its lapsed
                            # lease says so) is an answer that settles
                            # nothing: the decider is about to read the
                            # entries. Sending DONE for it dropped them, and
                            # the trail came out empty (found by the E10
                            # campaign's reserve_kill).
                            Bool: settled = status == 0 or (status == 1 and Remote.leo_pending_last_code() != cluster.protocol.TASK_CODE_LOST)
                            match settled and parent_task_id == ""
                                true =>
                                    Journal.leo_journal_note_done(task_id)
                                false => ()
                            match status == 0
                                true =>
                                    return Ok(TaskResult(ok: true, reason: "", result: out, code: cluster.protocol.TASK_CODE_OK))
                                false =>
                                    match status == 1
                                        true =>
                                            String: why = Remote.leo_pending_last_reason()
                                            match why == ""
                                                true =>
                                                    why = "remote execution failed"
                                                false => ()
                                            return Ok(TaskResult(ok: false, reason: why, result: out, code: Remote.leo_pending_last_code()))
                                        false =>
                                            # status == 2: no answer. The call may or may not
                                            # have run on the peer, so it is never run again
                                            # here (docs/checkpoint-epic-c.md C-D5): the
                                            # caller decides. The gateway starts a pure
                                            # callee again elsewhere, and gives a callee that
                                            # touches the world fn.Interrupted.
                                            String: lost = "no answer from " + peer.host + ":" + (peer.port as String) + " for " + fn_name + " within " + (timeout_ms as String) + " ms: the call may or may not have run"
                                            return Ok(TaskResult(ok: false, reason: lost, result: out, code: cluster.protocol.TASK_CODE_LOST))

public sync fn on_heartbeat(req: HeartbeatRequest) -> Ack
    match cluster.state.heartbeat_task(req.task_id)
        false => return Ack(ok: false, reason: "unknown task")
        true => return Ack(ok: true, reason: "")

public sync fn on_revoke(req: RevokeRequest) -> Ack
    match cluster.state.revoke_token(req.token_id)
        false => return Ack(ok: false, reason: "unknown token")
        true => return Ack(ok: true, reason: "")

public sync fn on_leave(req: LeaveNotice) -> Ack
    cluster.state.remove_peer(req.node_id)
    return Ack(ok: true, reason: "")

# §6 gossip real handler: refreshes the caller's ledger entry with real
# capacity. RTT is preserved from whatever we already had on file,
# and the merge never clobbers the recorded host/port with
# gossip's blank ""/0 self-sample — blindly upserting req.host/req.port
# silently blanked out the real address on_join had recorded, on every
# gossip round after the first (found by running two live nodes and
# inspecting §12's /peers output after several ticker rounds; see
# docs/status.md). Reply's host/port are left ""/0 — the caller already
# knows exactly who it dialed.
#
# The merge is one atomic C call (cluster.state.merge_peer_telemetry →
# leo_topo_merge, single lock hold): rtt_ms is preserved (only the
# CALLER of an exchange can time its own round trip — see
# cluster.gossip.gossip_with), capacity/last_seen refresh, and host/port
# update only when the sample genuinely advertises them (non-blank), so
# a peer that DOES announce a new address gets it honored. An earlier
# version did a Leonardo-side get_peer + upsert_peer pair, which both
# left a race window (a concurrent on_leave between the two calls was
# resurrected by the write-back) and unconditionally discarded advertised
# addresses — both flagged in code review.
public sync fn on_peer_exchange(req: PeerSample) -> PeerSample
    cluster.state.merge_peer_telemetry(req.node_id, req.host, req.port, req.capacity)
    cluster.state.set_peer_ai(req.node_id, req.ai)
    Int: my_cap = Capacity.leo_capacity_available_slots(g_core_weight, g_mem_weight_mb)
    return PeerSample(node_id: g_node_id, host: "", port: 0, capacity: my_cap, ai: cluster.state.self_ai())

# ── Admin surface (CLI-driven `leonardo-c cluster list|shutdown|inspect`) ──

public sync fn on_admin_list(req: AdminListRequest) -> AdminListResponse
    Array(PeerInfo): peers = cluster.state.list_peers()
    Array(AdminPeerInfo): out = []
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        out.append(AdminPeerInfo(node_id: p.node_id, host: p.host, port: p.port, rtt_ms: p.rtt_ms, capacity: p.capacity, last_seen_ms: p.last_seen_ms))
        i = i + 1
    return AdminListResponse(self_node_id: g_node_id, peers: out)

# "" = every metric this node tracks in one response; a named metric
# returns just that field (the other two int fields are 0, meaningless —
# `found` is what the caller checks, per AdminInspectRequest's own
# comment).
public sync fn on_admin_inspect(req: AdminInspectRequest) -> AdminInspectResponse
    Int: pc = cluster.state.peer_count()
    Int: tc = cluster.state.token_count()
    Int: kc = cluster.state.task_count()
    match req.metric == ""
        true => return AdminInspectResponse(node_id: g_node_id, peer_count: pc, token_count: tc, task_count: kc, found: true)
        false =>
            match req.metric == "peer_count"
                true => return AdminInspectResponse(node_id: g_node_id, peer_count: pc, token_count: 0, task_count: 0, found: true)
                false =>
                    match req.metric == "token_count"
                        true => return AdminInspectResponse(node_id: g_node_id, peer_count: 0, token_count: tc, task_count: 0, found: true)
                        false =>
                            match req.metric == "task_count"
                                true => return AdminInspectResponse(node_id: g_node_id, peer_count: 0, token_count: 0, task_count: kc, found: true)
                                false => return AdminInspectResponse(node_id: g_node_id, peer_count: 0, token_count: 0, task_count: 0, found: false)

# scope "all" fans out to every peer THIS node currently knows about
# (scope "self", so each of them stops there — one level of fan-out, not
# a transitive flood; the demo's gossip-connected topology is small/
# fully-meshed enough that this reaches every node in practice) before
# shutting itself down too. Fan-out happens synchronously, same style as
# every other admin/control-plane RPC in this module — shutdown is not a
# hot path. The Ack for THIS request is written by handle_one's own
# respond() immediately after this function returns, before the accept
# loop's next iteration observes g_cluster_running == false and exits —
# so the caller always gets a real Ack, never a connection reset.
#
# notify_departure(): unconditionally, regardless of scope, tells every
# peer THIS node currently knows about that it's leaving — the graceful
# counterpart to cluster.gossip's failure-triggered eviction (see
# gossip.leo's own doc comment on gossip_with). A clean `leonardo-c
# cluster shutdown` is the one departure path that doesn't need to wait
# out a failed gossip round to be noticed: peers can drop this node from
# their routing candidate set (docs/driver-model.md §4.1) immediately
# instead of continuing to route to it until their own next gossip tick
# fails. Harmless (if redundant) for scope "all", since every notified
# peer is about to shut down too; errors are ignored the same way the
# scope-"all" shutdown fan-out below already ignores them (a peer that's
# already gone doesn't need telling).
sync fn notify_departure() -> ()
    Array(PeerInfo): peers = cluster.state.list_peers()
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        Peer: target = Peer(host: p.host, port: p.port)
        match cluster.rpc.gossip_leave(target, g_ca_path, g_cert_path, g_key_path, g_node_id)
            Err(e: RpcError) => ()
            Ok(a: Ack) => ()
        i = i + 1
    return ()

public sync fn on_admin_shutdown(req: AdminShutdownRequest) -> Ack
    notify_departure()
    match req.scope == "all"
        true =>
            Array(PeerInfo): peers = cluster.state.list_peers()
            Int: i = 0
            Int: n = peers.len()
            loop
                match i >= n
                    true => break
                    false => ()
                PeerInfo: p = peers.get(i)
                Peer: target = Peer(host: p.host, port: p.port)
                match cluster.rpc.admin_shutdown(target, g_ca_path, g_cert_path, g_key_path, "self")
                    Err(e: RpcError) => ()
                    Ok(a: Ack) => ()
                i = i + 1
        false => ()
    g_cluster_running = false
    return Ack(ok: true, reason: "")

# docs/hot-deployment-design.md §8.1/§8.4: the whole delicate sequence
# (load the new package additively, diff it, validate, retarget/
# register) is one C call behind runtime.core.ffi.HotDeploy — this
# handler is just the wire-status translation, same shape as every
# other on_admin_* handler in this module. out_status: 0 = applied,
# 1 = no changes, 2 = load/parse failure, 3 = refused (ineligible
# construct), 4 = not initialized (see leo_hotdeploy_apply's own doc
# comment in runner.c) — only 0 and 1 are reported `ok: true`, since
# "already up to date" is a successful no-op from the operator's
# perspective, not an error to retry.
public sync fn on_admin_hotdeploy(req: AdminHotDeployRequest) -> AdminHotDeployResponse
    Int: status = 0
    String: report = HotDeploy.leo_hotdeploy_apply(req.new_app_path, &status)
    match status == 0
        true => return AdminHotDeployResponse(ok: true, reason: "", report: report)
        false =>
            match status == 1
                true => return AdminHotDeployResponse(ok: true, reason: "", report: report)
                false => return AdminHotDeployResponse(ok: false, reason: report, report: "")

# Driver Model (docs/driver-model.md §3.4): OP_DRIVER_MSG is a single
# point-to-point channel shared by every driver-style consumer of it, so
# the first byte is always a route tag (cluster.rpc.driver_msg's own
# doc comment) — peeled here, then dispatched to whichever consumer
# actually owns the REST of the bytes' format:
#
#   - DRIVER_MSG_ROUTE_GLOBALMEMORY: the currently-loaded driver's own
#     `driver.globalmemory.on_wire_message`, resolved by qualified name
#     in this node's Symbol Table — the exact same leo_task_invoke
#     mechanism on_dispatch already uses for §17 remote execution, since
#     on_wire_message already has that mechanism's canonical
#     `fn(Array(Byte)) -> Array(Byte)` shape. A dispatch failure (driver
#     missing the symbol, wrong signature) degrades to an empty response
#     rather than a crash — the caller-side driver interprets an empty/
#     malformed response as its own routing failure.
#   - DRIVER_MSG_ROUTE_NETWORK: cluster.network.on_wire_message, called
#     directly (an ordinary Leonardo call, not leo_task_invoke) — unlike
#     the swappable driver.globalmemory package, cluster.network is a
#     fixed SDK module, always present, so it needs no qualified-name
#     reflection to reach.
#   - DRIVER_MSG_ROUTE_PEER_GOSSIP: cluster.gossip.on_peer_announce,
#     called directly for the same "fixed SDK module" reason as the
#     network route above — cluster-wide peer-topology propagation, see
#     cluster.gossip's own header comment.
#   - DRIVER_MSG_ROUTE_JOURNAL: `driver.journal.on_wire_message`, by
#     qualified name like the globalmemory route — the journal is a
#     driver another package can replace (docs/checkpoint-epic-d.md D-D4).
#
# An unrecognized route degrades to an empty response, same "malformed =
# routing failure, not a crash" convention as the missing-symbol case
# above.
public sync fn on_driver_msg(payload: Array(Byte)) -> Array(Byte)
    match payload.len() == 0
        true => return []
        false => ()
    Int: route = payload.get(0) as Int
    Array(Byte): rest = payload.copy(1, payload.len())
    match route == cluster.protocol.DRIVER_MSG_ROUTE_NETWORK
        true => return cluster.network.on_wire_message(rest)
        false =>
            match route == cluster.protocol.DRIVER_MSG_ROUTE_GLOBALMEMORY
                true =>
                    Int: status = 0
                    Array(Byte): out = Remote.leo_task_invoke("driver.globalmemory.on_wire_message", rest, &status)
                    return out
                false =>
                    match route == cluster.protocol.DRIVER_MSG_ROUTE_PEER_GOSSIP
                        true => return cluster.gossip.on_peer_announce(rest)
                        false =>
                            match route == cluster.protocol.DRIVER_MSG_ROUTE_JOURNAL
                                true =>
                                    Int: jstatus = 0
                                    Array(Byte): jout = Remote.leo_task_invoke("driver.journal.on_wire_message", rest, &jstatus)
                                    return jout
                                false =>
                                    match route == cluster.protocol.DRIVER_MSG_ROUTE_AI
                                        true =>
                                            Int: astatus = 0
                                            return Remote.leo_task_invoke("driver.ai.on_wire_message", rest, &astatus)
                                        false =>
                                            match route == cluster.protocol.DRIVER_MSG_ROUTE_AI_CHUNK
                                                true =>
                                                    Int: cstatus = 0
                                                    return Remote.leo_task_invoke("ai.core.on_chunk", rest, &cstatus)
                                                false => return []

# This node's id ("" before configure).
public sync fn self_id() -> String
    return g_node_id

# A driver message to the peer `peer_id` (OP_DRIVER_MSG on `route`), with
# this node's own TLS settings: for SDK code that talks to another node's
# driver, such as ai.core's prompt (docs/agent-design.md AI-D11).
public sync fn driver_call(peer_id: String, route: Int, payload: Array(Byte)) -> Result(Array(Byte))
    match cluster.state.get_peer(peer_id)
        None => return Err(SchedulerError("unknown peer " + peer_id))
        Some(p: PeerInfo) =>
            match cluster.rpc.driver_msg(Peer(host: p.host, port: p.port), g_ca_path, g_cert_path, g_key_path, route, payload)
                Err(e: RpcError) => return Err(SchedulerError(e.message))
                Ok(out: Array(Byte)) => return Ok(out)

# cluster.bootstrap's accept loop checks this once per iteration.
public sync fn should_keep_running() -> Bool
    return g_cluster_running
