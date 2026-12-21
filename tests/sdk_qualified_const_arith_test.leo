# sdk_qualified_const_arith_test.leo — Tier 1 catalog item #5: a qualified
# cross-module `const` combined with a literal (or another qualified const)
# in a VarDecl initializer used to infer `Any` in codegen's own type
# inference (`infer_ty_in_scope`'s `Expr::FieldAccess` arm never handled the
# cross-module-module-path case at all, unlike typeck.rs's matching arm,
# which already resolved it correctly). `net.http2_frame.FRAME_SETTINGS + 1`
# hard-failed to compile with "BinOp Add not supported for type 'Any' in
# codegen" even though FRAME_SETTINGS is a perfectly well-typed `Int`
# constant and the program typechecks cleanly — see docs/status.md.

module tests.sdk_qualified_const_arith_test

import core.testing
import net.http2_frame

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── THE FIX: qualified const + Int literal in a VarDecl initializer ──
    Int: a = net.http2_frame.FRAME_SETTINGS + 1
    t.assert_eq_int("qualified const + literal", a, 5)

    # ── literal + qualified const (order swapped) ─────────────────────────
    Int: b = 10 + net.http2_frame.FRAME_GOAWAY
    t.assert_eq_int("literal + qualified const", b, 17)

    # ── two different qualified consts from the same module ──────────────
    Int: c = net.http2_frame.FRAME_HEADERS + net.http2_frame.FRAME_DATA
    t.assert_eq_int("qualified const + qualified const", c, 1)

    # ── qualified const alone (already worked before this fix — regression
    # guard so the fix doesn't disturb the simple case) ──────────────────
    Int: d = net.http2_frame.FRAME_PING
    t.assert_eq_int("qualified const alone", d, 6)

    # ── qualified const used inside a comparison and as a cast operand ───
    Bool: e = net.http2_frame.FRAME_WINDOW_UPDATE > 5
    t.assert_true("qualified const in comparison", e)

    Float: f = net.http2_frame.FRAME_CONTINUATION as Float
    t.assert_eq_float("qualified const cast to Float", f, 9.0, 0.0001)

    t.print_summary("Qualified cross-module const + literal arithmetic (Tier 1 #5)")
    return t.failed
