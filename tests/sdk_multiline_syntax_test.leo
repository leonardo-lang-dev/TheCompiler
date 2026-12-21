# sdk_multiline_syntax_test.leo — exercises the lexer's bracket-depth
# newline suppression (a call/array literal, and a single-expression
# inline lambda passed as a call argument, can now span multiple physical
# lines) end to end through codegen, not just parsing. Block-form
# (multi-statement) lambdas passed as a generic fn(...)->... argument are
# a separate, pre-existing codegen gap (array HOF methods explicitly
# reject them with a clear error; passing one to an arbitrary function
# value miscompiles) — out of scope here, this file only covers what
# actually compiles and runs correctly.
module tests.sdk_multiline_syntax_test

import core.testing

fn add3(a: Int, b: Int, c: Int) -> Int
    return a + b + c

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Int: wrapped_call = add3(
        1,
        2,
        3
    )
    t.assert_eq_int("plain call wrapped across lines", wrapped_call, 6)

    Array(Int): wrapped_array = [
        10,
        20,
        30
    ]
    t.assert_eq_int("array literal wrapped across lines", wrapped_array.len(), 3)
    t.assert_eq_int("wrapped array element 0", wrapped_array.get(0), 10)
    t.assert_eq_int("wrapped array element 2", wrapped_array.get(2), 30)

    Array(Int): xs = [1, 2, 3]
    Array(Int): doubled = xs.map(
        fn(x) => x * 2
    )
    t.assert_eq_int("single-expr lambda argument, call wrapped", doubled.get(1), 4)

    Int: mixed = add3(
        1,
        add3(2, 3, 4),
        5
    )
    t.assert_eq_int("nested call inside a wrapped call", mixed, 15)

    t.print_summary("multi-line syntax (bracket-depth newline suppression)")
    return t.failed
