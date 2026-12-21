# core.regex — Thompson-NFA (Pike's VM) regular expressions, written in Leonardo.
#
# Deliberately NOT a backtracking engine: this compiles a pattern to a
# small bytecode (CHAR/ANY/CLASS/JMP/SPLIT/SAVE/MATCH/ASSERT_START/
# ASSERT_END) and simulates every live NFA thread in lockstep, one input
# byte at a time (Russ Cox's "Regular Expression Matching: the Virtual
# Machine Approach" / Rob Pike's original technique — the same family
# RE2 and Go's regexp package use). This guarantees O(pattern × input)
# time — no backreferences, no lookaround, but also NO ReDoS: a
# pathological pattern can never blow up, which matters more for a
# distributed-systems language than PCRE-compatibility does.
#
# Supported syntax: literals, `.`, character classes `[abc]`/`[^abc]`/
# ranges, shorthand classes `\d \D \w \W \s \S`, anchors `^ $`,
# quantifiers `* + ? {n} {n,} {n,m}` (greedy only), alternation `|`,
# groups `(...)` / `(?:...)` / `(?<name>...)`, an optional verbose mode
# (whitespace/`#`-comments ignored outside character classes and
# escapes) and an optional case-insensitive flag. NOT supported, by
# design: backreferences, lookahead/lookbehind, lazy quantifiers (the
# last one is a cheap follow-up — see sift_up-style Split ordering below
# — just out of scope for v1).
#
# Differential-tested against Python's `re` (476 assertions across 107
# patterns/inputs, ASCII mode — see t_regex_diff.leo): 471/476 exact
# matches, including every is_match/find span/find_all span/count. The
# only divergence, shared with RE2/Go's regexp and NOT a bug here: a
# capturing group nested inside a repetition whose body can match empty
# (`(a?)*b`, `(a|)+b`, `(a*)*`) captures the LAST NON-EMPTY iteration's
# text, not backtracking engines' trailing empty-string iteration.
# Pike's VM's core invariant — at most one live thread per bytecode
# address per input position, the exact thing that gives it O(n×m) time
# and ReDoS immunity — prunes the lower-priority "one more empty loop"
# thread once a higher-priority thread has already claimed that address.
# Reproducing PCRE's capture semantics here would mean giving up that
# invariant, i.e. giving up the whole reason this architecture was
# chosen over backtracking — treated as an accepted boundary, not a
# defect to chase.
#
# Internals use the same "flatten a tree into parallel Array(Int)
# columns" idiom as core.datatype.Trie/Graph: the parsed AST is
# `ast_kind`/`ast_a`/`ast_b`/`ast_c` (node index = array index), and the
# compiled bytecode is `code_op`/`code_a`/`code_b` — no tagged unions
# needed since Leonardo doesn't have them beyond Option/Result.
#
# Unanchored search (find/find_all/replace_all/split) is a single Pike-VM
# pass: exec_at() injects a fresh, lowest-priority start thread at every
# input position as it goes, instead of re-running the whole VM once per
# candidate start position — RE2's own technique. O(n × m), not O(n² × m).
# Priority order (an earlier-started thread is always earlier in the
# thread list than a later-started one, by construction) gives
# leftmost-first semantics for free, with no explicit start-position
# bookkeeping. find_all/replace_all/split still loop exec_at() once per
# match found (unavoidable — each match needs its own scan onward from
# the previous match's end), so they're O(matches × n × m).
#
# UTF-8 byte-safety: `.` and any character class that structurally covers
# the *entire* non-ASCII byte range (`\D \W \S`, `[^a]`, `[^0-9]`, …) are
# compiled into a small multi-byte subgraph (see `emit_utf8_atom`) so a
# match/group boundary can never fall inside a multi-byte UTF-8 sequence —
# `.` on "café" finds 4 matches, not 5, and the 4th is the whole 2-byte
# `é`, not half of it. This is a correctness floor, not Unicode class
# support: a class that does NOT structurally cover 0x80-0xFF (`[a-z]`,
# an explicit `[^\x80-\xFF]`) is left as plain byte matching — it was
# never going to match a lead byte anyway, or raw-byte semantics were the
# point. No `\p{L}`-style Unicode classes, by design.
module core.regex

import core.bytes
import core.strings

# Raised by `Regex.scan(input, callback)` — a compiler special form, not a
# method declared below — when the pattern matches but a capture group the
# callback lambda expects is either absent (a non-participating optional
# group) or doesn't parse as that parameter's declared type (Int/Float).
# Never raised for "no match" — that's a normal `None`, not a programmer
# error; this is specifically the pattern/lambda-shape mismatch case.
exception ScanMismatch

# ── AST node kinds ──────────────────────────────────────────────────
# 0 LIT (a=byte)  1 ANY  2 CLASS (a=class idx)  3 CONCAT (a,b=children)
# 4 ALT (a,b=children)  5 STAR (a=child)  6 PLUS (a=child)
# 7 QUEST (a=child)  8 REPEAT (a=child,b=min,c=max;-1=unbounded)
# 9 GROUP (a=child,b=group id;-1=non-capturing)
# 10 ASSERT_START  11 ASSERT_END  12 EMPTY

# ── Bytecode opcodes ─────────────────────────────────────────────────
# 0 CHAR (a=byte)  1 ANY  2 CLASS (a=class idx)  3 JMP (a=target)
# 4 SPLIT (a=target1,b=target2; target1 tried first — greedy priority)
# 5 SAVE (a=slot)  6 MATCH  7 ASSERT_START  8 ASSERT_END

public interface RegexError
    String: message
    Int:    pos

    public sync fn describe() -> String
        return message + " at position " + (pos as String)

