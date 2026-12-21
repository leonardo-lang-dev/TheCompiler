# core.json — a JSON parser, written in Leonardo.
#
# Parsing a JSON document is pure computation over a String already in
# Leonardo's hands: it needs no OS syscall, no external buffer, nothing a
# C backend could do that Leonardo itself couldn't. So, like
# crypto.hashing, this module has no FFI layer of its own — only
# String.len()/byte_at() (compiler primitives), String.substring() (a
# generic slicing primitive added alongside this module) and the Byte→
# String cast (a generic "one raw byte as a 1-char string" primitive,
# also added alongside this module) touch anything below the Leonardo
# level; the recursive-descent parser and the JsonValue tree are ordinary
# Leonardo.
module core.json

import core.bytes
import core.strings
import core.cast

const Int: JSON_NULL = 0
const Int: JSON_BOOL = 1
const Int: JSON_NUMBER = 2
const Int: JSON_STRING = 3
const Int: JSON_ARRAY = 4
const Int: JSON_OBJECT = 5

public interface JsonValue
    Int: tag
    Bool: bool_val
    Float: num_val
    String: str_val
    Array(JsonValue): arr_val
    Array(String): obj_keys
    Array(JsonValue): obj_vals
    # A number's text exactly as parsed, so that it is written back
    # unchanged (stringify) and an integer is read exactly (as_int).
    # num_val alone is a Float, exact for integers only up to 2^53, and
    # Float as String keeps 6 significant digits. Empty for a non-number.
    String: num_text

    public sync fn is_null() -> Bool
        return tag == JSON_NULL

    public sync fn is_bool() -> Bool
        return tag == JSON_BOOL

    public sync fn is_number() -> Bool
        return tag == JSON_NUMBER

    public sync fn is_string() -> Bool
        return tag == JSON_STRING

    public sync fn is_array() -> Bool
        return tag == JSON_ARRAY

    public sync fn is_object() -> Bool
        return tag == JSON_OBJECT

    # Element count for arrays, key count for objects; 0 otherwise.
    public sync fn len() -> Int
        match tag == JSON_ARRAY
            true =>
                return arr_val.len()
            false =>
                match tag == JSON_OBJECT
                    true  => return obj_keys.len()
                    false => return 0

    public sync fn get(key: String) -> Option(JsonValue)
        Int: i = 0
        Int: n = obj_keys.len()
        loop
            match i >= n
                true => break
                false => ()
            match obj_keys.get(i) == key
                true => return Some(obj_vals.get(i))
                false => ()
            i = i + 1
        return None

    public sync fn at(i: Int) -> Option(JsonValue)
        match i < 0 or i >= arr_val.len()
            true  => return None
            false => return Some(arr_val.get(i))

    public sync fn as_string() -> Option(String)
        match tag == JSON_STRING
            true  => return Some(str_val)
            false => return None

    # 0.0 if this value isn't a number — check is_number() first if that
    # distinction matters.
    public sync fn as_number() -> Float
        return num_val

    # The number's text, as written in the JSON ("" for a non-number).
    public sync fn number_text() -> String
        return num_text

    # Whether this number has no fractional part: 42, -3, 2.0, 1e3.
    public sync fn is_integral() -> Bool
        match tag == JSON_NUMBER
            false => return false
            true => ()
        match is_int_literal(num_text)
            true => return true
            false => ()
        # Beyond Int's range every Float is a whole number; casting it would
        # be out of range, so don't.
        match num_val > 9000000000000000000.0 or num_val < -9000000000000000000.0
            true => return true
            false => return ((num_val as Int) as Float) == num_val

    # Whether this integral number fits an Int exactly. An integer literal
    # is read from its text; any other form (2.0, 1e3) only up to 2^53,
    # where a Float still holds every integer.
    public sync fn fits_int() -> Bool
        match is_int_literal(num_text)
            true =>
                match num_text as Int
                    Ok(n: Int) => return true
                    Err(bad: String) => return false
            false => return num_val >= -9007199254740992.0 and num_val <= 9007199254740992.0

    # Whether this number is a Byte: an integer from 0 to 255.
    public sync fn fits_byte() -> Bool
        match is_integral() and fits_int()
            false => return false
            true =>
                Int: n = as_int()
                return n >= 0 and n <= 255

    # The number as an Int, exactly. Check is_integral() and fits_int()
    # first: 0 otherwise.
    public sync fn as_int() -> Int
        match is_int_literal(num_text)
            true =>
                match num_text as Int
                    Ok(n: Int) => return n
                    Err(bad: String) => return 0
            false => ()
        match fits_int() and is_integral()
            true => return num_val as Int
            false => return 0

    # false if this value isn't a bool — check is_bool() first if that
    # distinction matters.
    public sync fn as_bool() -> Bool
        return bool_val

    # Field names, in parse order. Empty array for a non-object.
    public sync fn keys() -> Array(String)
        return obj_keys

