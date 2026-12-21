# core.yaml — a YAML-SUBSET parser, written in Leonardo, mirroring
# core.json's architecture (tagged-union YamlValue, recursive-descent,
# position-carrying internal result types, Result(YamlValue) public API).
#
# Written for one real use case: small, hand-authored config files (REST
# route declarations, net.rest) — not a general YAML 1.2 implementation.
# Supported: block mappings (`key: value`), block sequences (`- item`,
# including the compact "- key: value" mapping-in-sequence-item shape),
# arbitrary nesting via indentation, single/double-quoted scalars, `#`
# comments, blank lines, and null/bool/number/string scalar resolution
# for unquoted scalars.
#
# Explicitly NOT supported (rejected or simply not recognized as special,
# never silently misparsed as something else): flow style (`{a: 1}`,
# `[1, 2]`), anchors/aliases (`&x`, `*x`), merge keys (`<<`), tags
# (`!!str`), multi-document streams (`---`/`...`), block scalars (`|`,
# `>`), non-scalar mapping keys, quoted mapping keys, tab characters in
# indentation (a hard parse error, never silently treated as spaces),
# and YAML 1.1 boolean synonyms (`yes`/`no`/`on`/`off` resolve as plain
# strings, not booleans — sidesteps the classic "Norway problem"
# ambiguity on purpose).
module core.yaml

import core.strings
import core.bytes

const Int: YAML_NULL     = 0
const Int: YAML_BOOL     = 1
const Int: YAML_NUMBER   = 2
const Int: YAML_STRING   = 3
const Int: YAML_SEQUENCE = 4
const Int: YAML_MAPPING  = 5

public interface YamlValue
    Int: tag
    Bool: bool_val
    Float: num_val
    String: str_val
    Array(YamlValue): seq_val
    Array(String): map_keys
    Array(YamlValue): map_vals
    # A number's text exactly as written, so that an integer is read
    # exactly (as_int). num_val alone is a Float, exact for integers only
    # up to 2^53. Empty for a non-number. Same as core.json's num_text.
    String: num_text

    public sync fn is_null() -> Bool
        return tag == YAML_NULL

    public sync fn is_bool() -> Bool
        return tag == YAML_BOOL

    public sync fn is_number() -> Bool
        return tag == YAML_NUMBER

    public sync fn is_string() -> Bool
        return tag == YAML_STRING

    public sync fn is_sequence() -> Bool
        return tag == YAML_SEQUENCE

    public sync fn is_mapping() -> Bool
        return tag == YAML_MAPPING

    # Element count for a sequence, key count for a mapping; 0 otherwise.
    public sync fn len() -> Int
        match tag == YAML_SEQUENCE
            true =>
                return seq_val.len()
            false =>
                match tag == YAML_MAPPING
                    true  => return map_keys.len()
                    false => return 0

    public sync fn get(key: String) -> Option(YamlValue)
        Int: i = 0
        Int: n = map_keys.len()
        loop
            match i >= n
                true => break
                false => ()
            match map_keys.get(i) == key
                true => return Some(map_vals.get(i))
                false => ()
            i = i + 1
        return None

    public sync fn at(i: Int) -> Option(YamlValue)
        match i < 0 or i >= seq_val.len()
            true  => return None
            false => return Some(seq_val.get(i))

    public sync fn as_string() -> Option(String)
        match tag == YAML_STRING
            true  => return Some(str_val)
            false => return None

    # 0.0 if this value isn't a number — check is_number() first if that
    # distinction matters.
    public sync fn as_number() -> Float
        return num_val

    # The number's text, as written in the YAML ("" for a non-number).
    public sync fn number_text() -> String
        return num_text

    # Whether this number has no fractional part: 42, -3, 2.0, 1e3.
    # .nan and .inf are not integers.
    public sync fn is_integral() -> Bool
        match tag == YAML_NUMBER
            false => return false
            true => ()
        match is_int_literal(num_text)
            true => return true
            false => ()
        # Inside Int's range, cast and compare. NaN fails both comparisons.
        match num_val >= -9000000000000000000.0 and num_val <= 9000000000000000000.0
            true => return ((num_val as Int) as Float) == num_val
            false => ()
        # Beyond Int's range every finite Float is a whole number; casting
        # it would be out of range, so don't. x - x is NaN for ±inf and NaN,
        # 0.0 for every finite x.
        return (num_val - num_val) == 0.0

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

    # Field names, in document order. Empty array for a non-mapping.
    public sync fn keys() -> Array(String)
        return map_keys

