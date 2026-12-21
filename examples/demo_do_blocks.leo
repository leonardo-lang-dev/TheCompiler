# demo_do_blocks.leo — a tour of `do <label>` blocks
# (docs/labeled-do-design.md): structured fiber concurrency, run right
# here in this file's own `run()` and printed step by step.
#
#   leonardo-c run examples/demo_do_blocks.leo

module examples.demo_do_blocks

import io.console
import core.testing

interface Counter
    Int: n

    fn bump()
        n = n + 1
        return ()

    fn value() -> Int
        return n

# ── 1. Basic concurrency ────────────────────────────────────────────────
# Two `do` blocks start running concurrently with the rest of the
# function and with each other; each `.await()` blocks only until ITS
# OWN block finishes.
fn demo_basic_concurrency() -> ()
    io.console.println("1. Two do-blocks running concurrently")
    do left
        Int: sum = 0
        Int: i = 0
        loop
            match i > 100
                true => break
                false =>
                    sum = sum + i
                    i = i + 1
        return sum
    do right
        Int: product = 1
        Int: i = 1
        loop
            match i > 10
                true => break
                false =>
                    product = product * i
                    i = i + 1
        return product
    Int: sum_result = left.await()
    Int: product_result = right.await()
    io.console.println("   left  (sum 0..100)  = " + (sum_result as String))
    io.console.println("   right (10!)         = " + (product_result as String))
    return ()

# ── 2. Captured variables are true aliases, not copies ──────────────────
# `do` blocks capture free variables by reference (same memory, not a
# snapshot) -- mutating a captured interface inside the block is visible
# through the ORIGINAL variable once `.await()` returns.
fn demo_capture_aliasing() -> ()
    io.console.println("2. Captured interface mutation, visible after await")
    Counter: c = Counter(n: 0)
    do worker
        c.bump()
        c.bump()
        c.bump()
        return c.value()
    Int: seen_inside_block = worker.await()
    io.console.println("   value returned by the block   = " + (seen_inside_block as String))
    io.console.println("   value read from the ORIGINAL c = " + (c.value() as String))
    return ()

# ── 3. Sequential dependency between two blocks ──────────────────────────
# A block's own `.await()` closes its borrow window -- a later `do` block
# may freely use the resolved value, so a sequential dependency falls out
# for free with no special syntax.
fn demo_sequential_dependency(x: Int) -> ()
    io.console.println("3. Sequential dependency: b's input is a's output")
    do a
        return x * 2
    Int: doubled = a.await()
    do b
        return doubled + 1
    Int: result = b.await()
    io.console.println("   " + (x as String) + " -> do a -> " + (doubled as String) + " -> do b -> " + (result as String))
    return ()

# ── 4. Divergent exit shapes -- ClosedVariant ────────────────────────────
# A `do` block's exits don't all have to agree on one shape. Here one
# branch returns Ok(Int), the other returns None -- the compiler
# synthesizes an anonymous closed variant for this block and the caller
# consumes it with an ordinary match against Ok(...)/None, narrowed to
# whichever shape actually fired.
fn demo_divergent_exit_shapes(should_succeed: Bool, x: Int) -> ()
    io.console.println("4. Divergent exit shapes (Ok(Int) vs None), consumed via match")
    do worker
        match should_succeed
            true  => return Ok(x * x)
            false => return None
    match worker.await()
        Ok(v: Int) => io.console.println("   Ok(" + (v as String) + ") -- the do block succeeded")
        None       => io.console.println("   None -- the do block's other exit fired")
    return ()

sync fn run() -> Int
    io.console.println("=== do <label> blocks: a tour ===")
    io.console.println("")
    demo_basic_concurrency()
    io.console.println("")
    demo_capture_aliasing()
    io.console.println("")
    demo_sequential_dependency(21)
    io.console.println("")
    demo_divergent_exit_shapes(true, 7)
    demo_divergent_exit_shapes(false, 7)
    io.console.println("")
    io.console.println("=== done ===")
    return 0