public type JsonError(message: String)

# The `core.cast` constant for a decode error of the JSON codec, for the
# casts through JSON (docs/cast-table.md): `v as T` decodes `v` with the
# codec and turns its `JsonError` into one of the four constants. The
# messages it reads are the codec's own (compiler/src/codegen.rs,
# `emit_json_decode_value`), always "field '<name>': <why>".
public sync fn cast_error(message: String) -> String
    match core.strings.ends_with(message, ": null value")
        true => return core.cast.NULL_VALUE
        false => ()
    match core.strings.ends_with(message, ": missing field")
        true => return core.cast.MISSING_FIELD
        false => ()
    match core.strings.ends_with(message, "out of range") or core.strings.ends_with(message, "from 0 to 255")
        true => return core.cast.OUT_OF_RANGE
        false => return core.cast.WRONG_TYPE

# Whether `s` is an integer literal: an optional '-' and digits only.
sync fn is_int_literal(s: String) -> Bool
    Int: n = s.len()
    Int: i = 0
    match n > 0 and s.byte_at(0) == 45
        true =>
            i = 1
        false => ()
    match i >= n
        true => return false
        false => ()
    loop
        match i >= n
            true => break
            false => ()
        match core.bytes.is_digit(s.byte_at(i))
            true =>
                i = i + 1
            false => return false
    return true

# ── Construction helpers ────────────────────────────────────────────────────

fn make_null() -> JsonValue
    Array(JsonValue): no_arr = []
    Array(String): no_keys = []
    Array(JsonValue): no_vals = []
    return JsonValue(JSON_NULL, false, 0.0, "", no_arr, no_keys, no_vals, "")

fn make_bool(b: Bool) -> JsonValue
    Array(JsonValue): no_arr = []
    Array(String): no_keys = []
    Array(JsonValue): no_vals = []
    return JsonValue(JSON_BOOL, b, 0.0, "", no_arr, no_keys, no_vals, "")

# make_string/make_array/make_object are deliberately absent: each would
# take an already-owned pointer (String/Array) as a plain parameter and
# embed it into a JsonValue it constructs and returns, which crosses a
# function boundary between "where the value is owned" and "where it gets
# embedded" — see parse_array's doc comment below for why that's a real
# use-after-free, not just a style preference. make_null/make_bool
# stay as helpers because their only non-constant field is a
# scalar, never a pointer. A number carries its text (num_text), a pointer,
# so it is built inline in parse_number, never behind a helper.

# ── Byte classification ─────────────────────────────────────────────────────
#
# is_digit lives in core.bytes (shared with net.http, which needed the
# exact same one-liner for port-number parsing) rather than a private
# copy here.

fn is_ws(b: Int) -> Bool
    return b == 32 or b == 9 or b == 10 or b == 13

# sync: parse_string_body calls this 4 times in one expression to validate
# a \uXXXX escape's digits (is_hex_digit(h1) and is_hex_digit(h2) and ...) —
# left as a plain async fn, the compiler's parallel-hoist pass combines
# those 4 independent calls into a single leo_parallel_invoke fork-join
# group (same as it would for any 4 combinable calls to one function; see
# hex_val below for the concrete crash this caused). There's no reason for
# a pure byte-classification predicate to ever be a distribution
# candidate in the first place — sync removes it from that machinery
# entirely, not just this one call site.
sync fn is_hex_digit(b: Int) -> Bool
    return (b >= 48 and b <= 57) or (b >= 97 and b <= 102) or (b >= 65 and b <= 70)

