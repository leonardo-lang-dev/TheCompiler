# core.strings — a rich string toolkit, written in Leonardo.
#
# String itself is a compiler builtin (like Array(T)) — there's no way to
# attach new methods to it from SDK code, so this is a module of plain
# functions rather than an `interface String`, called as
# `core.strings.trim(s)` rather than `s.trim()`. Everything here builds on
# the same compiler primitives core.json/net.http already use: .len(),
# .byte_at(i), .substring(from, to), casts, and core.bytes for the
# Array(Byte) <-> String bridge.
#
# Every function that builds a new string accumulates into an
# Array(Byte) and converts once via core.bytes.to_string() at the end,
# never via `String: acc = acc + piece` in a loop — String's `+`
# (leo_str_concat) mallocs fresh space sized to both operands every call
# with no spare capacity, so repeated concatenation is O(k^2) for k
# pieces (see core.json's own parse_string_body for the same fix
# applied there). None of these functions use Array(T).concat() either —
# historically because leo_array_concat *consumed* its second argument
# (freed its buffer and handle after merging, so reusing the same array
# as concat's second operand was a use-after-free, confirmed directly
# while building this module). That footgun was fixed in the
# compiler-debt pass (scalar-element arguments are left intact; see
# docs/status.md), but the .append() loops stay: byte-at-a-time append
# is the right shape here anyway, no per-piece chunk arrays needed.
#
# ASCII-only by design: to_upper/to_lower map 'a'-'z' <-> 'A'-'Z' only,
# and reverse() reverses raw bytes — correct for ASCII, but it will
# corrupt any multi-byte UTF-8 sequence in the string (byte order within
# a multi-byte codepoint gets scrambled). There's no UTF-8 decoding
# primitive in the language yet (only encoding — see core.json's
# utf8_of) to do this properly for arbitrary Unicode text.
module core.strings

import core.bytes

sync fn is_ws(b: Int) -> Bool
    return b == 32 or b == 9 or b == 10 or b == 13

sync fn upper_byte(b: Int) -> Int
    match b >= 97 and b <= 122
        true  => return b - 32
        false => return b

sync fn lower_byte(b: Int) -> Int
    match b >= 65 and b <= 90
        true  => return b + 32
        false => return b

# ── Basic ────────────────────────────────────────────────────────────────

public sync fn is_empty(s: String) -> Bool
    return s.len() == 0

public sync fn char_at(s: String, i: Int) -> String
    return (s.byte_at(i) as Byte) as String

# ── Search ───────────────────────────────────────────────────────────────

public sync fn starts_with(s: String, prefix: String) -> Bool
    Int: pn = prefix.len()
    match pn > s.len()
        true  => return false
        false => return s.substring(0, pn) == prefix

public sync fn ends_with(s: String, suffix: String) -> Bool
    Int: sn = suffix.len()
    Int: n = s.len()
    match sn > n
        true  => return false
        false => return s.substring(n - sn, n) == suffix

# Empty needle matches at `from` immediately (the conventional edge case,
# matching most languages' `indexOf`).
public sync fn index_of_from(s: String, needle: String, from: Int) -> Option(Int)
    Int: n = s.len()
    Int: m = needle.len()
    match m == 0
        true =>
            match from <= n
                true  => return Some(from)
                false => return None
        false => ()
    Int: last_start = n - m
    Int: p = from
    match p < 0
        true =>
            p = 0
        false => ()
    loop
        match p > last_start
            true => return None
            false => ()
        match s.substring(p, p + m) == needle
            true  => return Some(p)
            false => ()
        p = p + 1

public sync fn index_of(s: String, needle: String) -> Option(Int)
    return index_of_from(s, needle, 0)

public sync fn last_index_of(s: String, needle: String) -> Option(Int)
    Int: n = s.len()
    Int: m = needle.len()
    match m == 0
        true => return Some(n)
        false => ()
    Int: p = n - m
    loop
        match p < 0
            true => return None
            false => ()
        match s.substring(p, p + m) == needle
            true  => return Some(p)
            false => ()
        p = p - 1

public sync fn contains(s: String, needle: String) -> Bool
    match needle.len() == 0
        true => return true
        false => ()
    match index_of(s, needle)
        Some(x: Int) => return true
        None => return false

# All non-overlapping match positions, left to right. An empty needle
# matches nothing (a deliberate simplification — every position would
# otherwise "match", which is rarely what's wanted).
public sync fn find_all(s: String, needle: String) -> Array(Int)
    Array(Int): result = []
    Int: m = needle.len()
    match m == 0
        true => return result
        false => ()
    Int: n = s.len()
    Int: last_start = n - m
    Int: p = 0
    loop
        match p > last_start
            true => return result
            false => ()
        match s.substring(p, p + m) == needle
            true =>
                result.append(p)
                p = p + m
            false =>
                p = p + 1