public type YamlError(message: String, line: Int)

# Whether `s` is an integer literal: an optional '-' or '+' and digits
# only (YAML 1.2's decimal int).
sync fn is_int_literal(s: String) -> Bool
    Int: n = s.len()
    Int: i = 0
    match n > 0 and (s.byte_at(0) == 45 or s.byte_at(0) == 43)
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

# Whether `s` starts like a number: an optional sign, then a digit, or a
# '.' and a digit. Lets `s as Float` (strtod) see only these, so that
# `inf`, `nan` and `infinity` stay strings, as in YAML 1.2.
sync fn starts_numeric(s: String) -> Bool
    Int: n = s.len()
    Int: i = 0
    match n > 0 and (s.byte_at(0) == 45 or s.byte_at(0) == 43)
        true =>
            i = 1
        false => ()
    match i < n and core.bytes.is_digit(s.byte_at(i))
        true => return true
        false => ()
    return i + 1 < n and s.byte_at(i) == 46 and core.bytes.is_digit(s.byte_at(i + 1))

# ── Construction helpers ────────────────────────────────────────────────────
# Same reasoning as core.json's make_null/make_bool: only safe for
# scalar-only variants (no pointer field to embed) — see core.json's own
# header comment on why make_string/make_array/make_object are absent there.
# make_string is likewise absent here for the same reason (str_val would be
# an already-owned pointer crossing a frame boundary); every scalar-string
# YamlValue is constructed inline at its one real call site (parse_scalar).
# A number carries its text (num_text), a pointer too, so it is built
# inline in parse_scalar, never behind a helper.

fn make_null() -> YamlValue
    Array(YamlValue): no_seq = []
    Array(String): no_keys = []
    Array(YamlValue): no_vals = []
    return YamlValue(YAML_NULL, false, 0.0, "", no_seq, no_keys, no_vals, "")

fn make_bool(b: Bool) -> YamlValue
    Array(YamlValue): no_seq = []
    Array(String): no_keys = []
    Array(YamlValue): no_vals = []
    return YamlValue(YAML_BOOL, b, 0.0, "", no_seq, no_keys, no_vals, "")

# ── Preprocessing: raw text -> parallel (content, indent, source-line#)
# arrays, comments/trailing-whitespace stripped, blank lines dropped ────────

type PreprocessResult(ok: Bool, lines: Array(String), indents: Array(Int), line_nums: Array(Int), err_msg: String, err_line: Int)

# Strips a `#` comment to end of line, respecting single/double quotes (a
# `#` inside a quoted scalar is data, not a comment marker). Does not
# validate quote balance — an unterminated quote is caught later, when the
# scalar itself is parsed.
fn strip_comment(line: String) -> String
    Int: n = line.len()
    Int: i = 0
    Bool: in_squote = false
    Bool: in_dquote = false
    loop
        match i >= n
            true => return line
            false => ()
        Int: b = line.byte_at(i)
        match in_squote
            true =>
                match b == 39
                    true =>
                        in_squote = false
                    false => ()
            false =>
                match in_dquote
                    true =>
                        match b == 92 and i + 1 < n
                            true =>
                                i = i + 1
                            false =>
                                match b == 34
                                    true =>
                                        in_dquote = false
                                    false => ()
                    false =>
                        match b == 39
                            true =>
                                in_squote = true
                            false =>
                                match b == 34
                                    true =>
                                        in_dquote = true
                                    false =>
                                        match b == 35
                                            true => return line.substring(0, i)
                                            false => ()
        i = i + 1

fn preprocess(text: String) -> PreprocessResult
    Array(String): raw_lines = core.strings.lines(text)
    Array(String): out_lines = []
    Array(Int): out_indents = []
    Array(Int): out_line_nums = []
    Int: n = raw_lines.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: raw = raw_lines.get(i)
        Int: raw_len = raw.len()
        Int: j = 0
        loop
            match j >= raw_len
                true => break
                false => ()
            match raw.byte_at(j) == 32
                true =>
                    j = j + 1
                false => break
        match j < raw_len and raw.byte_at(j) == 9
            true =>
                Array(String): empty_l = []
                Array(Int): empty_i = []
                Array(Int): empty_n = []
                return PreprocessResult(false, empty_l, empty_i, empty_n, "tab character in indentation", i + 1)
            false => ()
        String: without_indent = raw.substring(j, raw_len)
        String: without_comment = strip_comment(without_indent)
        String: trimmed = core.strings.trim_end(without_comment)
        match trimmed == ""
            true => ()
            false =>
                out_lines.append(trimmed)
                out_indents.append(j)
                out_line_nums.append(i + 1)
        i = i + 1
    return PreprocessResult(true, out_lines, out_indents, out_line_nums, "", 0)

