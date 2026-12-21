# core.math — pure Leonardo math package.
#
# Every function here is plain arithmetic (+, -, *, /, comparisons, casts) —
# none of it needs a syscall, so none of it is FFI/libm-backed. sqrt uses
# Newton-Raphson; exp/ln/log2/log10 and sin/cos/tan use range reduction plus
# a Taylor series. All functions are `sync`: pure, deterministic, single-
# thread-only helpers are never distribution candidates (see CLAUDE.md).
module core.math

exception InvalidArgument

# `raise`'s payload must be a genuine heap allocation, not a bare string
# literal: a raw literal is a pointer into static rodata, and the
# catch-side unboxing (correctly, for a real heap payload) registers it
# for freeing at scope exit — freeing a static pointer segfaults. This is
# a runtime/codegen gap in the box/detach/attach protocol shared by
# Option/Result/exceptions (see docs/status.md), not specific to this
# module; forcing a fresh allocation here sidesteps it.
sync fn heap_msg(s: String) -> String
    return s + ""

const Float: PI = 3.14159265358979323846
const Float: E  = 2.71828182845904523536

const Float: TWO_PI  = 6.28318530717958647693
const Float: HALF_PI = 1.57079632679489661923
const Float: LN2     = 0.69314718055994530942
const Float: LN10    = 2.30258509299404568402

# Module-level consts aren't resolvable through a qualified cross-module
# path (only functions are) — exposed as accessors instead.
public sync fn pi() -> Float
    return PI

public sync fn e() -> Float
    return E

# --- basic ---------------------------------------------------------------

public sync fn abs_int(x: Int) -> Int
    match x < 0
        true  => return -x
        false => return x

public sync fn abs_float(x: Float) -> Float
    match x < 0.0
        true  => return -x
        false => return x

public sync fn min_int(a: Int, b: Int) -> Int
    match a < b
        true  => return a
        false => return b

public sync fn max_int(a: Int, b: Int) -> Int
    match a > b
        true  => return a
        false => return b

public sync fn min_float(a: Float, b: Float) -> Float
    match a < b
        true  => return a
        false => return b

public sync fn max_float(a: Float, b: Float) -> Float
    match a > b
        true  => return a
        false => return b

public sync fn sign_int(x: Int) -> Int
    match x == 0
        true  => return 0
        false =>
            match x < 0
                true  => return -1
                false => return 1

public sync fn sign_float(x: Float) -> Int
    match x == 0.0
        true  => return 0
        false =>
            match x < 0.0
                true  => return -1
                false => return 1

public sync fn clamp_int(x: Int, lo: Int, hi: Int) -> Int
    match x < lo
        true  => return lo
        false =>
            match x > hi
                true  => return hi
                false => return x

public sync fn clamp_float(x: Float, lo: Float, hi: Float) -> Float
    match x < lo
        true  => return lo
        false =>
            match x > hi
                true  => return hi
                false => return x

public sync fn trunc(x: Float) -> Float
    return (x as Int) as Float

public sync fn floor(x: Float) -> Float
    Float: t = trunc(x)
    match x < 0.0 and t != x
        true  => return t - 1.0
        false => return t

public sync fn ceil(x: Float) -> Float
    Float: t = trunc(x)
    match x > 0.0 and t != x
        true  => return t + 1.0
        false => return t

# Round half away from zero (matches C's round(), not banker's rounding).
public sync fn round(x: Float) -> Float
    match x < 0.0
        true  => return -floor(-x + 0.5)
        false => return floor(x + 0.5)

# --- number theory --------------------------------------------------------

public sync fn gcd(a: Int, b: Int) -> Int
    Int: x = abs_int(a)
    Int: y = abs_int(b)
    loop
        match y == 0
            true  => return x
            false => ()
        Int: t = y
        y = x % y
        x = t

public sync fn lcm(a: Int, b: Int) -> Int
    match a == 0 and b == 0
        true  => return 0
        false => return abs_int(a / gcd(a, b) * b)

# Exponentiation by squaring. exp must be >= 0.
public sync fn pow_int(base: Int, exp: Int) -> Int
    match exp < 0
        true  =>
            raise InvalidArgument(heap_msg("pow_int: negative exponent not supported"))
        false => ()
    Int: result = 1
    Int: b = base
    Int: e = exp
    loop
        match e == 0
            true  => return result
            false => ()
        match e % 2 == 1
            true  =>
                result = result * b
            false => ()
        b = b * b
        e = e / 2

public sync fn factorial(n: Int) -> Int
    match n < 0
        true  =>
            raise InvalidArgument(heap_msg("factorial: negative input"))
        false => ()
    Int: result = 1
    Int: i = 2
    loop
        match i > n
            true  => return result
            false => ()
        result = result * i
        i = i + 1

# --- transcendental --------------------------------------------------------

# 2^n for integer n (positive, negative, or zero), via repeated doubling —
# exact for reasonable magnitudes since it never leaves powers of two.
sync fn pow2_int(n: Int) -> Float
    match n == 0
        true  => return 1.0
        false =>
            match n > 0
                true  =>
                    Float: result = 1.0
                    Int: i = 0
                    loop
                        match i >= n
                            true  => return result
                            false => ()
                        result = result * 2.0
                        i = i + 1
                false =>
                    Float: result = 1.0
                    Int: i = 0
                    Int: nn = -n
                    loop
                        match i >= nn
                            true  => return result
                            false => ()
                        result = result / 2.0
                        i = i + 1