# sync for the same reason as is_hex_digit: parse_string_body's \uXXXX
# decoding calls this 4 times in one expression
# ((hex_val(h1)*4096) + (hex_val(h2)*256) + (hex_val(h3)*16) + hex_val(h4)).
# Left as a plain async fn, the compiler hoisted those 4 calls into a
# leo_parallel_invoke fork-join group — reproduced directly via
# --emit-ir: the generated IR for this exact expression contained a
# `call void @leo_parallel_invoke(...)` that crashed at runtime the first
# time a \u escape was ever exercised (no prior test covered this path).
# Only meaningful once is_hex_digit(b) has confirmed b is a hex digit —
# returns 0 for anything else, so callers must validate first (see the
# \u escape handling in parse_string_body, which does).
sync fn hex_val(b: Int) -> Int
    return when
        b >= 48 and b <= 57 => b - 48
        b >= 97 and b <= 102 => b - 97 + 10
        b >= 65 and b <= 70 => b - 65 + 10
        _ => 0

# `n` (the document's total length) is threaded as a parameter through
# every parsing function below, computed once in parse(), instead of each
# function calling s.len() itself — s is the same unsliced full document
# at every level of recursion, so a fresh s.len() at every call site was a
# full-document rescan (String.len() has no cached length, unlike
# Array.len(); it compiles to a bare strlen()) repeated once per value in
# the document.
fn skip_ws(s: String, n: Int, pos: Int) -> Int
    Int: i = pos
    loop
        match i >= n
            true => break
            false => ()
        match is_ws(s.byte_at(i))
            true  =>
                i = i + 1
            false => break
    return i

# The low half of a surrogate pair, if `\uXXXX` at `at` is one (DC00-DFFF),
# else -1. sync, like hex_val: four calls in one expression. Its six bytes
# are at..at+5, so it fits when at + 6 <= n.
sync fn low_surrogate_at(s: String, n: Int, at: Int) -> Int
    match at + 6 > n
        true => return -1
        false => ()
    match s.byte_at(at) == 92 and s.byte_at(at + 1) == 117
        false => return -1
        true => ()
    Int: h1 = s.byte_at(at + 2)
    Int: h2 = s.byte_at(at + 3)
    Int: h3 = s.byte_at(at + 4)
    Int: h4 = s.byte_at(at + 5)
    match is_hex_digit(h1) and is_hex_digit(h2) and is_hex_digit(h3) and is_hex_digit(h4)
        false => return -1
        true => ()
    Int: cp = (hex_val(h1) * 4096) + (hex_val(h2) * 256) + (hex_val(h3) * 16) + hex_val(h4)
    match cp >= 56320 and cp <= 57343
        true => return cp
        false => return -1

# UTF-8 encode a Unicode code point, U+0000 to U+10FFFF (parse_string_body
# joins a surrogate pair into one code point first).
fn utf8_of(cp: Int) -> String
    match cp < 128
        true =>
            Byte: b0 = cp as Byte
            return b0 as String
        false =>
            match cp < 2048
                true =>
                    Byte: b0 = (192 + (cp / 64)) as Byte
                    Byte: b1 = (128 + (cp % 64)) as Byte
                    return (b0 as String) + (b1 as String)
                false =>
                    match cp < 65536
                        true =>
                            Byte: b0 = (224 + (cp / 4096)) as Byte
                            Byte: b1 = (128 + ((cp / 64) % 64)) as Byte
                            Byte: b2 = (128 + (cp % 64)) as Byte
                            return (b0 as String) + (b1 as String) + (b2 as String)
                        false =>
                            Byte: c0 = (240 + (cp / 262144)) as Byte
                            Byte: c1 = (128 + ((cp / 4096) % 64)) as Byte
                            Byte: c2 = (128 + ((cp / 64) % 64)) as Byte
                            Byte: c3 = (128 + (cp % 64)) as Byte
                            return (c0 as String) + (c1 as String) + (c2 as String) + (c3 as String)

# ── Position-carrying parse results ─────────────────────────────────────────
# Leonardo has no multi-return; `ok` doubles as the error channel since these
# types are internal-only (never surface past parse()'s Result(JsonValue)).

