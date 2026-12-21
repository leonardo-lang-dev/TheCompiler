# core.testing — a minimal assertion/report framework, written in Leonardo.
#
# Every SDK module built so far was validated with hand-rolled
# `io.console.println("ok ..." / "FAIL ...")` pairs repeated dozens of
# times per test file — this is that pattern, extracted once instead of
# reinvented per module. `TestReport` accumulates pass/fail counts and
# failure messages; `assert_*` are its own methods (not free functions
# taking a TestReport parameter) specifically so every assertion is a
# single method call on the accumulator, not a helper-function-plus-
# interface-method-call combination — the exact shape an earlier,
# still-unexplained compiler crash was seen under during the datatype-
# container sessions (see docs/status.md). TestReport itself isn't
# generic, and this design was stress-tested with 40+ assertions in one
# function (validating it against itself and core.strings) with no
# recurrence, but keeping the shape this simple is deliberate, not an
# accident.
#
# Only monomorphic assert_eq_* exist (Int/Float/String/Bool) rather than
# one generic assert_eq(T) — free functions and interface methods alike
# can't be generic over a type parameter the enclosing interface doesn't
# already bind (see HashMap/SortedArray's own headers for the established
# reasoning), so this mirrors crypto.hashing's hash_str/hash_int split
# rather than attempting a single generic entry point.
#
# Build a report via TestReport(passed: 0, failed: 0, failures: []),
# run assertions against it, then call print_summary() once at the end.
module core.testing

import core.math
import io.console

public interface TestReport
    Int:          passed
    Int:          failed
    Array(String): failures

    public sync fn total() -> Int
        return passed + failed

    public sync fn ok() -> Bool
        return failed == 0

    public sync fn assert_true(name: String, cond: Bool) -> ()
        match cond
            true =>
                passed = passed + 1
            false =>
                failed = failed + 1
                failures.append(name)
        return ()

    public sync fn assert_false(name: String, cond: Bool) -> ()
        return assert_true(name, not cond)

    public sync fn assert_eq_int(name: String, actual: Int, expected: Int) -> ()
        match actual == expected
            true =>
                passed = passed + 1
            false =>
                failed = failed + 1
                failures.append(name + " (expected " + (expected as String) + ", got " + (actual as String) + ")")
        return ()

    public sync fn assert_eq_bool(name: String, actual: Bool, expected: Bool) -> ()
        match actual == expected
            true =>
                passed = passed + 1
            false =>
                failed = failed + 1
                failures.append(name + " (expected " + (expected as String) + ", got " + (actual as String) + ")")
        return ()

    public sync fn assert_eq_string(name: String, actual: String, expected: String) -> ()
        match actual == expected
            true =>
                passed = passed + 1
            false =>
                failed = failed + 1
                failures.append(name + " (expected \"" + expected + "\", got \"" + actual + "\")")
        return ()

    # `epsilon`-tolerant — Float equality is never exact after arithmetic.
    public sync fn assert_eq_float(name: String, actual: Float, expected: Float, epsilon: Float) -> ()
        Float: diff = core.math.abs_float(actual - expected)
        match diff <= epsilon
            true =>
                passed = passed + 1
            false =>
                failed = failed + 1
                failures.append(name + " (expected " + (expected as String) + ", got " + (actual as String) + ")")
        return ()

    public sync fn print_summary(suite_name: String) -> ()
        io.console.println(suite_name + ": " + (passed as String) + " passed, " + (failed as String) + " failed (" + (total() as String) + " total)")
        Int: i = 0
        Int: n = failures.len()
        loop
            match i >= n
                true => break
                false =>
                    io.console.println("  FAIL: " + failures.get(i))
                    i = i + 1
        return ()
