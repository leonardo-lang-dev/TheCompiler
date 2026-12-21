# sdk_fallible_cast_test.leo — Tier 1 catalog item #6: `String as Int`/
# `String as Float` are fallible casts (docs/cast-table.md): they infer
# `Result(Int)`/`Result(Float)`, never a bare `Int`/`Float` — a full valid
# parse is `Ok(parsed)`, anything else is `Err(original_string)`. Assigning
# the cast straight into a same-named-type local without unwrapping the
# Result used to reach codegen unchecked and produce invalid LLVM IR
# instead of a clean compile error (see docs/status.md's HTTP/2 pass,
# "found, not fixed" note) — fixed by commit 83da7e2, already on this
# branch; the negative (compile-error) side of that fix is covered by
# `compiler/src/typeck.rs`'s `test_e005_fallible_*` tests. This file
# exercises the actual runtime contract a correctly-written program
# depends on: the Ok/Err match itself, both branches, both numeric types.

module tests.sdk_fallible_cast_test

import core.testing

fn parse_int_or(s: String, fallback: Int) -> Int
    match s as Int
        Ok(n: Int) => return n
        Err(bad: String) => return fallback

fn parse_float_or(s: String, fallback: Float) -> Float
    match s as Float
        Ok(f: Float) => return f
        Err(bad: String) => return fallback

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    t.assert_eq_int("valid Int parse", parse_int_or("42", -1), 42)
    t.assert_eq_int("invalid Int parse falls back", parse_int_or("not a number", -1), -1)
    t.assert_eq_int("empty string Int parse falls back", parse_int_or("", -1), -1)
    t.assert_eq_int("partially-numeric string falls back", parse_int_or("42abc", -1), -1)

    t.assert_eq_float("valid Float parse", parse_float_or("4.2", -1.0), 4.2, 0.0001)
    t.assert_eq_float("invalid Float parse falls back", parse_float_or("nope", -1.0), -1.0, 0.0001)

    # `Err`'s payload is the ORIGINAL input string, not a generic message.
    match "abc" as Int
        Ok(n: Int) => t.assert_true("unreachable: 'abc' should not parse as Int", false)
        Err(bad: String) => t.assert_eq_string("Err payload is the original string", bad, "abc")

    t.print_summary("Fallible String->Int/Float cast Result(T) contract (Tier 1 #6)")
    return t.failed
