module tests.sdk_json_cast_test

# Casts through JSON (docs/cast-table.md, "Casts through JSON"):
# `x as JsonValue`, `v as T` with `v` a JsonValue, and `x as T` between two
# other JSON-serializable types, the last two `Result(T)` with one of the
# core.cast constants as the Err. Run under valgrind by
# tests/valgrind_sweep.sh. Returns 0, or the first failing check.

import core.json as json
import core.cast
import io.console

type Point(x: Int, y: Int)
type Pair(y: Int, x: Int)
type Labeled(x: Int, y: Int, label: String)
type Maybe(x: Int, note: Option(String))
type Line(a: Point, b: Point)
type Tagged(id: Int, extra: JsonValue)
type Small(b: Byte)

fn check(ok: Bool, code: Int, first: Int) -> Int
    match first != 0
        true => return first
        false => ()
    match ok
        true => return 0
        false =>
            io.console.println("FAIL check " + (code as String))
            return code

fn text(v: JsonValue) -> String
    return json.stringify(v)

fn parsed(s: String) -> JsonValue
    match json.parse(s)
        Ok(v: JsonValue) => return v
        Err(e) => return 0 as JsonValue

# Each Result as text: the value, or the Err constant.
fn pair_text(r: Result(Pair)) -> String
    match r
        Ok(p: Pair) => return (p.x as String) + "," + (p.y as String)
        Err(e: String) => return e

fn int_text(r: Result(Int)) -> String
    match r
        Ok(i: Int) => return i as String
        Err(e: String) => return e

fn byte_text(r: Result(Byte)) -> String
    match r
        Ok(b: Byte) => return (b as Int) as String
        Err(e: String) => return e

fn string_text(r: Result(String)) -> String
    match r
        Ok(s: String) => return "s:" + s
        Err(e: String) => return e

fn bool_text(r: Result(Bool)) -> String
    match r
        Ok(b: Bool) => return b as String
        Err(e: String) => return e

fn opt_int_text(r: Result(Option(Int))) -> String
    match r
        Ok(o: Option(Int)) =>
            match o
                Some(i: Int) => return "some " + (i as String)
                None => return "none"
        Err(e: String) => return e

fn labeled_text(r: Result(Labeled)) -> String
    match r
        Ok(l: Labeled) => return l.label
        Err(e: String) => return e

fn maybe_text(r: Result(Maybe)) -> String
    match r
        Ok(m: Maybe) =>
            match m.note
                Some(n: String) => return (m.x as String) + " " + n
                None => return (m.x as String) + " none"
        Err(e: String) => return e

fn line_text(r: Result(Line)) -> String
    match r
        Ok(l: Line) => return (l.a.x as String) + (l.b.y as String)
        Err(e: String) => return e

fn tagged_text(r: Result(Tagged)) -> String
    match r
        Ok(t: Tagged) => return text(t.extra)
        Err(e: String) => return e

fn small_text(r: Result(Small)) -> String
    match r
        Ok(s: Small) => return (s.b as Int) as String
        Err(e: String) => return e

fn floats_text(r: Result(Array(Float))) -> String
    match r
        Ok(xs: Array(Float)) => return (xs.len() as String) + " " + (xs[xs.len() - 1] as String)
        Err(e: String) => return e

fn ints_text(r: Result(Array(Int))) -> String
    match r
        Ok(xs: Array(Int)) => return xs.len() as String
        Err(e: String) => return e

fn pairs_text(r: Result(Array(Pair))) -> String
    match r
        Ok(ps: Array(Pair)) => return (ps.len() as String) + " " + (ps[1].x as String)
        Err(e: String) => return e

fn opt_ints_text(r: Result(Array(Option(Int)))) -> String
    match r
        Ok(xs: Array(Option(Int))) => return xs.len() as String
        Err(e: String) => return e

# A value pattern on a constant.
fn is_wrong_type(r: Result(Int)) -> Bool
    match r
        Ok(i: Int) => return false
        Err(== core.cast.WRONG_TYPE) => return true
        Err(e: String) => return false

fn scalars(first: Int) -> Int
    Int: f = first
    # A scalar is a plain JSON value, with no wrapper.
    f = check(text(42 as JsonValue) == "42", 1, f)
    f = check(text(9007199254740993 as JsonValue) == "9007199254740993", 2, f)
    f = check(text(2.5 as JsonValue) == "2.5", 3, f)
    Float: zero = 0.0
    f = check(text((zero / zero) as JsonValue) == "null", 4, f)
    f = check(text(true as JsonValue) == "true", 5, f)
    Byte: b = 200 as Byte
    f = check(text(b as JsonValue) == "200", 6, f)
    # A string is a JSON string, not parsed JSON.
    String: obj_text = "{\"a\": 1}"
    f = check(text(obj_text as JsonValue) == "\"{\\\"a\\\": 1}\"", 7, f)
    # Read back.
    JsonValue: big = 9007199254740993 as JsonValue
    f = check(int_text(big as Int) == "9007199254740993", 8, f)
    f = check(int_text(parsed("1.5") as Int) == core.cast.WRONG_TYPE, 9, f)
    f = check(int_text(parsed("1e30") as Int) == core.cast.OUT_OF_RANGE, 10, f)
    f = check(int_text(parsed("\"7\"") as Int) == core.cast.WRONG_TYPE, 11, f)
    f = check(int_text(parsed("null") as Int) == core.cast.NULL_VALUE, 12, f)
    f = check(byte_text(parsed("300") as Byte) == core.cast.OUT_OF_RANGE, 13, f)
    f = check(byte_text(parsed("255") as Byte) == "255", 14, f)
    f = check(string_text(parsed("\"hi\"") as String) == "s:hi", 15, f)
    f = check(string_text(parsed("1") as String) == core.cast.WRONG_TYPE, 16, f)
    f = check(bool_text(parsed("true") as Bool) == "true", 17, f)
    # null is None for an Option.
    f = check(opt_int_text(parsed("null") as Option(Int)) == "none", 18, f)
    f = check(opt_int_text(parsed("3") as Option(Int)) == "some 3", 19, f)
    # A value pattern on the constant.
    f = check(is_wrong_type(parsed("[]") as Int), 20, f)
    return f

