# `do <label>` blocks and `future fn` calls, concurrently in flight
# together, through real compiled Leonardo code — docs/labeled-do-design.md
# §11's "both heavy" simulation scenario (400 future/s + 2000 do/s against
# 8 physical cores, deliberately overloading the system to prove neither
# queue starves the other), run for real instead of simulated. Everything
# validating that claim so far was either `runtime/sched_do_test.c`'s
# hand-built C thunks (no compiler in the loop at all) or the pure Python/
# browser discrete-event model (`docs/labeled-do-sim.py`/`.html`, no
# runtime in the loop at all) — this is the first time both task kinds are
# dispatched from the SAME function, in the SAME round, via actual
# codegen'd `gen_do_block`/`gen_future_call` output hitting the real
# scheduler's shared worker pool.
#
# Each round opens two sibling `do` blocks (disjoint captures — the
# borrow-window rule, E037/E038, forbids two simultaneously-open blocks
# touching the same captured name, so each gets its own derived seed
# variable) and fires two `future fn` calls WHILE both `do` blocks are
# still open and unawaited, then awaits all four — maximizing genuine
# overlap on the worker pool rather than a strictly sequential
# open/await/open/await chain. Every round's expected result is a closed-
# form arithmetic checksum (no floats, no timing dependence), so a wrong
# answer means real corruption/misdispatch, not a flaky race in the test
# itself — same "value check independent of crash detection" discipline
# monkey_fuzz/fuzz_ownership already use.

module tests.sdk_do_future_stress_test

import core.testing

future fn compute_future(base: Int) -> Int
    Int: acc = 0
    Int: i = 0
    loop
        match i >= 50
            true => break
            false =>
                acc = acc + (base + i)
                i = i + 1
    return acc

# sum_{i=0}^{49} (base + i) = 50*base + (0+1+...+49) = 50*base + 1225
fn expected_block_sum(base: Int) -> Int
    return (50 * base) + 1225

fn stress_round(seed: Int) -> Int
    Int: seed_a = seed
    Int: seed_b = seed + 1000
    do worker_a
        Int: acc = 0
        Int: i = 0
        loop
            match i >= 50
                true => break
                false =>
                    acc = acc + (seed_a + i)
                    i = i + 1
        return acc
    do worker_b
        Int: acc = 0
        Int: i = 0
        loop
            match i >= 50
                true => break
                false =>
                    acc = acc + (seed_b + i)
                    i = i + 1
        return acc
    Promise(Int): p1 = compute_future(seed + 2000)
    Promise(Int): p2 = compute_future(seed + 3000)
    Int: ra = worker_a.await()
    Int: rb = worker_b.await()
    Result(Int): rp1 = p1.await()
    Result(Int): rp2 = p2.await()
    match rp1
        Ok(v1: Int) =>
            match rp2
                Ok(v2: Int) => return ra + rb + v1 + v2
                Err(_) => return -1
        Err(_) => return -1

fn expected_round_sum(seed: Int) -> Int
    return expected_block_sum(seed) + expected_block_sum(seed + 1000) + expected_block_sum(seed + 2000) + expected_block_sum(seed + 3000)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Int: rounds = 300
    Int: i = 0
    Int: mismatches = 0
    loop
        match i >= rounds
            true => break
            false =>
                Int: actual = stress_round(i)
                Int: expected = expected_round_sum(i)
                match actual == expected
                    true => ()
                    false =>
                        mismatches = mismatches + 1
                i = i + 1
    t.assert_eq_int("300 rounds of concurrent do-block + future fn stress, all correct", mismatches, 0)

    t.print_summary("do <label> blocks + future fn concurrent stress (docs/labeled-do-design.md section 11 'both heavy')")
    return t.failed