type ValueAt(ok: Bool, value: JsonValue, pos: Int)
type StrAt(ok: Bool, value: String, pos: Int)

fn match_literal(s: String, n: Int, pos: Int, lit: String) -> Bool
    Int: send = pos + lit.len()
    match send > n
        true  => return false
        false => return s.substring(pos, send) == lit

fn parse_number(s: String, n: Int, pos: Int) -> ValueAt
    Int: i = pos
    match i < n and s.byte_at(i) == 45
        true  =>
            i = i + 1
        false => ()
    Int: digits_from = i
    loop
        match i >= n
            true => break
            false => ()
        match core.bytes.is_digit(s.byte_at(i))
            true  =>
                i = i + 1
            false => break
    match i == digits_from
        true => return ValueAt(false, make_null(), pos)
        false => ()
    match i < n and s.byte_at(i) == 46
        true =>
            i = i + 1
            Int: frac_from = i
            loop
                match i >= n
                    true => break
                    false => ()
                match core.bytes.is_digit(s.byte_at(i))
                    true  =>
                        i = i + 1
                    false => break
            match i == frac_from
                true  => return ValueAt(false, make_null(), pos)
                false => ()
        false => ()
    match i < n and (s.byte_at(i) == 101 or s.byte_at(i) == 69)
        true =>
            i = i + 1
            match i < n and (s.byte_at(i) == 43 or s.byte_at(i) == 45)
                true  =>
                    i = i + 1
                false => ()
            Int: exp_from = i
            loop
                match i >= n
                    true => break
                    false => ()
                match core.bytes.is_digit(s.byte_at(i))
                    true  =>
                        i = i + 1
                    false => break
            match i == exp_from
                true  => return ValueAt(false, make_null(), pos)
                false => ()
        false => ()
    String: numstr = s.substring(pos, i)
    # String → Float is a fallible cast returning Result(Float) (docs/
    # cast-table.md). The grammar loop above only accepts well-formed JSON
    # numbers, so Err is unreachable in practice — but if it ever fires,
    # reporting a parse failure at this position is strictly more honest
    # than the old unchecked cast's silent garbage value.
    match numstr as Float
        Ok(v: Float) =>
            Array(JsonValue): no_arr = []
            Array(String): no_keys = []
            Array(JsonValue): no_vals = []
            return ValueAt(true, JsonValue(JSON_NUMBER, false, v, "", no_arr, no_keys, no_vals, numstr), i)
        Err(bad: String) =>
            return ValueAt(false, make_null(), pos)

