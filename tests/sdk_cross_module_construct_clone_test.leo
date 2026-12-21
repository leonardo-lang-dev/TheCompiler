# sdk_cross_module_construct_clone_test.leo — regression test for a real
# compiler crash found while writing examples/cluster_dashboard.leo
# (docs/status.md): constructing a new `HttpRequest` from a module that
# imports only `net.http_server` (never `net.http` directly) used to
# produce invalid LLVM IR ("use of undefined value '%arrclone.exit.N'")
# instead of a clean compile.
#
# Root cause: `HttpRequest` (declared in net.http_server) has a `headers:
# Array(HttpHeader)` field whose element type, `HttpHeader`, is declared
# in net.http — a module this test deliberately does NOT import. Codegen's
# `type_fields`/`type_owner` collection only ever walks each DIRECTLY
# imported module's own top-level declarations, never transitively, so
# `ensure_clone_generated("HttpHeader")` fails here by design (a real,
# documented gap, not something this test tries to close). Before the fix
# (compiler/src/codegen.rs, gen_constructor_call's field-clone fallback),
# the partial IR `emit_array_deep_clone` had already pushed into `buf`
# before that failure (loop head/body, no exit label) survived the `Err`
# propagating out via `?` — the fallback swallowed the error but not the
# malformed IR already emitted. Fixed by snapshotting `buf.len()` before
# the clone attempt and truncating back to it on `Err`, so a genuine
# clone-unavailable gap degrades to the same "detach-only, leak-on-
# construction, safe under arbitrary sharing" fallback `Fn`/`Any` fields
# already get, instead of a compiler crash.
#
# `req1.headers` (a field read, not a provably-fresh constructor argument)
# is what actually exercises the buggy clone-fallback path in
# `gen_constructor_call` — passing a fresh `[]` literal directly would take
# a different, already-safe codegen path and never touch it.
module tests.sdk_cross_module_construct_clone_test

import net.http_server
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    HttpRequest: req1 = HttpRequest("GET", "/", "", "HTTP/1.1", [], [])
    HttpRequest: req2 = HttpRequest(req1.method, "/other", req1.query, req1.version, req1.headers, req1.body)

    t.assert_eq_string("cross-module-constructed HttpRequest keeps its own method", req2.method, "GET")
    t.assert_eq_string("cross-module-constructed HttpRequest gets its own path", req2.path, "/other")
    t.assert_eq_int("cross-module clone of an empty Array(HttpHeader) field preserves length", req2.headers.len(), 0)
    t.assert_eq_string("original HttpRequest is untouched by the second construction", req1.path, "/")

    t.print_summary("cross-module Array(Named) field construction (compiler/src/codegen.rs gen_constructor_call type_fields transitivity gap)")
    return t.failed
