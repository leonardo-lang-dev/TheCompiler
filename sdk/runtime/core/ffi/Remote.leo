# FFI boundary for the remote-execution primitives (runtime/scheduler.c).
#
# leo_task_invoke executes a Symbol Table function by qualified name
# ("module.fn") with the canonical remote-task signature
# `fn(Array(Byte)) -> Array(Byte)`. The C side validates — byte-for-byte
# against the Symbol Table's registered signature — that the named symbol
# is public AND has exactly that shape before calling it: the name arrives
# off the wire and is untrusted. out_status: 0 ok, 1 unknown symbol,
# 2 signature mismatch, 3 not public, 4 the body ran and failed (its
# reason: leo_task_invoke_last_reason). On non-zero status the returned
# array is empty. Used directly by v1 synchronous dispatch
# (cluster.scheduler.on_dispatch) and internally by __run_and_push below.
#
# §17 v2 adds the async fire-and-forget transport on top of the same
# canonical ABI:
#   leo_task_spawn      — hand `fn_name(payload)` to the worker pool and
#                          return immediately; the accept loop that calls
#                          this never blocks on user code.
#   leo_pending_register — register a UUID as an in-flight remote call.
#   leo_pending_cancel   — reclaim a registered UUID the caller already
#                          knows will never complete (a token/transport
#                          failure before anything was dispatched).
#   leo_pending_wait     — park until that UUID completes or times out,
#                          helping run local work while parked.
#   leo_pending_complete — deliver a result for a UUID, called when an
#                          inbound TaskResultNotice arrives;
#                          leo_pending_complete_code also carries the
#                          executing node's code and reason, which
#                          leo_pending_last_code/_reason read back after
#                          the wait (docs/checkpoint-epic-c.md C-D1).
#
# This is deliberately the ONLY C in the remote-execution path — the wire
# protocol, token validation, task ledger, and the app's own argument
# serde all live in Leonardo (cluster.rpc / cluster.scheduler). The C
# is irreducible: calling a function pointer resolved by name, and the
# thread-parking/pool-integration a fire-and-forget transport needs.
module runtime.core.ffi.Remote

public extern sync
    fn leo_task_invoke(qualified_name: String, payload: Array(Byte), out_status: *Int) -> Array(Byte)
    fn leo_task_spawn(fn_name: String, payload: Array(Byte)) -> ()
    fn leo_pending_register(uuid: String) -> Bool
    fn leo_pending_cancel(uuid: String) -> ()
    fn leo_pending_wait(uuid: String, timeout_ms: Int, out_status: *Int) -> Array(Byte)
    fn leo_pending_complete(uuid: String, ok: Bool, result: Array(Byte)) -> ()
    fn leo_pending_complete_code(uuid: String, code: Int, reason: String, result: Array(Byte)) -> ()
    fn leo_pending_last_code() -> Int
    fn leo_pending_last_reason() -> String
    fn leo_task_invoke_last_reason() -> String
    fn leo_pending_node_lost(node_id: String) -> ()
