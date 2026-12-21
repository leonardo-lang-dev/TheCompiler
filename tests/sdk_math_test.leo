module tests.sdk_math_test

import core.math
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # constants
    t.assert_eq_float("pi", core.math.pi(), 3.14159265358979323846, 0.0000000001)
    t.assert_eq_float("e", core.math.e(), 2.71828182845904523536, 0.0000000001)

    # abs
    t.assert_eq_int("abs_int positive", core.math.abs_int(5), 5)
    t.assert_eq_int("abs_int negative", core.math.abs_int(-5), 5)
    t.assert_eq_int("abs_int zero", core.math.abs_int(0), 0)
    t.assert_eq_float("abs_float negative", core.math.abs_float(-3.5), 3.5, 0.0000001)
    t.assert_eq_float("abs_float positive", core.math.abs_float(3.5), 3.5, 0.0000001)

    # min/max
    t.assert_eq_int("min_int a<b", core.math.min_int(2, 5), 2)
    t.assert_eq_int("min_int a>b", core.math.min_int(5, 2), 2)
    t.assert_eq_int("max_int a<b", core.math.max_int(2, 5), 5)
    t.assert_eq_float("min_float", core.math.min_float(2.5, 5.5), 2.5, 0.0000001)
    t.assert_eq_float("max_float", core.math.max_float(2.5, 5.5), 5.5, 0.0000001)

    # sign
    t.assert_eq_int("sign_int positive", core.math.sign_int(7), 1)
    t.assert_eq_int("sign_int negative", core.math.sign_int(-7), -1)
    t.assert_eq_int("sign_int zero", core.math.sign_int(0), 0)
    t.assert_eq_int("sign_float positive", core.math.sign_float(2.0), 1)
    t.assert_eq_int("sign_float negative", core.math.sign_float(-2.0), -1)
    t.assert_eq_int("sign_float zero", core.math.sign_float(0.0), 0)

    # clamp
    t.assert_eq_int("clamp_int below", core.math.clamp_int(-5, 0, 10), 0)
    t.assert_eq_int("clamp_int above", core.math.clamp_int(15, 0, 10), 10)
    t.assert_eq_int("clamp_int inside", core.math.clamp_int(5, 0, 10), 5)
    t.assert_eq_float("clamp_float below", core.math.clamp_float(-5.0, 0.0, 10.0), 0.0, 0.0000001)
    t.assert_eq_float("clamp_float above", core.math.clamp_float(15.0, 0.0, 10.0), 10.0, 0.0000001)

    # trunc/floor/ceil/round
    t.assert_eq_float("trunc positive", core.math.trunc(3.7), 3.0, 0.0000001)
    t.assert_eq_float("trunc negative", core.math.trunc(-3.7), -3.0, 0.0000001)
    t.assert_eq_float("floor positive", core.math.floor(3.7), 3.0, 0.0000001)
    t.assert_eq_float("floor negative", core.math.floor(-3.7), -4.0, 0.0000001)
    t.assert_eq_float("ceil positive", core.math.ceil(3.2), 4.0, 0.0000001)
    t.assert_eq_float("ceil negative", core.math.ceil(-3.2), -3.0, 0.0000001)
    t.assert_eq_float("round half up", core.math.round(2.5), 3.0, 0.0000001)
    t.assert_eq_float("round half down neg", core.math.round(-2.5), -3.0, 0.0000001)
    t.assert_eq_float("round down", core.math.round(2.3), 2.0, 0.0000001)

    # gcd/lcm
    t.assert_eq_int("gcd basic", core.math.gcd(12, 18), 6)
    t.assert_eq_int("gcd coprime", core.math.gcd(7, 13), 1)
    t.assert_eq_int("gcd with zero", core.math.gcd(0, 5), 5)
    t.assert_eq_int("gcd negative", core.math.gcd(-12, 18), 6)
    t.assert_eq_int("lcm basic", core.math.lcm(4, 6), 12)
    t.assert_eq_int("lcm both zero", core.math.lcm(0, 0), 0)

    # pow_int / factorial
    t.assert_eq_int("pow_int basic", core.math.pow_int(2, 10), 1024)
    t.assert_eq_int("pow_int zero exp", core.math.pow_int(5, 0), 1)
    t.assert_eq_int("factorial 5", core.math.factorial(5), 120)
    t.assert_eq_int("factorial 0", core.math.factorial(0), 1)

    # pow_int negative exponent raises
    try
        core.math.pow_int(2, -1)
        t.assert_true("pow_int negative exp should have raised", false)
    catch core.math.InvalidArgument(msg: String)
        t.assert_true("pow_int negative exp raised", true)

    # factorial negative raises
    try
        core.math.factorial(-1)
        t.assert_true("factorial negative should have raised", false)
    catch core.math.InvalidArgument(msg: String)
        t.assert_true("factorial negative raised", true)

    # sqrt
    t.assert_eq_float("sqrt 4", core.math.sqrt(4.0), 2.0, 0.000001)
    t.assert_eq_float("sqrt 2", core.math.sqrt(2.0), 1.4142135623730951, 0.000001)
    t.assert_eq_float("sqrt 0", core.math.sqrt(0.0), 0.0, 0.000001)
    t.assert_eq_float("sqrt large", core.math.sqrt(1000000.0), 1000.0, 0.001)

    # sqrt negative raises
    try
        core.math.sqrt(-1.0)
        t.assert_true("sqrt negative should have raised", false)
    catch core.math.InvalidArgument(msg: String)
        t.assert_true("sqrt negative raised", true)

    # exp/ln/log2/log10
    t.assert_eq_float("exp 0", core.math.exp(0.0), 1.0, 0.000001)
    t.assert_eq_float("exp 1", core.math.exp(1.0), 2.718281828, 0.00001)
    t.assert_eq_float("ln e", core.math.ln(core.math.e()), 1.0, 0.00001)
    t.assert_eq_float("ln 1", core.math.ln(1.0), 0.0, 0.000001)
    t.assert_eq_float("log2 8", core.math.log2(8.0), 3.0, 0.00001)
    t.assert_eq_float("log10 1000", core.math.log10(1000.0), 3.0, 0.00001)

    # ln domain error raises
    try
        core.math.ln(0.0)
        t.assert_true("ln 0 should have raised", false)
    catch core.math.InvalidArgument(msg: String)
        t.assert_true("ln 0 raised", true)
    try
        core.math.ln(-1.0)
        t.assert_true("ln negative should have raised", false)
    catch core.math.InvalidArgument(msg: String)
        t.assert_true("ln negative raised", true)

    # pow
    t.assert_eq_float("pow int exponent", core.math.pow(2.0, 10.0), 1024.0, 0.00001)
    t.assert_eq_float("pow negative base int exp", core.math.pow(-2.0, 3.0), -8.0, 0.00001)
    t.assert_eq_float("pow fractional", core.math.pow(4.0, 0.5), 2.0, 0.0001)
    t.assert_eq_float("pow zero exp", core.math.pow(5.0, 0.0), 1.0, 0.00001)

    # pow non-integer exponent with non-positive base raises
    try
        core.math.pow(-2.0, 0.5)
        t.assert_true("pow fractional negative base should have raised", false)
    catch core.math.InvalidArgument(msg: String)
        t.assert_true("pow fractional negative base raised", true)

    # trig
    t.assert_eq_float("sin 0", core.math.sin(0.0), 0.0, 0.000001)
    t.assert_eq_float("sin pi/2", core.math.sin(core.math.pi() / 2.0), 1.0, 0.00001)
    t.assert_eq_float("cos 0", core.math.cos(0.0), 1.0, 0.000001)
    t.assert_eq_float("cos pi", core.math.cos(core.math.pi()), -1.0, 0.00001)
    t.assert_eq_float("tan 0", core.math.tan(0.0), 0.0, 0.000001)
    t.assert_eq_float("sin pi", core.math.sin(core.math.pi()), 0.0, 0.0001)
    t.assert_eq_float("cos 2pi", core.math.cos(2.0 * core.math.pi()), 1.0, 0.0001)

    # pythagorean identity across several angles
    Int: i = 0
    loop
        match i >= 8
            true => break
            false => ()
        Float: angle = (i as Float) * 0.75
        Float: s = core.math.sin(angle)
        Float: c = core.math.cos(angle)
        t.assert_eq_float("sin^2+cos^2=1 at " + (i as String), s * s + c * c, 1.0, 0.0001)
        i = i + 1

    t.print_summary("core.math")
    return t.failed
