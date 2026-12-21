# FFI boundary for the hot-deployment engine (runtime/runner.c's
# `leo_hotdeploy_apply`, docs/hot-deployment-design.md §8.4).
#
# One call does the whole v1 sequence: load the new package additively
# (reusing this process's own boot-time SDK+driver dependency list for
# the module-collision check), diff it against the active-module
# snapshot, refuse atomically if any changed/added module declares REST
# routes / `callable` fns / `global` vars / module-level `stream`s,
# re-register the Symbol Table for touched modules, and retarget/
# register `default fn` dispatch entries. The old `.so` is never
# `dlclose`d — see runner.c's own doc comment on `leo_hotdeploy_apply`
# and docs/status.md's "Hot deployment v1: the engine" entry for why.
#
# out_status: 0 = applied (the returned String is a human-readable
# per-module report), 1 = no changes (new package matches the active
# snapshot exactly), 2 = load/parse failure (bad path, corrupt zip,
# signature/hash mismatch, unresolvable `external_modules`), 3 = refused
# (a changed/added module declares a hot-deploy-ineligible construct —
# the returned String names which one), 4 = not initialized (called
# before `main()` finished its own boot sequence — should never happen
# for the real `on_admin_hotdeploy` call path, only reachable if this
# module were ever invoked before a node finishes booting).
#
# This is deliberately the ONLY C in the hot-deploy path, matching
# runtime.core.ffi.Remote's own "one call, all the delicate C-side
# orchestration behind it" shape — the control-channel wiring (wire
# protocol, mTLS auth, CLI) is entirely Leonardo (cluster.rpc /
# cluster.scheduler / cluster.admin_cli).
module runtime.core.ffi.HotDeploy

public extern sync
    fn leo_hotdeploy_apply(new_zip_path: String, out_status: *Int) -> String
