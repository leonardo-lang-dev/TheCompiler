module tests.sdk_bail_test

import core.testing

type ParseError(msg: String)
type IOError(msg: String)

# ── Result -> Result, bare bail (E_src == E_target) ─────────────────────────
fn read_file(path: String) -> Result(String)
    match path == "good.txt"
        true  => return Ok("file contents")
        false => return Err(IOError("not found: " + path))

fn read_and_upper(path: String) -> Result(String)
    String: content = read_file(path) bail
    return Ok(content + "!")

# ── Result -> Result, mapper (E_src != E_target) ────────────────────────────
fn parse_user(data: String) -> Result(Int)
    match data == "42"
        true  => return Ok(42)
        false => return Err(ParseError("bad int: " + data))

fn process(data: String) -> Result(Int)
    Int: n = parse_user(data) bail fn(e: ParseError) => IOError("wrap: " + e.msg)
    return Ok(n * 2)

# ── Option -> Option, no mapper ─────────────────────────────────────────────
fn find_even(arr: Array(Int), i: Int) -> Option(Int)
    match i >= arr.len()
        true => return None
        false =>
            match arr.get(i) % 2 == 0
                true  => return Some(arr.get(i))
                false => return find_even(arr, i + 1)

fn double_first_even(arr: Array(Int)) -> Option(Int)
    Int: v = find_even(arr, 0) bail
    return Some(v * 2)

# ── Option -> Result, mandatory zero-arg mapper ─────────────────────────────
fn lookup(arr: Array(Int), i: Int) -> Option(Int)
    match i < arr.len()
        true  => return Some(arr.get(i))
        false => return None

fn safe_get(arr: Array(Int), i: Int) -> Result(Int)
    Int: v = lookup(arr, i) bail fn() => IOError("index out of range")
    return Ok(v)

# ── Sibling match arms, same var name, different interface types ───────────
# Regression test for a real compiler bug (docs/status.md, "net/http.leo's
# request()"): two sibling `match` arms each doing `SomeIface: conn = ...
# bail ...` with the SAME variable name but a DIFFERENT interface type used
# to leave `conn`'s type permanently pinned to whichever arm's declaration
# got codegen'd first — every later `.method()` call on `conn`, in EITHER
# arm, silently resolved against the wrong interface. `Foo`/`Bar` here
# deliberately have the identical field layout (`Int: n`) but DIFFERENT
# method behavior, so a wrong-interface method resolution produces a wrong
# NUMBER, not just a coincidentally-identical result — Foo/Bar with
# identical behavior masked this exact bug once already (see docs/
# status.md's account of the investigation).
interface Foo
    Int: n
    public fn get() -> Int
        return n + 1

interface Bar
    Int: n
    public fn get() -> Int
        return n * 10

fn make_foo(ok: Bool) -> Result(Foo)
    match ok
        true  => return Ok(Foo(3))
        false => return Err(ParseError("no foo"))

fn make_bar(ok: Bool) -> Result(Bar)
    match ok
        true  => return Ok(Bar(3))
        false => return Err(ParseError("no bar"))

fn pick(use_foo: Bool, ok: Bool) -> Result(Int)
    match use_foo
        true =>
            Foo: conn = make_foo(ok) bail fn(e: ParseError) => IOError("foo: " + e.msg)
            return Ok(conn.get())
        false =>
            Bar: conn = make_bar(ok) bail fn(e: ParseError) => IOError("bar: " + e.msg)
            return Ok(conn.get())

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # bare bail, success path
    match read_and_upper("good.txt")
        Ok(s: String) => t.assert_eq_string("read_and_upper ok", s, "file contents!")
        Err(e: IOError) => t.assert_true("read_and_upper ok (unexpected err)", false)

    # bare bail, failure path (propagates unchanged)
    match read_and_upper("missing.txt")
        Ok(s: String) => t.assert_true("read_and_upper err (unexpected ok)", false)
        Err(e: IOError) => t.assert_eq_string("read_and_upper err msg", e.msg, "not found: missing.txt")

    # mapper bail, success path
    match process("42")
        Ok(n: Int) => t.assert_eq_int("process ok", n, 84)
        Err(e: IOError) => t.assert_true("process ok (unexpected err)", false)

    # mapper bail, failure path (mapped)
    match process("nope")
        Ok(n: Int) => t.assert_true("process err (unexpected ok)", false)
        Err(e: IOError) => t.assert_eq_string("process err mapped msg", e.msg, "wrap: bad int: nope")

    # Option -> Option bail, success + failure
    Array(Int): evens_present = [1, 3, 4, 5]
    match double_first_even(evens_present)
        Some(v: Int) => t.assert_eq_int("double_first_even some", v, 8)
        None => t.assert_true("double_first_even some (unexpected none)", false)

    Array(Int): no_evens = [1, 3, 5]
    match double_first_even(no_evens)
        Some(v: Int) => t.assert_true("double_first_even none (unexpected some)", false)
        None => t.assert_true("double_first_even none", true)

    # Option -> Result bail (mandatory zero-arg mapper), success + failure
    Array(Int): arr3 = [10, 20, 30]
    match safe_get(arr3, 1)
        Ok(v: Int) => t.assert_eq_int("safe_get ok", v, 20)
        Err(e: IOError) => t.assert_true("safe_get ok (unexpected err)", false)

    match safe_get(arr3, 9)
        Ok(v: Int) => t.assert_true("safe_get err (unexpected ok)", false)
        Err(e: IOError) => t.assert_eq_string("safe_get err msg", e.msg, "index out of range")

    # sibling-arm same-name-different-type bail: correct method resolution
    match pick(true, true)
        Ok(n: Int) => t.assert_eq_int("pick foo ok", n, 4)
        Err(e: IOError) => t.assert_true("pick foo ok (unexpected err)", false)

    match pick(false, true)
        Ok(n: Int) => t.assert_eq_int("pick bar ok", n, 30)
        Err(e: IOError) => t.assert_true("pick bar ok (unexpected err)", false)

    match pick(true, false)
        Ok(n: Int) => t.assert_true("pick foo err (unexpected ok)", false)
        Err(e: IOError) => t.assert_eq_string("pick foo err msg", e.msg, "foo: no foo")

    match pick(false, false)
        Ok(n: Int) => t.assert_true("pick bar err (unexpected ok)", false)
        Err(e: IOError) => t.assert_eq_string("pick bar err msg", e.msg, "bar: no bar")

    t.print_summary("bail")
    return t.failed