# Iterate every non-overlapping occurrence of `needle` — the "foreach over
# a sub-pattern" operation, built on find_all + Array(Int)'s own .foreach:
#
#   core.strings.find_all(s, "cat").foreach(fn(pos) =>
#       io.console.println("found at " + (pos as String)))
#
public sync fn count(s: String, needle: String) -> Int
    Int: m = needle.len()
    match m == 0
        true => return 0
        false => ()
    Int: n = s.len()
    Int: last_start = n - m
    Int: p = 0
    Int: c = 0
    loop
        match p > last_start
            true => return c
            false => ()
        match s.substring(p, p + m) == needle
            true =>
                c = c + 1
                p = p + m
            false =>
                p = p + 1

public sync fn equals_ignore_case(a: String, b: String) -> Bool
    match a.len() == b.len()
        true =>
            Int: n = a.len()
            Int: i = 0
            loop
                match i >= n
                    true => return true
                    false => ()
                match lower_byte(a.byte_at(i)) == lower_byte(b.byte_at(i))
                    true  => ()
                    false => return false
                i = i + 1
        false => return false

# ── Split / join ─────────────────────────────────────────────────────────

# Splits on every occurrence of `sep`, keeping empty segments (so
# "a,,b".split(",") is ["a", "", "b"]) — the literal-delimiter
# counterpart to split_whitespace's collapsing behavior below. An empty
# `sep` returns `[s]` unchanged rather than splitting between every byte.
public sync fn split(s: String, sep: String) -> Array(String)
    Int: sn = sep.len()
    Array(String): parts = []
    match sn == 0
        true =>
            parts.append(s)
            return parts
        false => ()
    Int: n = s.len()
    Int: seg_start = 0
    Int: pos = 0
    Int: last_start = n - sn
    loop
        match pos > last_start
            true => break
            false => ()
        match s.substring(pos, pos + sn) == sep
            true =>
                parts.append(s.substring(seg_start, pos))
                pos = pos + sn
                seg_start = pos
            false =>
                pos = pos + 1
    parts.append(s.substring(seg_start, n))
    return parts

# Splits on runs of whitespace (space/tab/\n/\r), discarding empty
# segments — the shell/awk-style "words" split, not split(s, " ").
public sync fn split_whitespace(s: String) -> Array(String)
    Int: n = s.len()
    Array(String): parts = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                match is_ws(s.byte_at(i))
                    true =>
                        i = i + 1
                    false =>
                        Int: seg_start = i
                        loop
                            match i >= n
                                true => break
                                false =>
                                    match is_ws(s.byte_at(i))
                                        true  => break
                                        false =>
                                            i = i + 1
                        parts.append(s.substring(seg_start, i))
    return parts

# Splits on \n, trimming a preceding \r from each line (so both \n and
# \r\n line endings work). No trailing empty line for a string ending in
# \n.
public sync fn lines(s: String) -> Array(String)
    Int: n = s.len()
    Array(String): result = []
    Int: seg_start = 0
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                match s.byte_at(i) == 10
                    true =>
                        Int: end = i
                        match end > seg_start and s.byte_at(end - 1) == 13
                            true =>
                                end = end - 1
                            false => ()
                        result.append(s.substring(seg_start, end))
                        i = i + 1
                        seg_start = i
                    false =>
                        i = i + 1
    match seg_start < n
        true =>
            result.append(s.substring(seg_start, n))
        false => ()
    return result

public sync fn join(parts: Array(String), sep: String) -> String
    Int: total = parts.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i >= total
            true => break
            false =>
                match i > 0
                    true =>
                        Int: sj = 0
                        Int: sn = sep.len()
                        loop
                            match sj >= sn
                                true => break
                                false =>
                                    acc.append(sep.byte_at(sj) as Byte)
                                    sj = sj + 1
                    false => ()
                String: part = parts.get(i)
                Int: pj = 0
                Int: pn = part.len()
                loop
                    match pj >= pn
                        true => break
                        false =>
                            acc.append(part.byte_at(pj) as Byte)
                            pj = pj + 1
                i = i + 1
    return core.bytes.to_string(acc)

# ── Trim ─────────────────────────────────────────────────────────────────

public sync fn trim_start(s: String) -> String
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                match is_ws(s.byte_at(i))
                    true =>
                        i = i + 1
                    false => break
    return s.substring(i, n)

public sync fn trim_end(s: String) -> String
    Int: n = s.len()
    Int: i = n
    loop
        match i <= 0
            true => break
            false =>
                match is_ws(s.byte_at(i - 1))
                    true =>
                        i = i - 1
                    false => break
    return s.substring(0, i)

public sync fn trim(s: String) -> String
    return trim_end(trim_start(s))

# ── Pad ──────────────────────────────────────────────────────────────────
#
# `pad` is treated as a single padding character — only its first byte is
# used, regardless of pad's own length.

public sync fn pad_left(s: String, width: Int, pad: String) -> String
    Int: n = s.len()
    match n >= width or pad.len() == 0
        true => return s
        false => ()
    Int: needed = width - n
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i >= needed
            true => break
            false =>
                acc.append(pad.byte_at(0) as Byte)
                i = i + 1
    Int: j = 0
    loop
        match j >= n
            true => break
            false =>
                acc.append(s.byte_at(j) as Byte)
                j = j + 1
    return core.bytes.to_string(acc)

