# sdk_structural_conformance_test.leo — end-to-end coverage for Go-style
# structural interface conformance (docs/leonardo-spec.md's "Structural
# conformance"): a zero-field interface with >=1 method (a "trait") is
# satisfied by any differently-named concrete interface whose method set
# matches, with no shared declaration or explicit "implements" needed.
#
# Covers: two unrelated concrete interfaces (TcpLike, TlsLike) both
# structurally satisfying one trait (Sendable) via one shared function,
# for both a distributed (default-modifier, scheduler-dispatched) and a
# `sync` (direct-call) callee — codegen's `ensure_fn_monomorphized`
# generates one concrete specialization of the shared function PER
# concrete argument type, so this also proves idempotency (calling with
# the same concrete type twice reuses the same specialization) and that
# two different concrete types produce two independently correct
# specializations rather than one clobbering the other.

module tests.sdk_structural_conformance_test

import core.testing

interface Sendable
    fn send_bytes(data: Array(Byte)) -> Int
        return 0

    fn label() -> String
        return ""

interface TcpLike
    Int: conn_id

    fn send_bytes(data: Array(Byte)) -> Int
        return data.len()

    fn label() -> String
        return "tcp"

interface TlsLike
    Int: conn_id
    String: alpn

    fn send_bytes(data: Array(Byte)) -> Int
        return data.len() * 2

    fn label() -> String
        return "tls:" + alpn

fn describe(x: Sendable, data: Array(Byte)) -> String
    return x.label() + ":" + (x.send_bytes(data) as String)

sync fn describe_sync(x: Sendable, data: Array(Byte)) -> String
    return x.label() + ":" + (x.send_bytes(data) as String)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    TcpLike: tc = TcpLike(1)
    TlsLike: tl = TlsLike(2, "h2")
    Array(Byte): payload = [1 as Byte, 2 as Byte, 3 as Byte]

    # ── distributed (default-modifier) call path ────────────────────────
    String: r_tcp = describe(tc, payload)
    t.assert_eq_string("describe(TcpLike): label+len", r_tcp, "tcp:3")

    String: r_tls = describe(tl, payload)
    t.assert_eq_string("describe(TlsLike): label+len*2", r_tls, "tls:h2:6")

    # Idempotency: calling again with the SAME concrete type must reuse
    # the already-generated specialization and produce the same result,
    # not regenerate/duplicate/clobber it.
    String: r_tcp2 = describe(tc, payload)
    t.assert_eq_string("describe(TcpLike) called again: same result", r_tcp2, "tcp:3")

    # ── direct (`sync`) call path — separate dispatch mechanism ─────────
    String: rs_tcp = describe_sync(tc, payload)
    t.assert_eq_string("describe_sync(TcpLike): label+len", rs_tcp, "tcp:3")

    String: rs_tls = describe_sync(tl, payload)
    t.assert_eq_string("describe_sync(TlsLike): label+len*2", rs_tls, "tls:h2:6")

    # Original concrete instances are untouched by any of the above —
    # structural conformance monomorphizes the CALLEE, never mutates the
    # caller's own value. Fields are private, so this is checked through
    # each interface's own `label()`/`send_bytes()` (unaffected by
    # `conn_id`) rather than a direct field read.
    String: r_tcp3 = describe(tc, payload)
    t.assert_eq_string("TcpLike instance still behaves identically after prior calls", r_tcp3, "tcp:3")
    String: rs_tls2 = describe_sync(tl, payload)
    t.assert_eq_string("TlsLike instance still behaves identically after prior calls", rs_tls2, "tls:h2:6")

    t.print_summary("Structural interface conformance (Go-style duck typing)")
    return t.failed