# ── Scalar resolution ────────────────────────────────────────────────────────

fn unescape_dquote(body: String) -> String
    Array(Byte): acc = []
    Int: n = body.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = body.byte_at(i)
        match b == 92 and i + 1 < n
            true =>
                Int: eb = body.byte_at(i + 1)
                match eb == 110
                    true =>
                        acc.append(10 as Byte)
                        i = i + 2
                    false =>
                        match eb == 116
                            true =>
                                acc.append(9 as Byte)
                                i = i + 2
                            false =>
                                match eb == 34
                                    true =>
                                        acc.append(34 as Byte)
                                        i = i + 2
                                    false =>
                                        match eb == 92
                                            true =>
                                                acc.append(92 as Byte)
                                                i = i + 2
                                            false =>
                                                acc.append(b as Byte)
                                                i = i + 1
            false =>
                acc.append(b as Byte)
                i = i + 1
    return core.bytes.to_string(acc)

# Resolves ONE raw scalar token (already comment/whitespace-stripped) into a
# typed YamlValue: quoted strings are always strings (no type resolution
# attempted); unquoted scalars resolve null/bool/number/string in that
# order. Deliberately does not resolve yes/no/on/off/y/n as booleans (only
# exact `true`/`false`, case-sensitive) — see this module's own header
# comment.
fn parse_scalar(raw: String) -> YamlValue
    String: s = core.strings.trim(raw)
    Int: n = s.len()
    match n >= 2 and s.byte_at(0) == 34 and s.byte_at(n - 1) == 34
        true =>
            YamlValue: v = make_null()
            String: body = unescape_dquote(s.substring(1, n - 1))
            Array(YamlValue): no_seq = []
            Array(String): no_keys = []
            Array(YamlValue): no_vals = []
            return YamlValue(YAML_STRING, false, 0.0, body, no_seq, no_keys, no_vals, "")
        false => ()
    match n >= 2 and s.byte_at(0) == 39 and s.byte_at(n - 1) == 39
        true =>
            # Single-quoted: no backslash escapes at all, '' is a literal
            # single quote — YAML's own rule, not a subset simplification.
            String: body = core.strings.replace(s.substring(1, n - 1), "''", "'")
            Array(YamlValue): no_seq = []
            Array(String): no_keys = []
            Array(YamlValue): no_vals = []
            return YamlValue(YAML_STRING, false, 0.0, body, no_seq, no_keys, no_vals, "")
        false => ()
    match n == 0 or s == "~" or s == "null" or s == "Null" or s == "NULL"
        true => return make_null()
        false => ()
    match s == "true"
        true => return make_bool(true)
        false => ()
    match s == "false"
        true => return make_bool(false)
        false => ()
    # A number keeps its text (num_text), built inline here where `s` is
    # owned. YAML's own spellings of infinity and NaN, which the codec
    # writes, are numbers; strtod's `inf`/`nan` are not (starts_numeric).
    Float: zero = 0.0
    match s == ".inf" or s == ".Inf" or s == ".INF" or s == "+.inf" or s == "+.Inf" or s == "+.INF"
        true =>
            Array(YamlValue): no_seq = []
            Array(String): no_keys = []
            Array(YamlValue): no_vals = []
            return YamlValue(YAML_NUMBER, false, 1.0 / zero, "", no_seq, no_keys, no_vals, s)
        false => ()
    match s == "-.inf" or s == "-.Inf" or s == "-.INF"
        true =>
            Array(YamlValue): no_seq = []
            Array(String): no_keys = []
            Array(YamlValue): no_vals = []
            return YamlValue(YAML_NUMBER, false, -1.0 / zero, "", no_seq, no_keys, no_vals, s)
        false => ()
    match s == ".nan" or s == ".NaN" or s == ".NAN"
        true =>
            Array(YamlValue): no_seq = []
            Array(String): no_keys = []
            Array(YamlValue): no_vals = []
            return YamlValue(YAML_NUMBER, false, zero / zero, "", no_seq, no_keys, no_vals, s)
        false => ()
    match starts_numeric(s)
        true =>
            match s as Float
                Ok(v: Float) =>
                    Array(YamlValue): no_seq = []
                    Array(String): no_keys = []
                    Array(YamlValue): no_vals = []
                    return YamlValue(YAML_NUMBER, false, v, "", no_seq, no_keys, no_vals, s)
                Err(bad: String) => ()
        false => ()
    Array(YamlValue): no_seq = []
    Array(String): no_keys = []
    Array(YamlValue): no_vals = []
    return YamlValue(YAML_STRING, false, 0.0, s, no_seq, no_keys, no_vals, "")