interface Compiler
    String: pattern
    Int:    pos
    Array(Int):    ast_kind
    Array(Int):    ast_a
    Array(Int):    ast_b
    Array(Int):    ast_c
    Array(Int):    code_op
    Array(Int):    code_a
    Array(Int):    code_b
    Array(Array(Int)): class_lo
    Array(Array(Int)): class_hi
    Array(Bool):   class_negated
    Array(String): group_names
    Bool:   has_error
    String: error_msg
    Int:    error_pos
    Bool:   has_first_byte
    Int:    first_byte
    Bool:   has_first_class
    Int:    first_class_idx
    Bool:       is_literal
    Array(Byte): literal_buf
    Int:        literal_len

    # ── lexical helpers ──────────────────────────────────────────────

    sync fn peek() -> Int
        match pos >= pattern.len()
            true  => return 0 - 1
            false => return pattern.byte_at(pos)

    sync fn peek_ahead1() -> Int
        match pos + 1 >= pattern.len()
            true  => return 0 - 1
            false => return pattern.byte_at(pos + 1)

    sync fn is_shorthand_class_char(c: Int) -> Bool
        match c == 100 or c == 68 or c == 119 or c == 87 or c == 115 or c == 83
            true  => return true
            false => return false

    sync fn is_digit_char(c: Int) -> Bool
        return c >= 48 and c <= 57

    # ── AST node table ───────────────────────────────────────────────

    sync fn new_node(kind: Int, a: Int, b: Int, c: Int) -> Int
        ast_kind.append(kind)
        ast_a.append(a)
        ast_b.append(b)
        ast_c.append(c)
        return ast_kind.len() - 1

    sync fn add_class(los: Array(Int), his: Array(Int), negated: Bool) -> Int
        class_lo.append(los)
        class_hi.append(his)
        class_negated.append(negated)
        return class_lo.len() - 1

    sync fn register_shorthand_class(c: Int) -> Int
        match c == 100
            true  => return add_class([48], [57], false)
            false => ()
        match c == 68
            true  => return add_class([0, 58], [47, 255], false)
            false => ()
        match c == 119
            true  => return add_class([48, 65, 95, 97], [57, 90, 95, 122], false)
            false => ()
        match c == 87
            true  => return add_class([0, 58, 91, 96, 123], [47, 64, 94, 96, 255], false)
            false => ()
        match c == 115
            true  => return add_class([9, 32], [13, 32], false)
            false => ()
        return add_class([0, 14, 33], [8, 31, 255], false)

    # ── recursive-descent parser (directly emits AST nodes) ─────────

    sync fn parse_alt() -> Int
        Int: left = parse_concat()
        loop
            match peek() == 124
                true =>
                    pos = pos + 1
                    Int: right = parse_concat()
                    left = new_node(4, left, right, 0)
                false => break
        return left

    sync fn at_concat_end() -> Bool
        Int: c = peek()
        return c == (0 - 1) or c == 124 or c == 41

    sync fn parse_concat() -> Int
        match at_concat_end()
            true => return new_node(12, 0, 0, 0)
            false => ()
        Int: left = parse_repeat()
        loop
            match at_concat_end()
                true  => break
                false =>
                    Int: right = parse_repeat()
                    left = new_node(3, left, right, 0)
        return left

    sync fn parse_int_opt() -> Option(Int)
        Int: spos = pos
        Int: val = 0
        Bool: any_digit = false
        loop
            Int: c = peek()
            match is_digit_char(c)
                true =>
                    val = val * 10 + (c - 48)
                    any_digit = true
                    pos = pos + 1
                false => break
        match any_digit
            true  => return Some(val)
            false =>
                pos = spos
                return None

    sync fn try_parse_repeat_braces(child: Int) -> Option(Int)
        Int: save_pos = pos
        pos = pos + 1
        Option(Int): min_opt = parse_int_opt()
        match min_opt
            None =>
                pos = save_pos
                return None
            Some(min_val: Int) =>
                match peek() == 44
                    true =>
                        pos = pos + 1
                        Option(Int): max_opt = parse_int_opt()
                        match peek() == 125
                            true =>
                                pos = pos + 1
                                Int: max_val = max_opt otherwise (0 - 1)
                                return Some(new_node(8, child, min_val, max_val))
                            false =>
                                pos = save_pos
                                return None
                    false =>
                        match peek() == 125
                            true =>
                                pos = pos + 1
                                return Some(new_node(8, child, min_val, min_val))
                            false =>
                                pos = save_pos
                                return None

    sync fn parse_repeat() -> Int
        Int: node = parse_atom()
        loop
            Int: c = peek()
            match c == 42
                true =>
                    pos = pos + 1
                    node = new_node(5, node, 0, 0)
                false =>
                    match c == 43
                        true =>
                            pos = pos + 1
                            node = new_node(6, node, 0, 0)
                        false =>
                            match c == 63
                                true =>
                                    pos = pos + 1
                                    node = new_node(7, node, 0, 0)
                                false =>
                                    match c == 123
                                        true =>
                                            match try_parse_repeat_braces(node)
                                                Some(new_idx: Int) =>
                                                    node = new_idx
                                                None => break
                                        false => break
        return node

    sync fn parse_class_atom() -> Int
        pos = pos + 1
        Bool: negated = false
        match peek() == 94
            true =>
                negated = true
                pos = pos + 1
            false => ()
        Array(Int): los = []
        Array(Int): his = []
        loop
            Int: c = peek()
            match c == (0 - 1)
                true =>
                    has_error = true
                    error_msg = "unterminated character class"
                    error_pos = pos
                    break
                false =>
                    match c == 93
                        true =>
                            pos = pos + 1
                            break
                        false =>
                            match c == 92
                                true =>
                                    pos = pos + 1
                                    Int: ec = peek()
                                    match is_shorthand_class_char(ec)
                                        true =>
                                            pos = pos + 1
                                            Int: sub_idx = register_shorthand_class(ec)
                                            Array(Int): sub_lo = class_lo.get(sub_idx)
                                            Array(Int): sub_hi = class_hi.get(sub_idx)
                                            Int: si = 0
                                            Int: sn = sub_lo.len()
                                            loop
                                                match si >= sn
                                                    true => break
                                                    false =>
                                                        los.append(sub_lo.get(si))
                                                        his.append(sub_hi.get(si))
                                                        si = si + 1
                                        false =>
                                            pos = pos + 1
                                            los.append(ec)
                                            his.append(ec)
                                false =>
                                    pos = pos + 1
                                    Bool: is_range = peek() == 45 and peek_ahead1() != 93 and peek_ahead1() != (0 - 1)
                                    match is_range
                                        true =>
                                            pos = pos + 1
                                            Int: hi_c = peek()
                                            pos = pos + 1
                                            los.append(c)
                                            his.append(hi_c)
                                        false =>
                                            los.append(c)
                                            his.append(c)
        Int: idx = add_class(los, his, negated)
        return new_node(2, idx, 0, 0)

    sync fn parse_group() -> Int
        pos = pos + 1
        Bool: capturing = true
        String: name = ""
        match peek() == 63
            true =>
                pos = pos + 1
                match peek() == 58
                    true =>
                        pos = pos + 1
                        capturing = false
                    false =>
                        match peek() == 60
                            true =>
                                pos = pos + 1
                                Int: name_start = pos
                                loop
                                    match peek() == 62 or peek() == (0 - 1)
                                        true => break
                                        false =>
                                            pos = pos + 1
                                name = pattern.substring(name_start, pos)
                                match peek() == 62
                                    true  =>
                                        pos = pos + 1
                                    false =>
                                        has_error = true
                                        error_msg = "unterminated group name"
                                        error_pos = pos
                            false =>
                                has_error = true
                                error_msg = "unsupported group syntax after (?"
                                error_pos = pos
            false => ()
        Int: gid = 0 - 1
        match capturing
            true =>
                gid = group_names.len()
                group_names.append(name)
            false => ()
        Int: inner = parse_alt()
        match peek() == 41
            true  =>
                pos = pos + 1
            false =>
                has_error = true
                error_msg = "unterminated group, expected )"
                error_pos = pos
        return new_node(9, inner, gid, 0)

    sync fn parse_escape_atom() -> Int
        pos = pos + 1
        Int: c = peek()
        match c == (0 - 1)
            true =>
                has_error = true
                error_msg = "dangling backslash at end of pattern"
                error_pos = pos
                return new_node(12, 0, 0, 0)
            false => ()
        match is_shorthand_class_char(c)
            true =>
                pos = pos + 1
                Int: idx = register_shorthand_class(c)
                return new_node(2, idx, 0, 0)
            false =>
                pos = pos + 1
                return new_node(0, c, 0, 0)

    sync fn parse_atom() -> Int
        Int: c = peek()
        match c == (0 - 1)
            true =>
                has_error = true
                error_msg = "unexpected end of pattern"
                error_pos = pos
                return new_node(12, 0, 0, 0)
            false => ()
        match c == 40
            true => return parse_group()
            false => ()
        match c == 91
            true => return parse_class_atom()
            false => ()
        match c == 46
            true =>
                pos = pos + 1
                return new_node(1, 0, 0, 0)
            false => ()
        match c == 94
            true =>
                pos = pos + 1
                return new_node(10, 0, 0, 0)
            false => ()
        match c == 36
            true =>
                pos = pos + 1
                return new_node(11, 0, 0, 0)
            false => ()
        match c == 92
            true => return parse_escape_atom()
            false => ()
        pos = pos + 1
        return new_node(0, c, 0, 0)

    # ── AST -> bytecode compiler (backpatched jumps) ────────────────

    sync fn emit(op: Int, a: Int, b: Int) -> Int
        code_op.append(op)
        code_a.append(a)
        code_b.append(b)
        return code_op.len() - 1

    sync fn here() -> Int
        return code_op.len()

    sync fn patch_a(idx: Int, val: Int) -> ()
        code_a.set(idx, val)
        return ()

    sync fn patch_b(idx: Int, val: Int) -> ()
        code_b.set(idx, val)
        return ()

    sync fn emit_repeat(child: Int, min_n: Int, max_n: Int) -> ()
        Int: i = 0
        loop
            match i >= min_n
                true => break
                false =>
                    emit_node(child)
                    i = i + 1
        match max_n == (0 - 1)
            true =>
                Int: l1 = here()
                Int: split_idx = emit(4, 0, 0)
                Int: l2 = here()
                emit_node(child)
                emit(3, l1, 0)
                Int: l3 = here()
                patch_a(split_idx, l2)
                patch_b(split_idx, l3)
            false =>
                Int: extra = max_n - min_n
                Array(Int): split_indices = []
                Int: j = 0
                loop
                    match j >= extra
                        true => break
                        false =>
                            Int: split_idx = emit(4, 0, 0)
                            Int: l1 = here()
                            patch_a(split_idx, l1)
                            split_indices.append(split_idx)
                            emit_node(child)
                            j = j + 1
                Int: lend = here()
                Int: k = 0
                Int: kn = split_indices.len()
                loop
                    match k >= kn
                        true => break
                        false =>
                            patch_b(split_indices.get(k), lend)
                            k = k + 1
        return ()

    # ── UTF-8 byte-safety for `.` and codepoint-covering classes ──────
    #
    # exec_at's Pike-VM loop steps every live thread by exactly ONE byte
    # per round, in lockstep, using a single shared `input_pos` — that
    # invariant is what makes the O(n×m) unanchored search above possible
    # at all, so it can't vary per-thread. A dot or class that "should"
    # consume 2-4 bytes therefore can't do it by advancing input_pos
    # further at match time (RE2 hits this same wall). Instead, the
    # multi-byte consumption is compiled in, RE2-style: `.`/a qualifying
    # class becomes a small subgraph of chained ONE-byte CLASS
    # instructions (lead byte, then N mandatory continuation bytes), so a
    # SAVE/MATCH boundary can only ever land on a genuine UTF-8 codepoint
    # boundary — the VM loop itself never changes.
    #
    # `class_covers_full_non_ascii` decides whether a user class is
    # "complement of some ASCII set" (e.g. `\D \W \S`, `[^a]`, `[^0-9]`)
    # by testing membership for literally every byte 0x80-0xFF: patterns
    # like this, by construction, always include the *entire* multi-byte
    # UTF-8 space, so treating a matched lead byte as "the whole
    # codepoint matched" is unambiguous — never a partial/guessed
    # interpretation. A class that does NOT cover that full range (e.g.
    # `[a-z]`, or an explicit `[^\x80-\xFF]`) is left as plain byte
    # matching: it was never going to match a lead byte anyway, or the
    # pattern author explicitly wants raw-byte semantics — no attempt at
    # `\p{L}`-style Unicode class support here, by design (see module
    # header).

    sync fn class_covers_byte_raw(idx: Int, b: Int) -> Bool
        Array(Int): los = class_lo.get(idx)
        Array(Int): his = class_hi.get(idx)
        Bool: neg = class_negated.get(idx)
        Bool: found = false
        Int: i = 0
        Int: n = los.len()
        loop
            match i >= n
                true => break
                false =>
                    match b >= los.get(i) and b <= his.get(i)
                        true  =>
                            found = true
                        false => ()
                    i = i + 1
        match neg
            true  => return not found
            false => return found

    sync fn class_covers_full_non_ascii(idx: Int) -> Bool
        Int: b = 128
        loop
            match b > 255
                true => return true
                false =>
                    match class_covers_byte_raw(idx, b)
                        true  => ()
                        false => return false
                    b = b + 1

    # Not memoized (each `.`/covering-class occurrence registers its own
    # copy) — a per-pattern-occurrence cache via a lazily-set Int field
    # (`match idx == -1 => idx = add_class(...)`) tripped a real compiler
    # bug: when two *different* such match-guarded getters are compiled
    # in the same interface, the second one called returns the first
    # one's stored index instead of its own (see docs/status.md). A few
    # extra class-table rows per `.` occurrence in the pattern TEXT is
    # negligible — bounded by pattern length, not input length — so
    # skipping the cache entirely is the simpler and correct choice here.
    sync fn get_utf8_ascii_class() -> Int
        return add_class([0], [127], false)

    sync fn get_utf8_lead2_class() -> Int
        return add_class([194], [223], false)

    sync fn get_utf8_lead3_class() -> Int
        return add_class([224], [239], false)

    sync fn get_utf8_lead4_class() -> Int
        return add_class([240], [244], false)

    sync fn get_utf8_cont_class() -> Int
        return add_class([128], [191], false)

    # 0x80-0xC1 (stray continuation byte / overlong lead) plus 0xF5-0xFF
    # (past the valid Unicode range) — never a legal UTF-8 lead byte.
    # Matched as a defensive single-byte fallback so malformed input can
    # never wedge the VM; well-formed input never reaches this branch.
    sync fn get_utf8_invalid_class() -> Int
        return add_class([128, 245], [193, 255], false)

    # Emits a 5-way priority chain (4-byte / 3-byte / 2-byte / ASCII /
    # invalid-fallback) as nested SPLITs, exactly like `(a|b|c|...)`
    # alternation compiles elsewhere in this file. The branches are
    # mutually exclusive by construction (every byte value 0x00-0xFF
    # belongs to exactly one of the five ranges), so despite all five
    # being forked during epsilon closure, at most one ever survives the
    # next byte-consumption step — no double-interpretation of the same
    # input bytes. `ascii_op`/`ascii_a` is the single instruction used
    # for the "1-byte, must be < 0x80" leaf — plain ANY-over-ASCII for
    # `.` (op 1), or the original CLASS test for a qualifying class (op
    # 2, a = idx) so e.g. `\D` still correctly rejects ASCII digits.
    sync fn emit_utf8_atom(ascii_op: Int, ascii_a: Int) -> ()
        Int: cont_idx = get_utf8_cont_class()

        Int: sp4 = emit(4, 0, 0)
        Int: l4 = here()
        emit(2, get_utf8_lead4_class(), 0)
        emit(2, cont_idx, 0)
        emit(2, cont_idx, 0)
        emit(2, cont_idx, 0)
        Int: jmp4 = emit(3, 0, 0)
        Int: after4 = here()
        patch_a(sp4, l4)
        patch_b(sp4, after4)

        Int: sp3 = emit(4, 0, 0)
        Int: l3 = here()
        emit(2, get_utf8_lead3_class(), 0)
        emit(2, cont_idx, 0)
        emit(2, cont_idx, 0)
        Int: jmp3 = emit(3, 0, 0)
        Int: after3 = here()
        patch_a(sp3, l3)
        patch_b(sp3, after3)

        Int: sp2 = emit(4, 0, 0)
        Int: l2 = here()
        emit(2, get_utf8_lead2_class(), 0)
        emit(2, cont_idx, 0)
        Int: jmp2 = emit(3, 0, 0)
        Int: after2 = here()
        patch_a(sp2, l2)
        patch_b(sp2, after2)

        Int: sp1 = emit(4, 0, 0)
        Int: l1 = here()
        emit(ascii_op, ascii_a, 0)
        Int: jmp1 = emit(3, 0, 0)
        Int: after1 = here()
        patch_a(sp1, l1)
        patch_b(sp1, after1)

        emit(2, get_utf8_invalid_class(), 0)
        Int: lend = here()

        patch_a(jmp4, lend)
        patch_a(jmp3, lend)
        patch_a(jmp2, lend)
        patch_a(jmp1, lend)
        return ()

    sync fn emit_node(node_idx: Int) -> ()
        Int: kind = ast_kind.get(node_idx)
        Int: a = ast_a.get(node_idx)
        Int: b = ast_b.get(node_idx)
        Int: c = ast_c.get(node_idx)
        match kind == 0
            true =>
                emit(0, a, 0)
                return ()
            false => ()
        match kind == 1
            true =>
                Int: ascii_idx = get_utf8_ascii_class()
                emit_utf8_atom(2, ascii_idx)
                return ()
            false => ()
        match kind == 2
            true =>
                match class_covers_full_non_ascii(a)
                    true  => emit_utf8_atom(2, a)
                    false => emit(2, a, 0)
                return ()
            false => ()
        match kind == 3
            true =>
                emit_node(a)
                emit_node(b)
                return ()
            false => ()
        match kind == 4
            true =>
                Int: split_idx = emit(4, 0, 0)
                Int: l1 = here()
                emit_node(a)
                Int: jmp_idx = emit(3, 0, 0)
                Int: l2 = here()
                emit_node(b)
                Int: lend = here()
                patch_a(split_idx, l1)
                patch_b(split_idx, l2)
                patch_a(jmp_idx, lend)
                return ()
            false => ()
        match kind == 5
            true =>
                Int: l1 = here()
                Int: split_idx = emit(4, 0, 0)
                Int: l2 = here()
                emit_node(a)
                emit(3, l1, 0)
                Int: l3 = here()
                patch_a(split_idx, l2)
                patch_b(split_idx, l3)
                return ()
            false => ()
        match kind == 6
            true =>
                Int: l1 = here()
                emit_node(a)
                Int: split_idx = emit(4, 0, 0)
                Int: l3 = here()
                patch_a(split_idx, l1)
                patch_b(split_idx, l3)
                return ()
            false => ()
        match kind == 7
            true =>
                Int: split_idx = emit(4, 0, 0)
                Int: l1 = here()
                emit_node(a)
                Int: l2 = here()
                patch_a(split_idx, l1)
                patch_b(split_idx, l2)
                return ()
            false => ()
        match kind == 8
            true =>
                emit_repeat(a, b, c)
                return ()
            false => ()
        match kind == 9
            true =>
                match b >= 0
                    true =>
                        emit(5, 2 * b, 0)
                        emit_node(a)
                        emit(5, 2 * b + 1, 0)
                    false =>
                        emit_node(a)
                return ()
            false => ()
        match kind == 10
            true =>
                emit(7, 0, 0)
                return ()
            false => ()
        match kind == 11
            true =>
                emit(8, 0, 0)
                return ()
            false => ()
        return ()

    sync fn compile_pattern() -> ()
        Int: root = parse_alt()
        match peek() == (0 - 1)
            true => ()
            false =>
                match has_error
                    true  => ()
                    false =>
                        has_error = true
                        error_msg = "unexpected character (unmatched closing paren?)"
                        error_pos = pos
        match has_error
            true => return ()
            false => ()
        Int: wrapped = new_node(9, root, 0, 0)
        emit_node(wrapped)
        emit(6, 0, 0)
        compute_first_byte()
        compute_literal()
        return ()

    # A cheap RE2-style literal-prefix prefilter: if the pattern's very
    # first byte-consuming instruction is a plain CHAR (walking past the
    # outer group's SAVE and any leading `^` ASSERT_START — both zero-
    # width, neither gates on a byte value), every position whose byte
    # differs from it can never start a match, so exec_at's unanchored
    # scan can skip injecting a thread there entirely instead of paying
    # for a doomed epsilon-closure attempt. Anything else at that
    # position (SPLIT from `a?`/`a*`/alternation, ANY, CLASS, JMP from an
    # optional leading construct) means no single required byte exists —
    # `has_first_byte` stays false and exec_at injects unconditionally,
    # exactly as before this optimization existed. Both fields are set
    # unconditionally (never inside a `match` arm) — seeded to a
    # not-taken/is_char=false result by the loop falling through when
    # the walk stops at case a `CHAR` op, so `has_first_byte` alone
    # gates whether `first_byte` is ever read.
    sync fn compute_first_byte() -> ()
        Int: pc = 0
        Int: op = code_op.get(pc)
        loop
            match op == 5 or op == 7
                true =>
                    pc = pc + 1
                    op = code_op.get(pc)
                false => break
        has_first_byte = op == 0
        first_byte = code_a.get(pc)
        # CLASS is a strictly weaker but still useful second-tier prefilter
        # when the pattern doesn't start with a plain literal (e.g. `\d+`,
        # `[qxz]...`): still O(1) per position via the existing
        # `class_matches` machinery, and — unlike the CHAR case — already
        # correct under ignore_case for free, since `class_matches` folds
        # case itself. Mutually exclusive with has_first_byte by
        # construction (op can't be both 0 and 2), so exec_at only ever
        # applies one tier or the other.
        has_first_class = op == 2
        first_class_idx = code_a.get(pc)
        return ()

    # RE2-style whole-pattern literal detection: when the ENTIRE compiled
    # program is exactly `SAVE(0) CHAR* SAVE(1) MATCH` — no SPLIT/JMP/CLASS/
    # ANY/anchors, and no explicit capture groups (those would emit their
    # own SAVE pair in the middle of the run, which the walk below rejects
    # by construction) — the pattern is a plain substring like "fox" and
    # exec_search can skip the Pike-VM (and its per-position addthread
    # frame/copy_slots overhead) entirely in favor of a direct byte scan.
    # Independent of `ignore_case`: the opcode SHAPE is identical either
    # way (case-folding happens in the CHAR op's match test, not the
    # compiled bytecode), so this only decides whether the pattern COULD
    # use the fast path — exec_search itself gates on `not ignore_case`
    # too, since literal_find_at below doesn't fold case.
    # Populates `literal_buf` via `.append()` — the same in-place-mutation
    # convention `emit()` uses for `code_op`/`code_a`/`code_b` — rather than
    # building a local array and reassigning a field wholesale. A field
    # REASSIGNMENT (as opposed to append-only mutation) goes through
    # `leo_interface_field_adopt`/`_release`, which is correct for values
    # that stay within this instance but caused a real bug the first time
    # this fast path shipped: reassigning a String field here, then later
    # reading it back and passing it straight through as ANOTHER
    # interface's constructor argument, produced a value that started
    # aliasing unrelated later-allocated strings (`split()` on "," started
    # returning garbage) — `gen_constructor_call` detaches constructor
    # args unconditionally (deliberately, so sibling instances can share
    # one value; see its own doc comment), and detaching a value out from
    # under `c`'s own adopt-tracked alloc_list left it referencing memory
    # `c`'s own teardown could still reclaim. Append-only fields never
    # enter that adopt path at all, so they're unaffected — `build_result`
    # below turns this byte buffer into the actual `literal_text` String
    # as a fresh LOCAL right before constructing `Regex`, exactly like
    # `Match(source: s, ...)` passes its own local/parameter `s`, never a
    # field read back out.
    sync fn compute_literal() -> ()
        Int: pc = 0
        match code_op.get(pc) == 5 and code_a.get(pc) == 0
            true =>
                pc = pc + 1
            false =>
                is_literal = false
                return ()
        loop
            match code_op.get(pc) == 0
                true =>
                    literal_buf.append(code_a.get(pc) as Byte)
                    pc = pc + 1
                false => break
        match code_op.get(pc) == 5 and code_a.get(pc) == 1
            true =>
                pc = pc + 1
            false =>
                is_literal = false
                return ()
        match code_op.get(pc) == 6 and pc + 1 == code_op.len()
            true => ()
            false =>
                is_literal = false
                return ()
        match literal_buf.len() == 0
            true =>
                is_literal = false
                return ()
            false => ()
        is_literal = true
        literal_len = literal_buf.len()
        return ()

    sync fn build_result(ignore_case: Bool) -> Result(Regex)
        match has_error
            true  => return Err(RegexError(message: error_msg, pos: error_pos))
            false => ()
        String: lit_text = core.bytes.to_string(literal_buf)
        return Ok(Regex(code_op: code_op, code_a: code_a, code_b: code_b, class_lo: class_lo, class_hi: class_hi, class_negated: class_negated, num_groups: group_names.len(), group_names: group_names, ignore_case: ignore_case, work_clist_pc: [], work_clist_slots: [], work_nlist_pc: [], work_nlist_slots: [], work_visited: [], cur_input_len: 0, has_first_byte: has_first_byte, first_byte: first_byte, has_first_class: has_first_class, first_class_idx: first_class_idx, is_literal: is_literal, literal_text: lit_text, literal_len: literal_len))