public sync fn sqrt(x: Float) -> Float
    match x < 0.0
        true  =>
            raise InvalidArgument(heap_msg("sqrt: domain error, x must be >= 0"))
        false => ()
    match x == 0.0
        true  => return 0.0
        false => ()
    Float: guess = x
    Float: scale = 1.0
    loop
        match guess >= 4.0
            true  =>
                guess = guess / 4.0
                scale = scale * 2.0
            false => break
    loop
        match guess < 0.25
            true  =>
                guess = guess * 4.0
                scale = scale / 2.0
            false => break
    Float: y = (guess + 1.0) / 2.0
    Int: i = 0
    loop
        match i >= 12
            true  => return y * scale
            false => ()
        y = 0.5 * (y + guess / y)
        i = i + 1

# Taylor series for exp(r), valid for |r| <= ln(2)/2.
sync fn exp_series(r: Float) -> Float
    Float: term = 1.0
    Float: sum = 1.0
    Int: k = 1
    loop
        match k > 25
            true  => return sum
            false => ()
        Float: kf = k as Float
        term = term * r / kf
        sum = sum + term
        k = k + 1

public sync fn exp(x: Float) -> Float
    Float: mf = round(x / LN2)
    Int: mi = mf as Int
    Float: r = x - mf * LN2
    return exp_series(r) * pow2_int(mi)

public sync fn ln(x: Float) -> Float
    match x <= 0.0
        true  =>
            raise InvalidArgument(heap_msg("ln: domain error, x must be > 0"))
        false => ()
    Float: f = x
    Int: e = 0
    loop
        match f >= 2.0
            true  =>
                f = f / 2.0
                e = e + 1
            false => break
    loop
        match f < 1.0
            true  =>
                f = f * 2.0
                e = e - 1
            false => break
    Float: u = (f - 1.0) / (f + 1.0)
    Float: u2 = u * u
    Float: term = u
    Float: sum = u
    Int: k = 1
    loop
        match k > 30
            true  => break
            false => ()
        term = term * u2
        Int: denom_i = 2 * k + 1
        Float: denom = denom_i as Float
        sum = sum + term / denom
        k = k + 1
    Float: ef = e as Float
    return ef * LN2 + 2.0 * sum

public sync fn log2(x: Float) -> Float
    return ln(x) / LN2

public sync fn log10(x: Float) -> Float
    return ln(x) / LN10

# Exponentiation by squaring on Float, supports negative n.
sync fn pow_int_float(base: Float, n: Int) -> Float
    match n == 0
        true  => return 1.0
        false =>
            match n < 0
                true  => return 1.0 / pow_int_float(base, -n)
                false =>
                    Float: result = 1.0
                    Float: b = base
                    Int: e = n
                    loop
                        match e == 0
                            true  => return result
                            false => ()
                        match e % 2 == 1
                            true  =>
                                result = result * b
                            false => ()
                        b = b * b
                        e = e / 2

# base ** y. Integer-valued y (even for negative base, e.g. pow(-2.0, 3.0))
# goes through exact-by-squaring; a genuinely fractional y requires base > 0
# since it routes through exp(y * ln(base)).
public sync fn pow(base: Float, y: Float) -> Float
    Float: y_trunc = trunc(y)
    match y_trunc == y
        true  => return pow_int_float(base, y_trunc as Int)
        false =>
            match base <= 0.0
                true  =>
                    raise InvalidArgument(heap_msg("pow: non-integer exponent requires a positive base"))
                false => return exp(y * ln(base))

sync fn reduce_mod_2pi(x: Float) -> Float
    Float: k = round(x / TWO_PI)
    return x - k * TWO_PI

# Taylor series for sin(r), valid for |r| <= pi/2.
sync fn sin_taylor(r: Float) -> Float
    Float: term = r
    Float: sum = r
    Float: r2 = r * r
    Int: k = 1
    loop
        match k > 9
            true  => return sum
            false => ()
        Float: kf = k as Float
        Float: denom = (2.0 * kf) * (2.0 * kf + 1.0)
        term = -term * r2 / denom
        sum = sum + term
        k = k + 1

# Taylor series for cos(r), valid for |r| <= pi/2.
sync fn cos_taylor(r: Float) -> Float
    Float: term = 1.0
    Float: sum = 1.0
    Float: r2 = r * r
    Int: k = 1
    loop
        match k > 9
            true  => return sum
            false => ()
        Float: kf = k as Float
        Float: denom = (2.0 * kf - 1.0) * (2.0 * kf)
        term = -term * r2 / denom
        sum = sum + term
        k = k + 1

public sync fn sin(x: Float) -> Float
    Float: r = reduce_mod_2pi(x)
    match r > HALF_PI
        true  =>
            r = PI - r
        false => ()
    match r < -HALF_PI
        true  =>
            r = -PI - r
        false => ()
    return sin_taylor(r)

public sync fn cos(x: Float) -> Float
    Float: r = reduce_mod_2pi(x)
    Float: sign = 1.0
    match r > HALF_PI
        true  =>
            r = PI - r
            sign = -1.0
        false => ()
    match r < -HALF_PI
        true  =>
            r = -PI - r
            sign = -1.0
        false => ()
    return sign * cos_taylor(r)

public sync fn tan(x: Float) -> Float
    return sin(x) / cos(x)