fn parse_string_body(s: String, n: Int, pos: Int) -> StrAt
    Int: i = pos
    Int: seg_start = pos
    # Array(Byte), not String: String's `+`/concat (leo_str_concat) always
    # mallocs fresh space sized to both operands and copies both in full —
    # no spare capacity, so accumulating a string one escape at a time was
    # O(k^2) for k escape sequences. Array(Byte).append/.concat grow the
    # backing buffer geometrically (see leo_array_concat/_grow_right in
    # runtime/leo_array.c), so appending each decoded piece is amortized
    # O(1) — converted to a String once, at the end, via core.bytes.
    Array(Byte): acc = []
    loop
        match i >= n
            true => return StrAt(false, "", i)
            false => ()
        Int: b = s.byte_at(i)
        match b == 34
            true =>
                acc = acc.concat(core.bytes.from_string(s.substring(seg_start, i)))
                return StrAt(true, core.bytes.to_string(acc), i + 1)
            false => ()
        match b == 92
            true =>
                acc = acc.concat(core.bytes.from_string(s.substring(seg_start, i)))
                Int: ep = i + 1
                match ep >= n
                    true => return StrAt(false, "", ep)
                    false => ()
                Int: eb = s.byte_at(ep)
                # Chain of binary matches, not a multi-arm Int-literal
                # `match eb: 34 => ...; 92 => ...; ...` — that shape hit a
                # real codegen bug once one arm's body (the \u case below)
                # grew complex nested control flow: the compiler lost
                # track of the fall-through path out of that arm, so the
                # "seg_start = i" statement after this whole dispatch
                # became dead/unreachable code and the outer loop never
                # advanced past the first \u escape — reproduced directly
                # via --emit-ir (a `match.merge` block that should have
                # branched to the continuation instead had `unreachable`,
                # with the real continuation code orphaned under an
                # unreachable label). This chained-binary-match shape is
                # the same idiom already used successfully everywhere
                # else in this file (parse_value, parse_number, ...) and
                # doesn't trigger it.
                Bool: handled = false
                match eb == 34
                    true =>
                        acc.append(34 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 92
                    true =>
                        acc.append(92 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 47
                    true =>
                        acc.append(47 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 98
                    true =>
                        acc.append(8 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 102
                    true =>
                        acc.append(12 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 110
                    true =>
                        acc.append(10 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 114
                    true =>
                        acc.append(13 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 116
                    true =>
                        acc.append(9 as Byte)
                        i = ep + 1
                        handled = true
                    false => ()
                match eb == 117
                    true =>
                        match ep + 4 >= n
                            true  => return StrAt(false, "", ep + 1)
                            false => ()
                        Int: h1 = s.byte_at(ep + 1)
                        Int: h2 = s.byte_at(ep + 2)
                        Int: h3 = s.byte_at(ep + 3)
                        Int: h4 = s.byte_at(ep + 4)
                        match is_hex_digit(h1) and is_hex_digit(h2) and is_hex_digit(h3) and is_hex_digit(h4)
                            false => return StrAt(false, "", ep + 1)
                            true  => ()
                        Int: cp = (hex_val(h1) * 4096) + (hex_val(h2) * 256) + (hex_val(h3) * 16) + hex_val(h4)
                        i = ep + 5
                        # A character beyond the BMP is a surrogate pair,
                        # two escapes (RFC 8259 §7): "😀" is one
                        # emoji, U+1F600. Each half used to be encoded on its
                        # own (CESU-8, not UTF-8): found by the agent fuzzer
                        # (tests/run_agent_fuzz.sh), whose scripts escape
                        # every non-ASCII character as Python's json does. A
                        # half without its partner has no UTF-8 form: it is
                        # U+FFFD.
                        match cp >= 55296 and cp <= 57343
                            true =>
                                Int: low = low_surrogate_at(s, n, i)
                                match cp <= 56319 and low >= 0
                                    true =>
                                        cp = 65536 + ((cp - 55296) * 1024) + (low - 56320)
                                        i = i + 6
                                    false =>
                                        cp = 65533
                            false => ()
                        acc = acc.concat(core.bytes.from_string(utf8_of(cp)))
                        handled = true
                    false => ()
                match handled
                    false => return StrAt(false, "", ep)
                    true  => ()
                seg_start = i
            false =>
                i = i + 1

fn parse_array(s: String, n: Int, pos: Int) -> ValueAt
    Int: p = skip_ws(s, n, pos + 1)
    Array(JsonValue): items = []
    # arr_json(items) is NOT used here: it would take `items` as a plain
    # parameter and embed it into a JsonValue it constructs and returns —
    # crossing a function boundary between "where items is owned" (this
    # frame) and "where it gets embedded" (the helper's frame). The runtime
    # only knows how to detach an embedded pointer field from the CURRENT
    # frame's allocation ledger (see gen_constructor_call's embedded-field
    # handling); a value owned by a *different* (caller) frame silently
    # fails to detach, stays registered there, and gets freed out from
    # under the struct it was just embedded into as soon as that caller
    # frame tears down — a real use-after-free, reproduced and diagnosed
    # while building this parser. So the one JsonValue(...) construction
    # that embeds `items` (a pointer-typed local) is written inline, in
    # the same function that owns it, never behind a
    # make_*(already-owned-pointer) helper call — and only on the success
    # paths below, where it's actually returned: the failure paths return
    # make_null() instead, since callers never read `.value` when `.ok` is
    # false (only `.pos`) — building the real JsonValue there was pure
    # wasted work construcing a value nobody would ever look at.
    Array(String): no_keys = []
    Array(JsonValue): no_vals = []
    match p < n and s.byte_at(p) == 93
        true => return ValueAt(true, JsonValue(JSON_ARRAY, false, 0.0, "", items, no_keys, no_vals, ""), p + 1)
        false => ()
    loop
        ValueAt: r = parse_value(s, n, p)
        match r.ok
            true  => ()
            false => return ValueAt(false, make_null(), r.pos)
        items.append(r.value)
        p = skip_ws(s, n, r.pos)
        match p >= n
            true => return ValueAt(false, make_null(), p)
            false => ()
        match s.byte_at(p) == 44
            true  =>
                p = skip_ws(s, n, p + 1)
            false => break
    match p < n and s.byte_at(p) == 93
        true  => return ValueAt(true, JsonValue(JSON_ARRAY, false, 0.0, "", items, no_keys, no_vals, ""), p + 1)
        false => return ValueAt(false, make_null(), p)

fn parse_object(s: String, n: Int, pos: Int) -> ValueAt
    Int: p = skip_ws(s, n, pos + 1)
    Array(String): keys = []
    Array(JsonValue): vals = []
    Array(JsonValue): no_arr = []
    # Same reasoning as parse_array above: the real JsonValue(...) is only
    # constructed on the two success paths; every failure path returns
    # make_null() since only `.pos` is ever read on `.ok == false`.
    match p < n and s.byte_at(p) == 125
        true => return ValueAt(true, JsonValue(JSON_OBJECT, false, 0.0, "", no_arr, keys, vals, ""), p + 1)
        false => ()
    loop
        match p >= n or s.byte_at(p) != 34
            true => return ValueAt(false, make_null(), p)
            false => ()
        StrAt: kr = parse_string_body(s, n, p + 1)
        match kr.ok
            true  => ()
            false => return ValueAt(false, make_null(), kr.pos)
        p = skip_ws(s, n, kr.pos)
        match p >= n or s.byte_at(p) != 58
            true => return ValueAt(false, make_null(), p)
            false => ()
        ValueAt: vr = parse_value(s, n, p + 1)
        match vr.ok
            true  => ()
            false => return ValueAt(false, make_null(), vr.pos)
        keys.append(kr.value)
        vals.append(vr.value)
        p = skip_ws(s, n, vr.pos)
        match p >= n
            true => return ValueAt(false, make_null(), p)
            false => ()
        match s.byte_at(p) == 44
            true  =>
                p = skip_ws(s, n, p + 1)
            false => break
    match p < n and s.byte_at(p) == 125
        true  => return ValueAt(true, JsonValue(JSON_OBJECT, false, 0.0, "", no_arr, keys, vals, ""), p + 1)
        false => return ValueAt(false, make_null(), p)

fn parse_value(s: String, n: Int, pos: Int) -> ValueAt
    Int: p = skip_ws(s, n, pos)
    match p >= n
        true => return ValueAt(false, make_null(), p)
        false => ()
    Int: b = s.byte_at(p)
    match b == 34
        true =>
            StrAt: r = parse_string_body(s, n, p + 1)
            match r.ok
                true  =>
                    Array(JsonValue): no_arr = []
                    Array(String): no_keys = []
                    Array(JsonValue): no_vals = []
                    return ValueAt(true, JsonValue(JSON_STRING, false, 0.0, r.value, no_arr, no_keys, no_vals, ""), r.pos)
                false => return ValueAt(false, make_null(), r.pos)
        false => ()
    match b == 123
        true => return parse_object(s, n, p)
        false => ()
    match b == 91
        true => return parse_array(s, n, p)
        false => ()
    match b == 116
        true =>
            match match_literal(s, n, p, "true")
                true  => return ValueAt(true, make_bool(true), p + 4)
                false => return ValueAt(false, make_null(), p)
        false => ()
    match b == 102
        true =>
            match match_literal(s, n, p, "false")
                true  => return ValueAt(true, make_bool(false), p + 5)
                false => return ValueAt(false, make_null(), p)
        false => ()
    match b == 110
        true =>
            match match_literal(s, n, p, "null")
                true  => return ValueAt(true, make_null(), p + 4)
                false => return ValueAt(false, make_null(), p)
        false => ()
    match b == 45 or core.bytes.is_digit(b)
        true => return parse_number(s, n, p)
        false => ()
    return ValueAt(false, make_null(), p)

public fn parse(text: String) -> Result(JsonValue)
    Int: n = text.len()
    ValueAt: r = parse_value(text, n, 0)
    match r.ok
        false =>
            return Err(JsonError("invalid JSON at byte " + (r.pos as String)))
        true =>
            Int: trailing = skip_ws(text, n, r.pos)
            match trailing == n
                true  => return Ok(r.value)
                false => return Err(JsonError("trailing data after JSON value"))

# ── Encoding (the complement of parse — §12's cluster.observability is
# the first caller of escape_string; net.rest is the first caller of
# stringify) ─────────────────────────────────────────────────────────────
#
# escape_string is the one genuinely reusable, easy-to-get-wrong piece on
# its own: correctly escaping "/\/control characters in a value that may
# come from untrusted input (e.g. a peer's own node_id/host over gossip,
# or a REST request body echoed back in an error message) so the result
# is valid JSON regardless of what's in it. A full JsonValue -> String
# tree encoder (stringify, below) stayed out of scope for longer than
# escape_string precisely because every earlier caller only ever needed
# to assemble a handful of known scalar fields by hand — net.rest's REST
# handlers are the first caller with a genuine need to encode an
# arbitrary JsonValue tree (a handler may want to echo back or transform
# a parsed request body), where hand-rolling the concatenation for an
# arbitrary/unknown shape isn't reasonable to ask of every handler
# author.

fn hex_digit(n: Int) -> String
    match n < 10
        true  => return (n as String)
        false =>
            match n == 10
                true => return "a"
                false =>
                    match n == 11
                        true => return "b"
                        false =>
                            match n == 12
                                true => return "c"
                                false =>
                                    match n == 13
                                        true => return "d"
                                        false =>
                                            match n == 14
                                                true => return "e"
                                                false => return "f"

public fn escape_string(s: String) -> String
    String: out = ""
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = s.byte_at(i)
        match b == 34
            true =>
                out = out + "\\\""
            false =>
                match b == 92
                    true =>
                        out = out + "\\\\"
                    false =>
                        match b == 10
                            true =>
                                out = out + "\\n"
                            false =>
                                match b == 13
                                    true =>
                                        out = out + "\\r"
                                    false =>
                                        match b == 9
                                            true =>
                                                out = out + "\\t"
                                            false =>
                                                match b < 32
                                                    true =>
                                                        out = out + "\\u00" + hex_digit(b / 16) + hex_digit(b % 16)
                                                    false =>
                                                        out = out + core.strings.char_at(s, i)
        i = i + 1
    return out

# Encodes a JsonValue tree back to its JSON text form — same "plain string
# concatenation, nothing fancy" idiom as escape_string above, not an
# Array(Byte)-accumulation pass (a REST response body is small enough
# that the simpler concatenation reads more clearly, and matches how
# escape_string itself is already written in this same file).
public fn stringify(v: JsonValue) -> String
    match v.is_null()
        true => return "null"
        false => ()
    match v.is_bool()
        true =>
            match v.as_bool()
                true  => return "true"
                false => return "false"
        false => ()
    match v.is_number()
        true => return v.number_text()
        false => ()
    match v.is_string()
        true =>
            match v.as_string()
                Some(s: String) => return "\"" + escape_string(s) + "\""
                None => return "\"\""
        false => ()
    match v.is_array()
        true => return stringify_array(v)
        false => ()
    return stringify_object(v)

fn stringify_array(v: JsonValue) -> String
    String: out = "["
    Int: n = v.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true  =>
                out = out + ","
            false => ()
        match v.at(i)
            Some(item: JsonValue) =>
                out = out + stringify(item)
            None => ()
        i = i + 1
    return out + "]"

fn stringify_object(v: JsonValue) -> String
    String: out = "{"
    Array(String): ks = v.keys()
    Int: n = ks.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true  =>
                out = out + ","
            false => ()
        String: k = ks.get(i)
        match v.get(k)
            Some(vv: JsonValue) =>
                out = out + "\"" + escape_string(k) + "\":" + stringify(vv)
            None => ()
        i = i + 1
    return out + "}"