public interface Match
    String:        source
    Array(Int):    slots
    Array(String): group_names

    # Named `match_start`, not `start` — `x.start(...)` is unconditionally
    # parsed as the stream `.start` operator regardless of receiver type
    # (see parser.rs's postfix-expr handling), so a method literally named
    # `start` can be declared but never called via `.start()` syntax.
    public sync fn match_start() -> Int
        return slots.get(0)

    public sync fn end() -> Int
        return slots.get(1)

    public sync fn text() -> String
        return source.substring(slots.get(0), slots.get(1))

    public sync fn group(index: Int) -> Option(String)
        Int: n = slots.len() / 2
        match index < 0 or index >= n
            true => return None
            false => ()
        Int: s = slots.get(index * 2)
        Int: e = slots.get(index * 2 + 1)
        match s < 0 or e < 0
            true  => return None
            false => return Some(source.substring(s, e))

    public sync fn group_named(name: String) -> Option(String)
        Int: i = 0
        Int: n = group_names.len()
        loop
            match i >= n
                true => return None
                false =>
                    match group_names.get(i) == name
                        true  => return group(i)
                        false => ()
                    i = i + 1

public interface Regex
    Array(Int):    code_op
    Array(Int):    code_a
    Array(Int):    code_b
    Array(Array(Int)): class_lo
    Array(Array(Int)): class_hi
    Array(Bool):   class_negated
    Int:           num_groups
    Array(String): group_names
    Bool:          ignore_case
    Array(Int):    work_clist_pc
    Array(Array(Int)): work_clist_slots
    Array(Int):    work_nlist_pc
    Array(Array(Int)): work_nlist_slots
    Array(Bool):   work_visited
    Int:           cur_input_len
    Bool:          has_first_byte
    Int:           first_byte
    Bool:          has_first_class
    Int:           first_class_idx
    Bool:          is_literal
    String:        literal_text
    Int:           literal_len

    public sync fn is_match(s: String) -> Bool
        match find(s)
            Some(m: Match) => return true
            None => return false

    # Group names in capture order — "" for an unnamed `(...)` group,
    # the declared name for `(?<name>...)`. Lets a caller (net.rest's
    # regex-route dispatch is the first) enumerate every NAMED group a
    # `Match` carries without already knowing what to look for, which
    # `group_named(name)` alone can't do — it can only confirm a name
    # you already have, not list them. `group_names` itself is already
    # tracked at compile time (the Compiler builds it segment by
    # segment as `(?<name>...)` is parsed); this just exposes it, the
    # same private-field-plus-public-accessor shape every other field
    # on this interface already uses. Named `list_group_names`, not
    # `group_names` — that's already this interface's own FIELD name,
    # and a same-named method would shadow/recurse on it (same class
    # of hazard `match_start`'s own doc comment already documents for
    # the unrelated `start`/stream-operator collision).
    public sync fn list_group_names() -> Array(String)
        return group_names

    # exec_at now runs the full unanchored search itself in one O(n × m)
    # pass (see its own doc comment), so a single call already finds the
    # leftmost match from `spos` onward — no per-position retry loop
    # needed here anymore.
    public sync fn find(s: String) -> Option(Match)
        match exec_search(s, s.len(), 0)
            Some(slots: Array(Int)) => return Some(Match(source: s, slots: slots, group_names: group_names))
            None => return None

    # Each call still re-runs exec_at's O(n × m) pass from the resume
    # point, but that's now O(matches × n × m) overall instead of the old
    # O(n² × m) — and a `None` return means no match exists ANYWHERE from
    # `spos` onward (exec_at already searched the whole remainder), so it
    # ends the loop outright instead of retrying at spos+1.
    public sync fn find_all(s: String) -> Array(Match)
        Array(Match): results = []
        Int: n = s.len()
        Int: spos = 0
        loop
            match spos > n
                true => break
                false =>
                    match exec_search(s, n, spos)
                        Some(slots: Array(Int)) =>
                            results.append(Match(source: s, slots: slots, group_names: group_names))
                            Int: e = slots.get(1)
                            match e > spos
                                true  =>
                                    spos = e
                                false =>
                                    spos = spos + 1
                        None => break
        return results

    public sync fn replace_all(s: String, replacement: String) -> String
        Array(Byte): acc = []
        Int: n = s.len()
        Int: spos = 0
        Int: last_end = 0
        loop
            match spos > n
                true => break
                false =>
                    match exec_search(s, n, spos)
                        Some(slots: Array(Int)) =>
                            Int: mstart = slots.get(0)
                            Int: mend = slots.get(1)
                            Int: gi = last_end
                            loop
                                match gi >= mstart
                                    true => break
                                    false =>
                                        acc.append(s.byte_at(gi) as Byte)
                                        gi = gi + 1
                            String: expanded = expand_replacement(replacement, s, slots)
                            Int: ei = 0
                            Int: en = expanded.len()
                            loop
                                match ei >= en
                                    true => break
                                    false =>
                                        acc.append(expanded.byte_at(ei) as Byte)
                                        ei = ei + 1
                            last_end = mend
                            match mend > spos
                                true  =>
                                    spos = mend
                                false =>
                                    spos = spos + 1
                        None => break
        Int: ti = last_end
        loop
            match ti >= n
                true => break
                false =>
                    acc.append(s.byte_at(ti) as Byte)
                    ti = ti + 1
        return core.bytes.to_string(acc)

    public sync fn split(s: String) -> Array(String)
        Array(String): result = []
        Int: n = s.len()
        Int: spos = 0
        Int: last_end = 0
        loop
            match spos > n
                true => break
                false =>
                    match exec_search(s, n, spos)
                        Some(slots: Array(Int)) =>
                            Int: mstart = slots.get(0)
                            Int: mend = slots.get(1)
                            match mend > mstart
                                true =>
                                    result.append(s.substring(last_end, mstart))
                                    last_end = mend
                                    spos = mend
                                false =>
                                    spos = spos + 1
                        None => break
        result.append(s.substring(last_end, n))
        return result

    # ── internals: replacement-template expansion ───────────────────

    sync fn find_group_index(name: String) -> Int
        Int: i = 0
        Int: n = group_names.len()
        loop
            match i >= n
                true => return 0 - 1
                false =>
                    match group_names.get(i) == name
                        true  => return i
                        false => ()
                    i = i + 1

    sync fn group_text_or_empty(gidx: Int, source: String, slots: Array(Int)) -> String
        match gidx < 0 or gidx * 2 + 1 >= slots.len()
            true  => return ""
            false => ()
        Int: s = slots.get(gidx * 2)
        Int: e = slots.get(gidx * 2 + 1)
        match s < 0 or e < 0
            true  => return ""
            false => return source.substring(s, e)

    sync fn parse_group_num(template: String, from: Int, to: Int) -> Int
        Int: val = 0
        Int: i = from
        loop
            match i >= to
                true => break
                false =>
                    val = val * 10 + (template.byte_at(i) - 48)
                    i = i + 1
        return val

    sync fn expand_replacement(template: String, source: String, slots: Array(Int)) -> String
        Array(Byte): acc = []
        Int: i = 0
        Int: n = template.len()
        loop
            match i >= n
                true => break
                false =>
                    Int: c = template.byte_at(i)
                    match c == 36
                        true =>
                            match i + 1 < n and template.byte_at(i + 1) == 36
                                true =>
                                    acc.append(36 as Byte)
                                    i = i + 2
                                false =>
                                    match i + 1 < n and template.byte_at(i + 1) == 123
                                        true =>
                                            Int: name_start = i + 2
                                            Int: j = name_start
                                            loop
                                                match j >= n or template.byte_at(j) == 125
                                                    true => break
                                                    false =>
                                                        j = j + 1
                                            String: name = template.substring(name_start, j)
                                            Int: gidx = find_group_index(name)
                                            String: gtext = group_text_or_empty(gidx, source, slots)
                                            Int: gi2 = 0
                                            Int: gn2 = gtext.len()
                                            loop
                                                match gi2 >= gn2
                                                    true => break
                                                    false =>
                                                        acc.append(gtext.byte_at(gi2) as Byte)
                                                        gi2 = gi2 + 1
                                            match j < n
                                                true  =>
                                                    i = j + 1
                                                false =>
                                                    i = j
                                        false =>
                                            match i + 1 < n and template.byte_at(i + 1) >= 48 and template.byte_at(i + 1) <= 57
                                                true =>
                                                    Int: num_start = i + 1
                                                    Int: k = num_start
                                                    loop
                                                        match k >= n or template.byte_at(k) < 48 or template.byte_at(k) > 57
                                                            true => break
                                                            false =>
                                                                k = k + 1
                                                    Int: gidx2 = parse_group_num(template, num_start, k)
                                                    String: gtext2 = group_text_or_empty(gidx2, source, slots)
                                                    Int: gi3 = 0
                                                    Int: gn3 = gtext2.len()
                                                    loop
                                                        match gi3 >= gn3
                                                            true => break
                                                            false =>
                                                                acc.append(gtext2.byte_at(gi3) as Byte)
                                                                gi3 = gi3 + 1
                                                    i = k
                                                false =>
                                                    acc.append(36 as Byte)
                                                    i = i + 1
                        false =>
                            acc.append(c as Byte)
                            i = i + 1
        return core.bytes.to_string(acc)

    # ── internals: character classes ─────────────────────────────────

    sync fn flip_case(c: Int) -> Int
        match c >= 65 and c <= 90
            true  => return c + 32
            false =>
                match c >= 97 and c <= 122
                    true  => return c - 32
                    false => return c

    sync fn class_matches_raw(idx: Int, b: Int) -> Bool
        Array(Int): los = class_lo.get(idx)
        Array(Int): his = class_hi.get(idx)
        Bool: neg = class_negated.get(idx)
        Bool: found = false
        Int: i = 0
        Int: n = los.len()
        loop
            match i >= n
                true => break
                false =>
                    match b >= los.get(i) and b <= his.get(i)
                        true  =>
                            found = true
                        false => ()
                    i = i + 1
        match neg
            true  => return not found
            false => return found

    sync fn class_matches(idx: Int, b: Int) -> Bool
        match class_matches_raw(idx, b)
            true => return true
            false =>
                match ignore_case
                    true =>
                        Int: flipped = flip_case(b)
                        match flipped == b
                            true  => return false
                            false => return class_matches_raw(idx, flipped)
                    false => return false

    # ── internals: Pike VM ────────────────────────────────────────────

    sync fn make_empty_slots() -> Array(Int)
        Array(Int): result = Array.with_capacity(num_groups * 2)
        Int: i = 0
        loop
            match i >= num_groups * 2
                true => break
                false =>
                    result.append(0 - 1)
                    i = i + 1
        return result

    sync fn fill_false(n: Int) -> Array(Bool)
        Array(Bool): result = Array.with_capacity(n)
        Int: i = 0
        loop
            match i >= n
                true => break
                false =>
                    result.append(false)
                    i = i + 1
        return result

    sync fn copy_slots(slots: Array(Int)) -> Array(Int)
        return slots.copy(0, slots.len())

    sync fn addthread(pc: Int, slots: Array(Int), input_pos: Int, to_current: Bool) -> ()
        match work_visited.get(pc)
            true => return ()
            false => ()
        work_visited.set(pc, true)
        Int: op = code_op.get(pc)
        match op == 3
            true =>
                addthread(code_a.get(pc), slots, input_pos, to_current)
                return ()
            false => ()
        match op == 4
            true =>
                addthread(code_a.get(pc), slots, input_pos, to_current)
                addthread(code_b.get(pc), slots, input_pos, to_current)
                return ()
            false => ()
        match op == 5
            true =>
                Array(Int): new_slots = copy_slots(slots)
                new_slots.set(code_a.get(pc), input_pos)
                addthread(pc + 1, new_slots, input_pos, to_current)
                return ()
            false => ()
        match op == 7
            true =>
                match input_pos == 0
                    true => addthread(pc + 1, slots, input_pos, to_current)
                    false => ()
                return ()
            false => ()
        match op == 8
            true =>
                match input_pos == cur_input_len
                    true => addthread(pc + 1, slots, input_pos, to_current)
                    false => ()
                return ()
            false => ()
        match to_current
            true =>
                work_clist_pc.append(pc)
                work_clist_slots.append(slots)
            false =>
                work_nlist_pc.append(pc)
                work_nlist_slots.append(slots)
        return ()

    # Direct byte-scan substring search, used only when `is_literal` (see
    # `compute_literal`'s doc comment) and case-sensitive. Bypasses the
    # Pike-VM entirely — no addthread recursion, no per-position frame
    # alloc, no copy_slots — the same class of optimization RE2/Go's
    # regexp package apply for literal patterns: scanning for a `MATCH`
    # only reachable through a fixed byte sequence never needs simulated
    # NFA threads. `n` and `m` are both passed in / precomputed (see
    # exec_at's own doc comment on why: String.len() is a real strlen()
    # scan, not an O(1) field read, and this can be called once per match
    # from find_all/replace_all/split just like exec_at is).
    sync fn literal_find_at(s: String, n: Int, spos: Int) -> Option(Array(Int))
        Int: m = literal_len
        Int: last_start = n - m
        Int: first = literal_text.byte_at(0)
        Int: i = spos
        loop
            match i > last_start
                true => return None
                false => ()
            match s.byte_at(i) == first
                true =>
                    Bool: matched = true
                    Int: j = 1
                    loop
                        match j >= m
                            true => break
                            false =>
                                match s.byte_at(i + j) == literal_text.byte_at(j)
                                    true => ()
                                    false =>
                                        matched = false
                                        break
                                j = j + 1
                    match matched
                        true =>
                            Array(Int): slots = make_empty_slots()
                            slots.set(0, i)
                            slots.set(1, i + m)
                            return Some(slots)
                        false => ()
                false => ()
            i = i + 1

    # Single dispatch point for every caller below: routes to the O(1)-
    # per-position literal scan when the whole pattern is a plain
    # substring and case-sensitive, otherwise falls back to the general
    # Pike-VM. Centralizing the branch here (instead of in each of
    # find/find_all/replace_all/split) keeps the fast-path decision in
    # exactly one place.
    sync fn exec_search(input: String, n: Int, spos: Int) -> Option(Array(Int))
        match is_literal and not ignore_case
            true  => return literal_find_at(input, n, spos)
            false => return exec_at(input, n, spos)

    # Unanchored search over the WHOLE remaining input in a single Pike-VM
    # pass — O(n × m), not O(n² × m). At every position (after the first,
    # which is already seeded below), as long as no match has been found
    # yet, a fresh start thread is injected directly into `work_clist` at
    # LOWEST priority (appended after every already-running, earlier-
    # started thread) before that position's byte-consumption step runs —
    # RE2's own technique for unanchored search, in place of the earlier
    # "call exec_at once per start position" approach this replaced (see
    # docs/status.md's writeup for the before/after). Priority order alone
    # (not injection order) still decides which thread's MATCH wins: an
    # earlier-started thread is always earlier in `work_clist`/`work_nlist`
    # by construction, so leftmost-first semantics fall out for free — a
    # higher-priority thread that hits MATCH on a LATER round correctly
    # overwrites a lower-priority thread's match from an EARLIER round,
    # exactly as a single-start-position run already did; the only new
    # behavior is that multiple start positions now share one VM pass
    # instead of each getting their own. Injection is skipped once
    # `matched` is `Some(...)`: any thread injected after that point starts
    # no earlier than the existing match, so it can only ever tie or lose,
    # never win — pure optimization, not a correctness dependency.
    # `n` is passed in rather than recomputed via `input.len()` here:
    # String.len() compiles to a real strlen() scan (O(n)), and every
    # caller below invokes exec_at once per match found — recomputing
    # strlen on the SAME haystack on every one of those calls turns an
    # O(n × m) unanchored search into O(matches × n) just for the length
    # probe, dwarfing the actual Pike-VM work on inputs with many matches.
    # Callers compute the length once, outside their loop.
    sync fn exec_at(input: String, n: Int, spos: Int) -> Option(Array(Int))
        cur_input_len = n
        work_clist_pc = []
        work_clist_slots = []
        work_visited = fill_false(code_op.len())
        Option(Array(Int)): matched = None
        Int: input_pos = spos
        # A single reusable "all -1" template, injected at every position
        # instead of a fresh `make_empty_slots()` per position: pc 0 is
        # always the outer wrapping group's SAVE(0) (compile_pattern always
        # emits it first), and SAVE never mutates its input — it reads
        # `slots` once via `copy_slots` before writing anything, so the
        # SAME template array can be fed into every injection this round
        # without ever being observed as mutated. Turns an O(n) allocation
        # (one fresh array per input position, previously immediately
        # discarded after that one copy) into O(1) for the whole scan.
        Array(Int): inject_template = make_empty_slots()
        loop
            match matched
                None =>
                    match input_pos <= n
                        true =>
                            # Literal-prefix / first-class prefilter (see
                            # compute_first_byte's doc comment): skip injecting
                            # a doomed start thread at a position whose byte
                            # can't possibly begin a match. Also the dominant
                            # memory win, not just time — every attempted
                            # injection forces at least one fresh capture-slot
                            # array via SAVE(0)'s copy_slots, none of which are
                            # freed until exec_at returns (Leonardo's frame
                            # model only tears down at function/block exit),
                            # so avoiding hopeless injections caps peak RSS,
                            # not just wall time. has_first_byte is disabled
                            # under ignore_case (first_byte was computed
                            # case-sensitively); has_first_class stays enabled
                            # under ignore_case since class_matches folds case
                            # itself. Mutually exclusive by construction.
                            Bool: should_inject = true
                            match has_first_byte and not ignore_case
                                true =>
                                    match input_pos < n
                                        true =>
                                            match input.byte_at(input_pos) == first_byte
                                                true  => ()
                                                false =>
                                                    should_inject = false
                                        false =>
                                            should_inject = false
                                false =>
                                    match has_first_class
                                        true =>
                                            match input_pos < n
                                                true =>
                                                    match class_matches(first_class_idx, input.byte_at(input_pos))
                                                        true  => ()
                                                        false =>
                                                            should_inject = false
                                                false =>
                                                    should_inject = false
                                        false => ()
                            match should_inject
                                true => addthread(0, inject_template, input_pos, true)
                                false => ()
                        false => ()
                Some(_) => ()
            # An empty clist here does NOT necessarily mean the search is
            # over — since the first-byte prefilter above can legitimately
            # decline to inject at a given position, "clist empty" can also
            # just mean "nothing to do this round, try the next position."
            # Only stop for real once no match can ever come from a LATER
            # position either: a match already found and the queue has
            # drained (nothing outruns it), or the input itself is
            # exhausted (no position left to inject at, and prefiltering
            # is irrelevant once there's nowhere left to try).
            match work_clist_pc.len() == 0
                true =>
                    match matched
                        Some(_) => break
                        None =>
                            match input_pos >= n
                                true => break
                                false =>
                                    input_pos = input_pos + 1
                false =>
                    work_nlist_pc = []
                    work_nlist_slots = []
                    work_visited = fill_false(code_op.len())
                    Int: byte_here = 0 - 1
                    match input_pos < n
                        true  =>
                            byte_here = input.byte_at(input_pos)
                        false => ()
                    Int: i = 0
                    Int: ncur = work_clist_pc.len()
                    loop
                        match i >= ncur
                            true => break
                            false =>
                                Int: pc = work_clist_pc.get(i)
                                Array(Int): slots = work_clist_slots.get(i)
                                Int: op = code_op.get(pc)
                                match op == 6
                                    true =>
                                        matched = Some(slots)
                                        i = ncur
                                    false =>
                                        match op == 0
                                            true =>
                                                Bool: eq = byte_here == code_a.get(pc)
                                                match eq
                                                    true => addthread(pc + 1, slots, input_pos + 1, false)
                                                    false =>
                                                        match ignore_case and byte_here >= 0 and flip_case(byte_here) == code_a.get(pc)
                                                            true => addthread(pc + 1, slots, input_pos + 1, false)
                                                            false => ()
                                            false =>
                                                match op == 1
                                                    true =>
                                                        match byte_here >= 0
                                                            true => addthread(pc + 1, slots, input_pos + 1, false)
                                                            false => ()
                                                    false =>
                                                        match byte_here >= 0 and class_matches(code_a.get(pc), byte_here)
                                                            true => addthread(pc + 1, slots, input_pos + 1, false)
                                                            false => ()
                                        i = i + 1
                    match input_pos >= n
                        true => break
                        false => ()
                    work_clist_pc = work_nlist_pc
                    work_clist_slots = work_nlist_slots
                    input_pos = input_pos + 1
        return matched

