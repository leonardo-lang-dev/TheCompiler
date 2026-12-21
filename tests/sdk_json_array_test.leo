module tests.sdk_json_array_test

# The native JSON codec on a top-level JSON array: `xs.serialize_json()`
# and `Array(Item).deserialize_json_string(text)` /
# `Array(Item).deserialize_json(v)`. Until 0.5.1 only a record had a
# codec, so an array could be read or written only as a field of a wrapper
# record: `xs.serialize_json()` failed with E012 and `Array(Item).
# deserialize_json_string` with E010. Covers records, scalars, an empty
# array, nested arrays, `Option` elements, `JsonValue` elements, a bad
# element, a non-array, malformed text, decoding from a parsed value, and
# the round trip. Run under valgrind by tests/valgrind_sweep.sh: the
# decoded arrays and their elements must be owned and freed.
# Returns 0, or the first failing check.

import core.json as json
import io.console

type Item(name: String, qty: Int)
type Tagged(id: Int, tags: Array(String))

fn parsed(text: String) -> JsonValue
    match json.parse(text)
        Ok(v: JsonValue) => return v
        Err(e) => return parsed("0")

fn check(ok: Bool, code: Int, first: Int) -> Int
    match first != 0
        true => return first
        false => ()
    match ok
        true => return 0
        false =>
            io.console.println("FAIL check " + (code as String))
            return code

fn items_text(text: String) -> String
    match Array(Item).deserialize_json_string(text)
        Ok(xs: Array(Item)) => return (xs.len() as String) + " " + xs.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn ints_text(text: String) -> String
    match Array(Int).deserialize_json_string(text)
        Ok(xs: Array(Int)) => return xs.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn grid_text(text: String) -> String
    match Array(Array(Int)).deserialize_json_string(text)
        Ok(g: Array(Array(Int))) => return g.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn opt_text(text: String) -> String
    match Array(Option(String)).deserialize_json_string(text)
        Ok(xs: Array(Option(String))) => return xs.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn values_text(text: String) -> String
    match Array(JsonValue).deserialize_json_string(text)
        Ok(xs: Array(JsonValue)) => return xs.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn tagged_text(text: String) -> String
    match Array(Tagged).deserialize_json_string(text)
        Ok(xs: Array(Tagged)) => return xs.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

# From an already-parsed value.
fn items_from_value(v: JsonValue) -> String
    match Array(Item).deserialize_json(v)
        Ok(xs: Array(Item)) => return xs.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn qty_total(text: String) -> Int
    match Array(Item).deserialize_json_string(text)
        Ok(xs: Array(Item)) => return xs.fold(0, fn(acc, it) => acc + it.qty)
        Err(err: JsonError) => return -1

fn run() -> Int
    Int: f = 0
    # Encode.
    Array(Item): items = [Item("pen", 2), Item("ink", 1)]
    String: items_json = "[{\"name\":\"pen\",\"qty\":2},{\"name\":\"ink\",\"qty\":1}]"
    f = check(items.serialize_json() == items_json, 1, f)
    Array(Item): none_yet = []
    f = check(none_yet.serialize_json() == "[]", 2, f)
    Array(String): words = ["a", "b\"c"]
    f = check(words.serialize_json() == "[\"a\",\"b\\\"c\"]", 3, f)
    Array(Bool): flags = [true, false]
    f = check(flags.serialize_json() == "[true,false]", 4, f)
    # Decode, and the round trip is the identity.
    f = check(items_text(items_json) == "2 " + items_json, 5, f)
    f = check(items_text("[]") == "0 []", 6, f)
    f = check(items_text(" [ {\"qty\": 3, \"name\": \"x\"} ] ") == "1 [{\"name\":\"x\",\"qty\":3}]", 7, f)
    f = check(qty_total(items_json) == 3, 8, f)
    f = check(ints_text("[1,2,3]") == "[1,2,3]", 9, f)
    f = check(grid_text("[[1,2],[],[3]]") == "[[1,2],[],[3]]", 10, f)
    f = check(opt_text("[\"a\",null,\"b\"]") == "[\"a\",null,\"b\"]", 11, f)
    f = check(values_text("[{\"a\":1},[2],\"three\",null]") == "[{\"a\":1},[2],\"three\",null]", 12, f)
    f = check(tagged_text("[{\"id\":1,\"tags\":[\"x\",\"y\"]},{\"id\":2,\"tags\":[]}]") == "[{\"id\":1,\"tags\":[\"x\",\"y\"]},{\"id\":2,\"tags\":[]}]", 13, f)
    # Errors: a bad element, a missing member, not an array, not JSON.
    # A bad element is named by its index (docs/status.md, "JSON decode
    # errors name the path"); before, the message didn't say which.
    f = check(items_text("[{\"name\":\"pen\",\"qty\":\"two\"}]") == "ERR element 0: field 'qty': expected a number", 14, f)
    f = check(items_text("[{\"name\":\"pen\"}]") == "ERR element 0: field 'qty': missing field", 15, f)
    f = check(items_text("{\"name\":\"pen\",\"qty\":2}") == "ERR field 'Array(Item)': expected an array", 16, f)
    f = check(ints_text("[1,\"x\"]") == "ERR element 1: expected a number", 17, f)
    f = check(items_text("[1,") != "", 18, f)
    f = check(items_text("[1,").substring(0, 4) == "ERR ", 19, f)
    # From a parsed JsonValue.
    f = check(items_from_value(parsed(items_json)) == items_json, 20, f)
    f = check(items_from_value(parsed("42")) == "ERR field 'Array(Item)': expected an array", 21, f)
    io.console.println("json array: " + (f as String))
    return f
