# sdk_serde_test.leo — Phase C + §5.8 follow-up: compiler-generated
# serialize/deserialize/patch
#
# Coverage per docs/distributed-scheduler-architecture.md §5/§5.8:
# non-generic type/interface with scalar/String fields (Phase C), plus
# Array(T) (including nested Array(Array(T))), same-module nested
# type/interface fields, Option(T) (including a self-referential chain),
# and Array(T)-of-Named-type. Result(T) fields remain out of scope — a
# real language-level blocker (§5.8), not deferred work; see
# ensure_serde_generated's own doc comment in codegen.rs for the exact
# reasoning. Generic interfaces and lambda "portable closures" (§5.7)
# also remain out of scope.

module tests.sdk_serde_test

import core.testing

type Rec(n: Int, f: Float, b: Bool, by: Byte, s: String)

interface Secret
    Int:    code
    String: label

    public sync fn get_code() -> Int
        return code

    public sync fn get_label() -> String
        return label

type Inner(x: Int, label: String)
type Outer(inner: Inner, tag: String, nums: Array(Int), names: Array(String), grid: Array(Array(Int)), maybe_n: Option(Int), maybe_s: Option(String))

type Link(value: Int, next: Option(Link))

type Basket(label: String, secrets: Array(Secret))

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── type: all 5 supported field kinds, round-tripped ─────────────────
    Rec: r = Rec(n: 0 - 42, f: 3.5, b: true, by: 200 as Byte, s: "hello world")
    Array(Byte): rb = r.serialize()
    Rec: r2 = Rec.deserialize(rb)
    t.assert_eq_int("Rec.n round-trip (negative)", r2.n, 0 - 42)
    t.assert_eq_float("Rec.f round-trip", r2.f, 3.5, 0.0001)
    t.assert_eq_bool("Rec.b round-trip", r2.b, true)
    t.assert_eq_int("Rec.by round-trip", r2.by as Int, 200)
    t.assert_eq_string("Rec.s round-trip", r2.s, "hello world")

    # ── String edge cases: empty, long, ASCII-safe ───────────────────────
    Rec: empty_s = Rec(n: 0, f: 0.0, b: false, by: 0 as Byte, s: "")
    Rec: empty_s2 = Rec.deserialize(empty_s.serialize())
    t.assert_eq_string("empty string round-trip", empty_s2.s, "")

    String: long_str = "the quick brown fox jumps over the lazy dog 0123456789 " + "the quick brown fox jumps over the lazy dog 0123456789"
    Rec: long_s = Rec(n: 1, f: 1.0, b: true, by: 1 as Byte, s: long_str)
    Rec: long_s2 = Rec.deserialize(long_s.serialize())
    t.assert_eq_string("long string round-trip", long_s2.s, long_str)

    # ── multiple representative Float values ─────────────────────────────
    Rec: fneg = Rec(n: 0, f: 0.0 - 123.456, b: false, by: 0 as Byte, s: "x")
    Rec: fneg2 = Rec.deserialize(fneg.serialize())
    t.assert_eq_float("negative float round-trip", fneg2.f, 0.0 - 123.456, 0.0001)

    Rec: fzero = Rec(n: 0, f: 0.0, b: false, by: 0 as Byte, s: "x")
    Rec: fzero2 = Rec.deserialize(fzero.serialize())
    t.assert_eq_float("zero float round-trip", fzero2.f, 0.0, 0.0001)

    # ── interface with private fields: proves generated code reaches them ─
    Secret: sec = Secret(code: 9001, label: "classified")
    Array(Byte): sb = sec.serialize()
    Secret: sec2 = Secret.deserialize(sb)
    t.assert_eq_int("Secret.code round-trip via getter", sec2.get_code(), 9001)
    t.assert_eq_string("Secret.label round-trip via getter", sec2.get_label(), "classified")

    # ── patch: construct A, serialize a DIFFERENT B, A.patch(b_bytes) ─────
    Rec: a = Rec(n: 1, f: 1.1, b: true, by: 1 as Byte, s: "original string value that is reasonably long")
    Rec: b = Rec(n: 999, f: 8.25, b: false, by: 42 as Byte, s: "patched")
    Array(Byte): b_bytes = b.serialize()
    a.patch(b_bytes)
    t.assert_eq_int("patch: n", a.n, 999)
    t.assert_eq_float("patch: f", a.f, 8.25, 0.0001)
    t.assert_eq_bool("patch: b", a.b, false)
    t.assert_eq_int("patch: by", a.by as Int, 42)
    t.assert_eq_string("patch: s", a.s, "patched")

    # ── patch on interface (private fields, exercises field adopt/release) ─
    Secret: sa = Secret(code: 1, label: "a-label-that-is-somewhat-long-to-force-a-real-allocation")
    Secret: sb2 = Secret(code: 2, label: "b")
    sa.patch(sb2.serialize())
    t.assert_eq_int("patch interface: code", sa.get_code(), 2)
    t.assert_eq_string("patch interface: label", sa.get_label(), "b")

    # ── §5.8: Array(T), nested type, Array(Array(T)), Option(T) ───────────
    Outer: o = Outer(inner: Inner(x: 42, label: "hello"), tag: "world", nums: [1, 2, 3, 0 - 5], names: ["a", "bb", "ccc"], grid: [[1, 2], [3, 4, 5], []], maybe_n: Some(99), maybe_s: None)
    Outer: o2 = Outer.deserialize(o.serialize())
    t.assert_eq_int("Outer.inner.x round-trip (nested type)", o2.inner.x, 42)
    t.assert_eq_string("Outer.inner.label round-trip (nested type)", o2.inner.label, "hello")
    t.assert_eq_string("Outer.tag round-trip", o2.tag, "world")
    t.assert_eq_int("Outer.nums.len() round-trip (Array(Int))", o2.nums.len(), 4)
    t.assert_true("Outer.nums elements round-trip", o2.nums.get(0) == 1 and o2.nums.get(1) == 2 and o2.nums.get(2) == 3 and o2.nums.get(3) == 0 - 5)
    t.assert_eq_int("Outer.names.len() round-trip (Array(String))", o2.names.len(), 3)
    t.assert_true("Outer.names elements round-trip", o2.names.get(0) == "a" and o2.names.get(1) == "bb" and o2.names.get(2) == "ccc")
    t.assert_eq_int("Outer.grid.len() round-trip (Array(Array(Int)))", o2.grid.len(), 3)
    Array(Int): grid0 = o2.grid.get(0)
    Array(Int): grid1 = o2.grid.get(1)
    Array(Int): grid2 = o2.grid.get(2)
    t.assert_true("Outer.grid[0] round-trip", grid0.len() == 2 and grid0.get(0) == 1 and grid0.get(1) == 2)
    t.assert_true("Outer.grid[1] round-trip", grid1.len() == 3 and grid1.get(2) == 5)
    t.assert_eq_int("Outer.grid[2] round-trip (empty inner array)", grid2.len(), 0)
    match o2.maybe_n
        Some(v: Int) => t.assert_eq_int("Outer.maybe_n round-trip (Some)", v, 99)
        None => t.assert_true("Outer.maybe_n unexpectedly None", false)
    match o2.maybe_s
        Some(v: String) => t.assert_true("Outer.maybe_s unexpectedly Some", false)
        None => t.assert_true("Outer.maybe_s round-trip (None)", true)

    # ── empty Array(T) fields round-trip cleanly ───────────────────────────
    Outer: oe = Outer(inner: Inner(x: 0, label: ""), tag: "", nums: [], names: [], grid: [], maybe_n: None, maybe_s: Some("x"))
    Outer: oe2 = Outer.deserialize(oe.serialize())
    t.assert_eq_int("empty Array(Int) round-trip", oe2.nums.len(), 0)
    t.assert_eq_int("empty Array(String) round-trip", oe2.names.len(), 0)
    t.assert_eq_int("empty Array(Array(Int)) round-trip", oe2.grid.len(), 0)
    match oe2.maybe_n
        Some(v: Int) => t.assert_true("empty-case maybe_n unexpectedly Some", false)
        None => t.assert_true("empty-case maybe_n round-trip (None)", true)
    match oe2.maybe_s
        Some(v: String) => t.assert_eq_string("empty-case maybe_s round-trip (Some)", v, "x")
        None => t.assert_true("empty-case maybe_s unexpectedly None", false)

    # ── self-referential type via Option(Named): a 3-node Link chain ──────
    Link: l3 = Link(value: 3, next: None)
    Link: l2 = Link(value: 2, next: Some(l3))
    Link: l1 = Link(value: 1, next: Some(l2))
    Link: l1b = Link.deserialize(l1.serialize())
    t.assert_eq_int("Link chain node 1 round-trip", l1b.value, 1)
    match l1b.next
        Some(n2: Link) =>
            t.assert_eq_int("Link chain node 2 round-trip", n2.value, 2)
            match n2.next
                Some(n3: Link) =>
                    t.assert_eq_int("Link chain node 3 round-trip", n3.value, 3)
                    match n3.next
                        Some(n4: Link) => t.assert_true("Link chain terminates (node 3 unexpectedly has next)", false)
                        None => t.assert_true("Link chain terminates at node 3", true)
                None => t.assert_true("Link chain node 2 unexpectedly has no next", false)
        None => t.assert_true("Link chain node 1 unexpectedly has no next", false)

    # ── Array(T)-of-Named-type: an array of INTERFACE instances (private
    # fields, real boxed objects — not a raw struct), not just Array(Int)/
    # Array(String)/Array(Array(Int)) above. The header comment above has
    # claimed this shape was covered since this file's original Phase C
    # pass, but nothing here actually exercised it until this test —
    # found while designing Track 1 gap #2's ("payload complexity")
    # real-2-process remote_call test (docs/roadmap.md), which needed to
    # know whether this shape was already proven or still an open
    # question before building on top of it. ──────────────────────────────
    Secret: s1 = Secret(code: 11, label: "first")
    Secret: s2 = Secret(code: 22, label: "second")
    Basket: bk = Basket(label: "vault", secrets: [s1, s2])
    Basket: bk2 = Basket.deserialize(bk.serialize())
    t.assert_eq_string("Basket.label round-trip", bk2.label, "vault")
    t.assert_eq_int("Basket.secrets.len() round-trip (Array(Secret))", bk2.secrets.len(), 2)
    Secret: bk_s1 = bk2.secrets.get(0)
    Secret: bk_s2 = bk2.secrets.get(1)
    t.assert_eq_int("Basket.secrets[0].code round-trip", bk_s1.get_code(), 11)
    t.assert_eq_string("Basket.secrets[0].label round-trip", bk_s1.get_label(), "first")
    t.assert_eq_int("Basket.secrets[1].code round-trip", bk_s2.get_code(), 22)
    t.assert_eq_string("Basket.secrets[1].label round-trip", bk_s2.get_label(), "second")

    # empty Array(Named) round-trips cleanly too (mirrors the empty
    # Array(Int)/Array(String)/Array(Array(Int)) cases above)
    Basket: bk_empty = Basket(label: "empty vault", secrets: [])
    Basket: bk_empty2 = Basket.deserialize(bk_empty.serialize())
    t.assert_eq_int("empty Array(Secret) round-trip", bk_empty2.secrets.len(), 0)

    t.print_summary("serde (serialize/deserialize/patch)")
    return t.failed
