# tests/sdk_stream_read_frame_test.leo — regression test for a real
# codegen bug found building examples/job_queue/worker.leo (task #4 of
# the "10 real programs" validation list): `expr_may_need_frame`
# (codegen.rs, the pre-scan that decides whether a function needs its own
# `leo_frame_alloc`) had `Expr::StreamOp(..) => false` for EVERY stream
# op, including `Read`. But `.read()`'s own codegen (`StreamOp::Read` in
# `gen_expr`) wraps the raw `leo_cursor_read` result in a `Some(...)`/
# `None` box via `alloc_tagged` — exactly like an explicit `Some(...)`/
# `Ok(...)`/`Err(...)` construction, which this same pre-scan already
# treats as needing a frame. So a function whose ONLY frame-needing
# construct was a bare `match cur.read() { None => ..., Some(x) => ... }`
# — no other Option/Result/String-concat/etc. anywhere else in that
# function — got no frame allocated at all, and `alloc_tagged` then
# hard-failed at codegen time with "cannot allocate Option/Result value
# in a function without a frame". Every existing stream test happened to
# also do something else frame-triggering in the same function (a
# TestReport assertion allocates an Array/String internally, etc.), so
# this was latent until `run_worker`'s lean body (a bare read-loop, no
# other allocator) exposed it directly.
#
# Fixed by splitting `expr_may_need_frame`'s `StreamOp` handling:
# `Read`/`Subscribe` (both touch frame state) now report `true`; only
# `Start` (never allocates) stays `false`. `drain` below is deliberately
# minimal — no TestReport calls, no other allocation of any kind — so it
# reproduces the exact "sole frame trigger is `.read()`" shape that used
# to crash codegen. Everything downstream (`t.assert_eq_int`, etc.)
# happens in `run()`, a SEPARATE function, on purpose: folding the
# assertion into `drain` itself would reintroduce another frame trigger
# and mask the bug again.
module tests.sdk_stream_read_frame_test

import core.testing

stream nums(Int)
    push 1
    push 2
    push 3
    close

fn drain(cur: Cursor(Int)) -> Int
    Int: total = 0
    loop
        match cur.read()
            None => break
            Some(v: Int) =>
                total = total + v
    return total

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    Cursor(Int): cur = nums.subscribe()
    start stream nums
    Int: sum = drain(cur)
    t.assert_eq_int("frame-less-except-for-.read() function sums correctly", sum, 6)
    t.print_summary("stream .read() frame-allocation regression")
    return t.failed