fn records(first: Int) -> Int
    Int: f = first
    # Fields match by name, not position.
    f = check(pair_text(Point(1, 2) as Pair) == "1,2", 21, f)
    f = check(text(Point(1, 2) as JsonValue) == "{\"x\":1,\"y\":2}", 22, f)
    f = check(pair_text(parsed("{\"y\":4,\"x\":3,\"z\":0}") as Pair) == "3,4", 23, f)
    f = check(labeled_text(Point(1, 2) as Labeled) == core.cast.MISSING_FIELD, 24, f)
    f = check(labeled_text(parsed("{\"x\":1,\"y\":2,\"label\":\"p\"}") as Labeled) == "p", 25, f)
    f = check(pair_text(parsed("{\"x\":\"1\",\"y\":2}") as Pair) == core.cast.WRONG_TYPE, 26, f)
    f = check(pair_text(parsed("[1,2]") as Pair) == core.cast.WRONG_TYPE, 27, f)
    f = check(pair_text(parsed("null") as Pair) == core.cast.NULL_VALUE, 28, f)
    f = check(pair_text(parsed("{\"x\":null,\"y\":2}") as Pair) == core.cast.NULL_VALUE, 29, f)
    # An Option field: absent or null is None.
    f = check(maybe_text(parsed("{\"x\":5}") as Maybe) == "5 none", 30, f)
    f = check(maybe_text(parsed("{\"x\":5,\"note\":\"n\"}") as Maybe) == "5 n", 31, f)
    # Nested records, and an Option source.
    JsonValue: line = Line(Point(1, 2), Point(3, 4)) as JsonValue
    f = check(line_text(line as Line) == "14", 32, f)
    f = check(line_text(parsed("{\"a\":{\"x\":1,\"y\":2},\"b\":{\"x\":3}}") as Line) == core.cast.MISSING_FIELD, 33, f)
    Option(Point): none = None
    f = check(pair_text(none as Pair) == core.cast.NULL_VALUE, 34, f)
    Option(Point): some = Some(Point(7, 8))
    f = check(pair_text(some as Pair) == "7,8", 35, f)
    # A JsonValue field takes any JSON, as is.
    f = check(tagged_text(parsed("{\"id\":1,\"extra\":[true,{\"k\":null}]}") as Tagged) == "[true,{\"k\":null}]", 36, f)
    f = check(small_text(parsed("{\"b\":256}") as Small) == core.cast.OUT_OF_RANGE, 37, f)
    f = check(small_text(parsed("{\"b\":-1}") as Small) == core.cast.OUT_OF_RANGE, 38, f)
    return f

fn arrays(first: Int) -> Int
    Int: f = first
    Array(Int): ints = [1, 2, 3]
    f = check(floats_text(ints as Array(Float)) == "3 3", 40, f)
    Array(Float): fl = [1.0, 2.5]
    f = check(ints_text(fl as Array(Int)) == core.cast.WRONG_TYPE, 41, f)
    Array(Point): pts = [Point(1, 2), Point(3, 4)]
    f = check(pairs_text(pts as Array(Pair)) == "2 3", 42, f)
    f = check(text(pts as JsonValue) == "[{\"x\":1,\"y\":2},{\"x\":3,\"y\":4}]", 43, f)
    f = check(opt_ints_text(parsed("[1,null]") as Array(Option(Int))) == "2", 44, f)
    f = check(ints_text(parsed("[1,null]") as Array(Int)) == core.cast.NULL_VALUE, 45, f)
    f = check(ints_text(parsed("{}") as Array(Int)) == core.cast.WRONG_TYPE, 46, f)
    return f

# A cast in a loop: the intermediate JSON is freed with each call, not left
# in this frame (valgrind, and the count of failed casts).
fn many(first: Int) -> Int
    Int: bad = 0
    Int: i = 0
    loop
        match i >= 200
            true => break
            false => ()
        bad = bad + check(pair_text(Point(i, i + 1) as Pair) == (i as String) + "," + ((i + 1) as String), 1, 0)
        i = i + 1
    return check(bad == 0, 50, first)

fn run() -> Int
    Int: f = scalars(0)
    f = records(f)
    f = arrays(f)
    f = many(f)
    io.console.println("json casts: " + (f as String))
    return f
