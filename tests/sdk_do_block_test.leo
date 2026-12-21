# `do <label>` blocks — end-to-end (docs/labeled-do-design.md). Exercises the
# real runtime dispatch (Phase 5, runtime/scheduler.c's leo_do_submit/
# leo_do_await) and codegen (Phase 6, codegen.rs's gen_do_block/gen_await):
# scalar compute, sequential dependent blocks, live capture aliasing across
# the worker-thread boundary, the captured-variable-passthrough clone fix
# (gen_return's do_block_capture_names path), a Unit-returning block, and
# (below) a `do` block whose exit points produce genuinely different result
# shapes (`TypeExpr::ClosedVariant`) — `gen_closed_variant_match`'s decode
# side, consuming the `alloc_closed_variant_tagged`-boxed value produced by
# `gen_return`'s wrap.

module tests.sdk_do_block_test

import core.testing

interface Counter
    Int: n

    fn bump()
        n = n + 1
        return ()

    fn value() -> Int
        return n

fn scalar_compute() -> Int
    do worker
        Int: v = 20 + 22
        return v
    return worker.await()

fn two_sequential_blocks(x: Int, y: Int) -> Int
    do a
        return x + 1
    Int: v = a.await()
    do b
        return v + y
    return b.await()

fn capture_mutation_visible_after_await() -> Int
    Counter: c = Counter(n: 10)
    do worker
        c.bump()
        c.bump()
        return c.value()
    Int: seen_inside = worker.await()
    Int: seen_outside = c.value()
    match seen_inside == seen_outside
        true => return seen_outside
        false => return -1

fn return_captured_string_directly() -> String
    String: s = "hello-" + "world"
    do worker
        return s
    String: from_do = worker.await()
    # `s` must still be independently valid here — the whole point of the
    # gen_return clone-on-passthrough fix (docs/labeled-do-design.md §12
    # Phase 6's own note on the narrow "return a bare captured ident" gap).
    # Combined into one string (rather than `a == b && c == d`, which hits
    # an unrelated, pre-existing codegen gap — chained `&&` over two
    # String `==` comparisons — found while writing this test, out of
    # scope for do blocks) so both checks still ride on one assertion.
    String: still_here = s + "!"
    return from_do + "|" + still_here

fn unit_returning_block() -> Int
    Counter: c = Counter(n: 0)
    do worker
        c.bump()
        c.bump()
        c.bump()
        return ()
    worker.await()
    return c.value()

fn empty_block_is_unit() -> Int
    Int: before = 7
    do worker
        Int: unused = before + 1
    worker.await()
    return before

type DivergeError(msg: String)

# Divergent exit shapes: one arm returns Ok(x) (Result(Int)), the other
# returns None (Option -- Result(T)'s missing E parameter means "same Ok
# type, different error type" can't be distinguished this way, so a bare
# Option is the simplest genuinely-divergent second shape). Synthesizes
# TypeExpr::ClosedVariant("...__result", [Result(Int), Option(?)]) --
# consumed here via a mixed Ok(n)/None match, exercising both the
# Result-shaped and Option-shaped families of gen_closed_variant_match.
fn result_or_none(cond: Bool, x: Int) -> Int
    do worker
        match cond
            true => return Ok(x)
            false => return None
    match worker.await()
        Ok(n) => return n + 1
        None => return 0

# Result(Int)/Err(DivergeError) divergent shapes -- exercises
# gen_closed_variant_match's Err arm (bound error payload unboxed with its
# own declared type, not Any).
fn result_or_err(cond: Bool, x: Int) -> Int
    do worker
        match cond
            true => return Ok(x)
            false => return Err(DivergeError(msg: "no"))
    match worker.await()
        Ok(n) => return n * 2
        Err(e: DivergeError) => return e.msg.len()

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    t.assert_eq_int("scalar compute inside a do block", scalar_compute(), 42)
    t.assert_eq_int("two sequential do blocks, second depends on first's await", two_sequential_blocks(10, 5), 16)
    t.assert_eq_int("captured interface mutation visible after await", capture_mutation_visible_after_await(), 12)
    t.assert_eq_string("returning a captured String directly (clone fix)", return_captured_string_directly(), "hello-world|hello-world!")
    t.assert_eq_int("Unit-returning do block still runs its side effects", unit_returning_block(), 3)
    t.assert_eq_int("do block with no explicit return infers Unit", empty_block_is_unit(), 7)

    t.assert_eq_int("divergent do block Ok(x)/None -- Ok side", result_or_none(true, 41), 42)
    t.assert_eq_int("divergent do block Ok(x)/None -- None side", result_or_none(false, 41), 0)
    t.assert_eq_int("divergent do block Ok(x)/Err(e) -- Ok side", result_or_err(true, 21), 42)
    t.assert_eq_int("divergent do block Ok(x)/Err(e) -- Err side", result_or_err(false, 21), 2)

    t.print_summary("do <label> blocks (Phase 5 runtime + Phase 6 codegen, incl. ClosedVariant)")
    return t.failed