public sync fn pad_right(s: String, width: Int, pad: String) -> String
    Int: n = s.len()
    match n >= width or pad.len() == 0
        true => return s
        false => ()
    Int: needed = width - n
    Array(Byte): acc = []
    Int: j = 0
    loop
        match j >= n
            true => break
            false =>
                acc.append(s.byte_at(j) as Byte)
                j = j + 1
    Int: i = 0
    loop
        match i >= needed
            true => break
            false =>
                acc.append(pad.byte_at(0) as Byte)
                i = i + 1
    return core.bytes.to_string(acc)

# ── Case ─────────────────────────────────────────────────────────────────

public sync fn to_upper(s: String) -> String
    Int: n = s.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                acc.append(upper_byte(s.byte_at(i)) as Byte)
                i = i + 1
    return core.bytes.to_string(acc)

public sync fn to_lower(s: String) -> String
    Int: n = s.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                acc.append(lower_byte(s.byte_at(i)) as Byte)
                i = i + 1
    return core.bytes.to_string(acc)

# ── Transform ────────────────────────────────────────────────────────────

public sync fn reverse(s: String) -> String
    Int: n = s.len()
    Array(Byte): acc = []
    Int: i = n - 1
    loop
        match i < 0
            true => break
            false =>
                acc.append(s.byte_at(i) as Byte)
                i = i - 1
    return core.bytes.to_string(acc)

public sync fn repeat(s: String, n: Int) -> String
    match n <= 0
        true => return ""
        false => ()
    Int: slen = s.len()
    Array(Byte): acc = Array.with_capacity(slen * n)
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                Int: k = 0
                loop
                    match k >= slen
                        true => break
                        false =>
                            acc.append(s.byte_at(k) as Byte)
                            k = k + 1
                i = i + 1
    return core.bytes.to_string(acc)

public sync fn replace(s: String, from: String, to: String) -> String
    Int: fn_len = from.len()
    match fn_len == 0
        true => return s
        false => ()
    Int: n = s.len()
    Int: to_len = to.len()
    Array(Byte): acc = []
    Int: pos = 0
    Int: last_start = n - fn_len
    loop
        match pos > last_start
            true => break
            false =>
                match s.substring(pos, pos + fn_len) == from
                    true =>
                        Int: tj = 0
                        loop
                            match tj >= to_len
                                true => break
                                false =>
                                    acc.append(to.byte_at(tj) as Byte)
                                    tj = tj + 1
                        pos = pos + fn_len
                    false =>
                        acc.append(s.byte_at(pos) as Byte)
                        pos = pos + 1
    loop
        match pos >= n
            true => break
            false =>
                acc.append(s.byte_at(pos) as Byte)
                pos = pos + 1
    return core.bytes.to_string(acc)

public sync fn replace_first(s: String, from: String, to: String) -> String
    Int: fn_len = from.len()
    match fn_len == 0
        true => return s
        false => ()
    Int: n = s.len()
    Int: to_len = to.len()
    Array(Byte): acc = []
    Int: pos = 0
    Int: last_start = n - fn_len
    Bool: done = false
    loop
        match done or pos > last_start
            true => break
            false =>
                match s.substring(pos, pos + fn_len) == from
                    true =>
                        Int: tj = 0
                        loop
                            match tj >= to_len
                                true => break
                                false =>
                                    acc.append(to.byte_at(tj) as Byte)
                                    tj = tj + 1
                        pos = pos + fn_len
                        done = true
                    false =>
                        acc.append(s.byte_at(pos) as Byte)
                        pos = pos + 1
    loop
        match pos >= n
            true => break
            false =>
                acc.append(s.byte_at(pos) as Byte)
                pos = pos + 1
    return core.bytes.to_string(acc)

# ── Format ───────────────────────────────────────────────────────────────

# Replaces each `{}` in `template`, in order, with the corresponding
# element of `args` (already stringified by the caller — there's no
# variadic/auto-stringify mechanism to hook into). Extra `{}` past the
# end of `args` are left as literal text.
#
#   core.strings.format("{} is {} years old", ["Ada", "36"])
#   -> "Ada is 36 years old"
public sync fn format(template: String, args: Array(String)) -> String
    Int: n = template.len()
    Int: nargs = args.len()
    Array(Byte): acc = []
    Int: i = 0
    Int: arg_idx = 0
    loop
        match i >= n
            true => break
            false =>
                match i + 1 < n and template.byte_at(i) == 123 and template.byte_at(i + 1) == 125
                    true =>
                        match arg_idx < nargs
                            true =>
                                String: a = args.get(arg_idx)
                                Int: aj = 0
                                Int: an = a.len()
                                loop
                                    match aj >= an
                                        true => break
                                        false =>
                                            acc.append(a.byte_at(aj) as Byte)
                                            aj = aj + 1
                                arg_idx = arg_idx + 1
                            false =>
                                acc.append(123 as Byte)
                                acc.append(125 as Byte)
                        i = i + 2
                    false =>
                        acc.append(template.byte_at(i) as Byte)
                        i = i + 1
    return core.bytes.to_string(acc)
