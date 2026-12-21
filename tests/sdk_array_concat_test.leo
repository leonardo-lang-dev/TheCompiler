# sdk_array_concat_test.leo — Array(T).concat() semantics, including the
# Tier 1 catalog regression fixed in runtime/leo_array.c: concat must never
# mutate the receiver's own storage, no matter how many other bindings
# alias it (docs/status.md, "Array.concat footgun"). `Array(T)` is
# deliberately alias-by-default everywhere in Leonardo (docs/ownership.md
# §7) — an interface field read, or a plain variable read passed as a
# function argument, hands back the SAME underlying array object, not a
# clone. concat() used to grow that shared object's buffer in place
# whenever it happened to have spare capacity, silently corrupting every
# other alias's view of it. Found via two sequential `maybe_gzip` calls
# sharing one `HttpResponse` (net.http_server), worked around at the SDK
# call site at the time; this test proves the actual runtime fix instead.

module tests.sdk_array_concat_test

import core.testing

type Tag(name: String)

interface Box
    Array(Int): items

    fn get_items() -> Array(Int)
        return items

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── baseline correctness ────────────────────────────────────────────
    Array(Int): a = [1, 2, 3]
    Array(Int): b = [4, 5]
    Array(Int): combined = a.concat(b)
    t.assert_eq_int("combined length", combined.len(), 5)
    t.assert_eq_int("combined[0]", combined.get(0), 1)
    t.assert_eq_int("combined[4]", combined.get(4), 5)

    # ── scalar argument is left completely intact after concat (existing,
    # separately-documented argument-consumption contract — unaffected by
    # this fix) ──────────────────────────────────────────────────────────
    t.assert_eq_int("scalar arg b still has its own length", b.len(), 2)
    t.assert_eq_int("scalar arg b[0] unchanged", b.get(0), 4)

    # ── owned-pointer (String) argument is left intact too ──────────────
    # This asserted `sb.len() == 0`: concat used to empty a named argument
    # of an owned element kind, the documented contract of the time. That
    # was the bug reported against 0.7.2 and fixed in 0.7.3 (concat leaves
    # both operands as they were; CodeGen::concat_operand,
    # tests/repro_concat_keeps_operands.leo). The 0.7.3 validation ran this
    # suite with a stale debug compiler and missed it (docs/status.md).
    Array(String): sa = ["x", "y"]
    Array(String): sb = ["moved"]
    Array(String): scombined = sa.concat(sb)
    t.assert_eq_int("string concat length", scombined.len(), 3)
    t.assert_eq_string("string concat[2]", scombined.get(2), "moved")
    t.assert_eq_int("owned-kind argument left intact", sb.len(), 1)
    t.assert_eq_string("owned-kind argument's element", sb.get(0), "moved")

    # ── THE FIX: receiver read through an interface field/method (a
    # genuine alias, not a clone) must be unaffected by .concat() on it —
    # this is the exact shape of the originally-reported bug ────────────
    Box: box = Box([10, 20, 30])
    Array(Int): extra = [99]
    Array(Int): grown = box.get_items().concat(extra)
    t.assert_eq_int("grown result has combined length", grown.len(), 4)
    t.assert_eq_int("grown result[3]", grown.get(3), 99)
    t.assert_eq_int("box's own items untouched after concat", box.get_items().len(), 3)
    t.assert_eq_int("box's own items[0] untouched", box.get_items().get(0), 10)

    # ── THE FIX: a second call, using the SAME interface's items again
    # right after the first — if concat had grown the receiver's buffer
    # in place, the underlying storage would already reflect the first
    # call's mutation here too ───────────────────────────────────────────
    Array(Int): grown_again = box.get_items().concat([100, 101])
    t.assert_eq_int("second concat off the same field also correct", grown_again.len(), 5)
    t.assert_eq_int("box's own items still untouched after a second concat", box.get_items().len(), 3)

    # ── THE FIX: an ordinary local variable, read into a second binding
    # (still the same underlying array object, per docs/ownership.md's
    # alias-by-default model), must also survive .concat() unaffected ───
    Array(Int): original = [7, 8]
    Array(Int): alias = original
    Array(Int): appended = alias.concat([9])
    t.assert_eq_int("appended via alias has combined length", appended.len(), 3)
    t.assert_eq_int("original array untouched via its own binding", original.len(), 2)
    t.assert_eq_int("alias binding also untouched", alias.len(), 2)

    # ── THE FIX (regression for the exact crash found while fixing this):
    # `type` records (like HttpHeader) are an owned-pointer array element
    # kind with NO generic clone support (matching Array(T).copy()'s own
    # compile-time restriction) — concat's a-side must MOVE, not clone,
    # elements of this kind, and TWO concats in a row off the same
    # receiver must each place b's elements at the correct offset (a real
    # bug found here: a's length was read AFTER already being zeroed by
    # the first concat's own "leave a valid+empty" step, so the second
    # concat's element silently overwrote the first instead of landing
    # after it). Mirrors net.http_server.maybe_gzip's real
    # `headers.concat(x); headers.concat(y)` shape exactly. ─────────────
    Array(Tag): tags = []
    tags = tags.concat([Tag("first")])
    tags = tags.concat([Tag("second")])
    t.assert_eq_int("two sequential record concats: length", tags.len(), 2)
    t.assert_eq_string("two sequential record concats: [0] not overwritten", tags.get(0).name, "first")
    t.assert_eq_string("two sequential record concats: [1] placed correctly", tags.get(1).name, "second")

    t.print_summary("core Array(T).concat() semantics (scalar/owned argument contract + receiver-aliasing fix)")
    return t.failed
