# sdk_parallel_hoist_test.leo — Tier 2 catalog item #3: "Parallel-hoist
# crash for 4 combinable calls to the same async fn." The original
# finding (docs/status.md, discovered building core.json's `\uXXXX`
# escape decoder) was that 4 independent calls to the same non-`sync`
# function — `hex_val`, whose body is a 3-arm `match` with just enough
# compute to cross the parallel-hoist cost model's threshold — got
# folded into a single `leo_parallel_invoke` fork-join batch, and THAT
# crashed at runtime the first time it ran. A trivial callee (no
# internal branching) never crossed the threshold and never hoisted at
# all, so the crash was specific to match-bodied leaves. Worked around
# at the time by declaring the real `core.json.hex_val`/`is_hex_digit`
# `sync` (removing them from the parallel-hoist/async-dispatch
# machinery entirely) rather than fixing the crash itself, leaving an
# open question of whether the underlying hoist-and-run path was safe.
#
# Investigated this pass: the exact reproduction shape below (same
# function shape, same 4-call combination, deliberately NOT `sync` so it
# still hoists today) now runs correctly — repeatedly, and under an
# ASan+UBSan-rebuilt runtime loader — indicating the underlying crash
# was independently fixed by one of the many scheduler/runtime hardening
# passes that landed afterward (worker-pool auto-growth, `future fn`'s
# TSan-found race fix, io_reactor's real fd deregistration, ...), none
# of which targeted this specific bug by name. This file locks that in
# as a permanent regression test rather than leaving it as an
# unverified "probably fine now."

module tests.sdk_parallel_hoist_test

import core.testing

fn hex_val(c: Int) -> Int
    match c >= 48 and c <= 57
        true => return c - 48
        false => ()
    match c >= 97 and c <= 102
        true => return c - 97 + 10
        false => ()
    match c >= 65 and c <= 70
        true => return c - 65 + 10
        false => ()
    return -1

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── single evaluation: the exact original crash shape ────────────────
    Int: h1 = 49
    Int: h2 = 50
    Int: h3 = 51
    Int: h4 = 52
    Int: v = (hex_val(h1) * 4096) + (hex_val(h2) * 256) + (hex_val(h3) * 16) + hex_val(h4)
    t.assert_eq_int("hoisted 4-call hex decode: '1234' -> 0x1234", v, 4660)

    # ── repeated evaluation: 500 iterations x 4 calls = 2000 forked tasks,
    # to catch anything that only shows up under repeated fork/join churn
    # (a leaked task slot, a stale thunk buffer reused too early, ...) ───
    Int: i = 0
    Int: mismatches = 0
    loop
        match i >= 500
            true => break
            false =>
                Int: r = (hex_val(49) * 4096) + (hex_val(50) * 256) + (hex_val(51) * 16) + hex_val(52)
                match r == 4660
                    true => ()
                    false =>
                        mismatches = mismatches + 1
                i = i + 1
    t.assert_eq_int("500 repeated hoisted evaluations, all correct", mismatches, 0)

    t.print_summary("Parallel-hoist of 4 combinable calls to a match-bodied fn (Tier 2 #3)")
    return t.failed