# Finds the byte offset of the `: ` (or a trailing bare `:`) that separates
# a mapping key from its value, ignoring any colon inside a quoted value.
# The key itself is assumed unquoted (this subset does not support quoted
# mapping keys — see this module's header comment).
fn find_key_colon(s: String) -> Option(Int)
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => return None
            false => ()
        Int: b = s.byte_at(i)
        match b == 58 and (i + 1 == n or s.byte_at(i + 1) == 32)
            true => return Some(i)
            false => ()
        i = i + 1

fn looks_like_mapping_entry(s: String) -> Bool
    match find_key_colon(s)
        Some(p: Int) => return true
        None => return false

# ── Position-carrying parse results (mirrors core.json's ValueAt/StrAt) ────
# `next_i` indexes into the SAME preprocessed (lines, indents, line_nums)
# arrays threaded through every function below.

type YamlAt(ok: Bool, value: YamlValue, next_i: Int, err_msg: String, err_line: Int)
type MapEntryAt(ok: Bool, key: String, value: YamlValue, next_i: Int, err_msg: String, err_line: Int)

fn yaml_err(msg: String, ln: Int) -> YamlAt
    return YamlAt(false, make_null(), 0, msg, ln)

fn entry_err(msg: String, ln: Int) -> MapEntryAt
    return MapEntryAt(false, "", make_null(), 0, msg, ln)

# Parses ONE `key: value` (or `key:` with the value on subsequent deeper-
# indented lines) entry. `i` is the index whose line supplies `line_text`
# (the dash-stripped remainder for a compact sequence-item mapping, or the
# raw line itself for an ordinary mapping entry) — nested content, if any,
# always starts physically at `i + 1`.
fn parse_mapping_entry(lines: Array(String), indents: Array(Int), line_nums: Array(Int), i: Int, blk_indent: Int, line_text: String) -> MapEntryAt
    match find_key_colon(line_text)
        None => return entry_err("expected 'key: value' or 'key:', found: " + line_text, line_nums.get(i))
        Some(c: Int) =>
            String: key = core.strings.trim(line_text.substring(0, c))
            match key == ""
                true => return entry_err("empty mapping key", line_nums.get(i))
                false => ()
            String: rest = core.strings.trim(line_text.substring(c + 1, line_text.len()))
            match rest == ""
                true =>
                    YamlAt: nested = parse_block(lines, indents, line_nums, i + 1, blk_indent + 1)
                    match nested.ok
                        false => return entry_err(nested.err_msg, nested.err_line)
                        true => return MapEntryAt(true, key, nested.value, nested.next_i, "", 0)
                false =>
                    return MapEntryAt(true, key, parse_scalar(rest), i + 1, "", 0)

# Continues a mapping whose first (key, value) pair is already parsed —
# shared by parse_mapping (an ordinary mapping block) and parse_sequence
# (a compact "- key: value" sequence-item mapping), so the same
# accumulate-entries-at-this-indent loop backs both.
fn parse_mapping_from(lines: Array(String), indents: Array(Int), line_nums: Array(Int), first_key: String, first_value: YamlValue, start_i: Int, blk_indent: Int) -> YamlAt
    Array(String): keys = [first_key]
    Array(YamlValue): vals = [first_value]
    Int: cur = start_i
    loop
        match cur >= lines.len() or indents.get(cur) != blk_indent
            true => break
            false => ()
        String: line = lines.get(cur)
        match line == "-" or core.strings.starts_with(line, "- ")
            true => break
            false => ()
        match looks_like_mapping_entry(line)
            false => break
            true => ()
        MapEntryAt: entry = parse_mapping_entry(lines, indents, line_nums, cur, blk_indent, line)
        match entry.ok
            false => return yaml_err(entry.err_msg, entry.err_line)
            true => ()
        keys.append(entry.key)
        vals.append(entry.value)
        cur = entry.next_i
    Array(YamlValue): no_seq = []
    return YamlAt(true, YamlValue(YAML_MAPPING, false, 0.0, "", no_seq, keys, vals, ""), cur, "", 0)