sync fn preprocess_verbose(pattern: String) -> String
    Array(Byte): acc = []
    Int: i = 0
    Int: n = pattern.len()
    Int: in_bracket = 0
    loop
        match i >= n
            true => break
            false =>
                Int: c = pattern.byte_at(i)
                match c == 92 and i + 1 < n
                    true =>
                        acc.append(c as Byte)
                        acc.append(pattern.byte_at(i + 1) as Byte)
                        i = i + 2
                    false =>
                        match in_bracket > 0
                            true =>
                                match c == 93
                                    true =>
                                        in_bracket = 0
                                        acc.append(c as Byte)
                                        i = i + 1
                                    false =>
                                        acc.append(c as Byte)
                                        i = i + 1
                            false =>
                                match c == 91
                                    true =>
                                        in_bracket = 1
                                        acc.append(c as Byte)
                                        i = i + 1
                                    false =>
                                        match c == 32 or c == 9 or c == 10 or c == 13
                                            true =>
                                                i = i + 1
                                            false =>
                                                match c == 35
                                                    true =>
                                                        loop
                                                            match i >= n or pattern.byte_at(i) == 10
                                                                true => break
                                                                false =>
                                                                    i = i + 1
                                                    false =>
                                                        acc.append(c as Byte)
                                                        i = i + 1
    return core.bytes.to_string(acc)

public fn compile(pattern: String) -> Result(Regex)
    return compile_with_options(pattern, false, false)

public fn compile_with_options(pattern: String, verbose: Bool, ignore_case: Bool) -> Result(Regex)
    String: effective_pattern = pattern
    match verbose
        true  =>
            effective_pattern = preprocess_verbose(pattern)
        false => ()
    Compiler: c = Compiler(pattern: effective_pattern, pos: 0, ast_kind: [], ast_a: [], ast_b: [], ast_c: [], code_op: [], code_a: [], code_b: [], class_lo: [], class_hi: [], class_negated: [], group_names: [""], has_error: false, error_msg: "", error_pos: 0, has_first_byte: false, first_byte: 0 - 1, has_first_class: false, first_class_idx: 0 - 1, is_literal: false, literal_buf: [], literal_len: 0)
    c.compile_pattern()
    return c.build_result(ignore_case)
