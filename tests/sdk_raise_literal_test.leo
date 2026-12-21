# sdk_raise_literal_test.leo — Tier 2 catalog item #6: `raise
# Exc("string literal")` used to segfault when caught with a bound String
# payload. The literal's payload is a pointer into a `private
# unnamed_addr constant` LLVM global (static rodata), never `malloc`'d —
# `attach_raw_payload_typed` (compiler/src/codegen.rs) unconditionally
# registered every caught pointer payload for the catching frame to free
# at scope-exit teardown, so a caught literal message ran `leo_string_free`
# on static memory (confirmed via dmesg: "segfault ... in
# libjemalloc.so.2" before the fix). Fixed by threading a real "was this
# ever frame-owned" bit through the exception ABI (`leo_exc_raise`'s new
# `data_owned` parameter, computed via `leo_ptr_detach_checked` — the
# same primitive `gen_some`/`gen_ok`/`gen_err`'s `alloc_tagged` box
# already uses for the identical class of borrowed-pointer hazard),
# skipping registration entirely when the payload was never owned.
#
# This file exercises the previously-crashing shape directly (a bare
# string-literal raise), plus a same-frame catch of a genuinely
# heap-allocated payload (the pre-existing, always-worked path) to
# confirm the fix didn't regress the owned case.
module tests.sdk_raise_literal_test

import core.testing

exception LiteralError
exception BuiltError

sync fn raise_literal() -> ()
    raise LiteralError("a bare string literal payload")

sync fn raise_built(a: String, b: String) -> ()
    raise BuiltError(a + b)

# Same literal, raised and caught repeatedly — confirms the thread-local
# "owned" flag doesn't leak stale state across raises (each raise must
# set it fresh, not just once).
sync fn raise_literal_n_times(n: Int) -> Int
    Int: total = 0
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        try
            raise_literal()
        catch LiteralError(msg: String)
            total = total + msg.len()
        i = i + 1
    return total

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # 1) The previously-crashing shape: catch a bare string-literal raise.
    try
        raise_literal()
        t.assert_true("raise_literal() should not fall through", false)
    catch LiteralError(msg: String)
        t.assert_eq_string("literal payload caught intact", msg, "a bare string literal payload")

    # 2) Repeated literal raise/catch — no state leak, no crash.
    Int: total_len = raise_literal_n_times(20)
    t.assert_eq_int("20 repeated literal raises: total length", total_len, 20 * "a bare string literal payload".len())

    # 3) Regression check: a genuinely heap-built payload (leo_str_concat
    # result, always frame-owned) still round-trips correctly — the
    # "owned = 1" path this fix must not break.
    try
        raise_built("hello ", "world")
        t.assert_true("raise_built() should not fall through", false)
    catch BuiltError(msg: String)
        t.assert_eq_string("built (heap-owned) payload caught intact", msg, "hello world")

    # 4) Uncaught-message-shape sanity: catching a DIFFERENT literal in
    # sequence (not just the same one) — same "never owned" pointer class
    # from two distinct global constants in one function.
    try
        raise LiteralError("first")
        t.assert_true("first raise should not fall through", false)
    catch LiteralError(msg: String)
        t.assert_eq_string("first literal caught", msg, "first")
    try
        raise LiteralError("second, a different literal")
        t.assert_true("second raise should not fall through", false)
    catch LiteralError(msg: String)
        t.assert_eq_string("second literal caught", msg, "second, a different literal")

    t.print_summary("raise Exc(\"literal\") payload safety (Tier 2 #6)")
    return t.failed
