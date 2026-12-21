# driver.contract — the shared, always-importable type a `global` variable's
# driver-dispatch codegen and any driver package's own `get`/`set`/`add`
# raise on failure.
#
# This exists to solve one specific problem: a driver's identity is a
# runtime choice (`--global-driver=<path.zip>`, or the shipped default),
# never known at compile time — see docs/driver-model.md §3. Leonardo's
# `catch <dotted-name>(...)` resolves the exception it names the same way
# any other cross-module reference resolves: against a module the calling
# code actually imports at compile time. So `GlobalVarError` can NEVER be
# declared inside `driver.globalmemory` itself — that module only exists
# inside whichever package got runtime-selected, and calling code can't
# import something it doesn't know the identity of. Declaring it here
# instead — a small module with no driver-specific content, imported
# identically by every driver package (to `raise` it) and force-bundled
# into any app package that declares a `global` var (to `catch` it,
# see compiler/src/main.rs's `program_declares_global_var`) — makes it a
# shared, statically-resolvable vocabulary type, exactly the same pattern
# `RpcError`/`Ack`/`TaskResult` already use in `cluster.rpc`.
#
# Leonardo's `exception` declarations carry no field list at the
# declaration site (fields are supplied ad-hoc at `raise`/`catch`); the
# convention every raise/catch site for this exception follows is:
#   raise GlobalVarError(code, message, driver)
#     code:    Int    — 0 = owning peer unreachable, 1 = driver-internal
#                        error, 2 = key not found (a miss), 3 = the local
#                        leo_task_invoke dispatch itself failed (broken
#                        driver package — unknown symbol/signature
#                        mismatch/not public). See docs/driver-model.md §5.
#     message: String — human-readable detail.
#     driver:  String — which driver raised it (empty when synthesized by
#                        codegen's own leo_task_invoke status check rather
#                        than by the driver's own code, per §5 point 3).
module driver.contract

exception GlobalVarError
