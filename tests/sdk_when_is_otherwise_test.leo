module tests.sdk_when_is_otherwise_test

import core.testing

fn classify(n: Int) -> String
    return when
        n < 0 => "negative"
        n == 0 => "zero"
        n < 10 => "small"
        _ => "large"

fn describe_result(r: Result(Int)) -> String
    return when
        r is Ok(v) and v > 100 => "big ok"
        r is Ok(v) => "ok " + (v as String)
        r is Err(e: String) => "err " + e
        _ => "unreachable"

fn describe_option(o: Option(Int)) -> String
    return when
        o is Some(v) and v > 0 => "positive some"
        o is Some(v) => "non-positive some"
        _ => "none"

fn otherwise_option(o: Option(Int)) -> Int
    return o otherwise -1

fn otherwise_result(r: Result(Int)) -> Int
    return r otherwise -1

fn otherwise_chain(o1: Option(Int), o2: Option(Int)) -> Int
    return o1 otherwise o2 otherwise -1

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── when: plain guard chain, no is ──────────────────────────────────
    t.assert_eq_string("classify(-5)", classify(-5), "negative")
    t.assert_eq_string("classify(0)", classify(0), "zero")
    t.assert_eq_string("classify(3)", classify(3), "small")
    t.assert_eq_string("classify(42)", classify(42), "large")

    # ── when + is on Result, with and-chained guard ─────────────────────
    t.assert_eq_string("describe_result(Ok(200))", describe_result(Ok(200)), "big ok")
    t.assert_eq_string("describe_result(Ok(5))", describe_result(Ok(5)), "ok 5")
    t.assert_eq_string("describe_result(Err(boom))", describe_result(Err("boom")), "err boom")

    # ── when + is on Option ──────────────────────────────────────────────
    t.assert_eq_string("describe_option(Some(3))", describe_option(Some(3)), "positive some")
    t.assert_eq_string("describe_option(Some(-3))", describe_option(Some(-3)), "non-positive some")
    t.assert_eq_string("describe_option(None)", describe_option(None), "none")

    # ── otherwise: Option/Result unwrap-or-default ──────────────────────
    t.assert_eq_int("otherwise_option(Some(7))", otherwise_option(Some(7)), 7)
    t.assert_eq_int("otherwise_option(None)", otherwise_option(None), -1)
    t.assert_eq_int("otherwise_result(Ok(9))", otherwise_result(Ok(9)), 9)
    t.assert_eq_int("otherwise_result(Err(x))", otherwise_result(Err("x")), -1)

    # ── otherwise: chained fallback ──────────────────────────────────────
    t.assert_eq_int("chain(None, Some(4))", otherwise_chain(None, Some(4)), 4)
    t.assert_eq_int("chain(Some(2), Some(4))", otherwise_chain(Some(2), Some(4)), 2)
    t.assert_eq_int("chain(None, None)", otherwise_chain(None, None), -1)

    t.print_summary("when/is/otherwise")
    return t.failed