fn parse_mapping(lines: Array(String), indents: Array(Int), line_nums: Array(Int), i: Int, blk_indent: Int) -> YamlAt
    MapEntryAt: first = parse_mapping_entry(lines, indents, line_nums, i, blk_indent, lines.get(i))
    match first.ok
        false => return yaml_err(first.err_msg, first.err_line)
        true => return parse_mapping_from(lines, indents, line_nums, first.key, first.value, first.next_i, blk_indent)

fn parse_sequence(lines: Array(String), indents: Array(Int), line_nums: Array(Int), i: Int, blk_indent: Int) -> YamlAt
    Array(YamlValue): items = []
    Int: cur = i
    loop
        match cur >= lines.len() or indents.get(cur) != blk_indent
            true => break
            false => ()
        String: line = lines.get(cur)
        match line == "-" or core.strings.starts_with(line, "- ")
            false => break
            true => ()
        String: remainder = ""
        match line == "-"
            true => ()
            false =>
                remainder = core.strings.trim(line.substring(2, line.len()))
        Int: content_indent = blk_indent + 2
        match remainder == ""
            true =>
                YamlAt: nested = parse_block(lines, indents, line_nums, cur + 1, blk_indent + 1)
                match nested.ok
                    false => return nested
                    true => ()
                items.append(nested.value)
                cur = nested.next_i
            false =>
                match looks_like_mapping_entry(remainder)
                    true =>
                        MapEntryAt: first = parse_mapping_entry(lines, indents, line_nums, cur, content_indent, remainder)
                        match first.ok
                            false => return yaml_err(first.err_msg, first.err_line)
                            true => ()
                        YamlAt: mp = parse_mapping_from(lines, indents, line_nums, first.key, first.value, first.next_i, content_indent)
                        match mp.ok
                            false => return mp
                            true => ()
                        items.append(mp.value)
                        cur = mp.next_i
                    false =>
                        items.append(parse_scalar(remainder))
                        cur = cur + 1
    Array(String): no_keys = []
    Array(YamlValue): no_vals = []
    return YamlAt(true, YamlValue(YAML_SEQUENCE, false, 0.0, "", items, no_keys, no_vals, ""), cur, "", 0)

# Dispatches to parse_sequence/parse_mapping based on the line at `i`, or
# resolves to null if there's nothing at `min_indent` or deeper — `key:`
# with no inline value AND nothing nested under it is YAML's null, same as
# `key:` immediately followed by an inline empty scalar (parse_scalar("")
# also resolves to null) — both spellings of "nothing here" should agree.
fn parse_block(lines: Array(String), indents: Array(Int), line_nums: Array(Int), i: Int, min_indent: Int) -> YamlAt
    match i >= lines.len() or indents.get(i) < min_indent
        true => return YamlAt(true, make_null(), i, "", 0)
        false => ()
    Int: blk_indent = indents.get(i)
    String: line = lines.get(i)
    match line == "-" or core.strings.starts_with(line, "- ")
        true => return parse_sequence(lines, indents, line_nums, i, blk_indent)
        false => return parse_mapping(lines, indents, line_nums, i, blk_indent)

public fn parse(text: String) -> Result(YamlValue)
    PreprocessResult: pp = preprocess(text)
    match pp.ok
        false => return Err(YamlError(pp.err_msg, pp.err_line))
        true => ()
    match pp.lines.len() == 0
        true => return Err(YamlError("empty document", 0))
        false => ()
    YamlAt: r = parse_block(pp.lines, pp.indents, pp.line_nums, 0, 0)
    match r.ok
        false => return Err(YamlError(r.err_msg, r.err_line))
        true =>
            match r.next_i == pp.lines.len()
                true  => return Ok(r.value)
                false => return Err(YamlError("unexpected indentation at top level", pp.line_nums.get(r.next_i)))
