module tests.sdk_json_numbers_test

# JSON numbers are kept exactly (docs/status.md, "JSON numbers kept
# exactly"). Until 0.6:
# - an Int field was decoded through a Float, exact only up to 2^53
#   (9007199254740993 came back 9007199254740992), a fraction was
#   truncated (1.5 became 1), and a huge number hit an out-of-range
#   conversion;
# - a Float field was written with "%g", 6 significant digits
#   (3.14159265358979 became 3.14159), and NaN as "nan", invalid JSON;
# - core.json.stringify wrote every number the same way (1000000 became
#   1e+06).
# Run under valgrind by tests/valgrind_sweep.sh. Returns 0, or the first
# failing check.

import core.json as json
import io.console
import core.strings

type Rec(id: Int, x: Float)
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

fn rec_text(text: String) -> String
    match Rec.deserialize_json_string(text)
        Ok(r: Rec) => return r.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn small_text(text: String) -> String
    match Small.deserialize_json_string(text)
        Ok(s: Small) => return s.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn stringified(text: String) -> String
    match json.parse(text)
        Ok(v: JsonValue) => return json.stringify(v)
        Err(e) => return "ERR"

fn run() -> Int
    Int: f = 0
    # Int beyond 2^53, both ways.
    String: big = "{\"id\":9007199254740993,\"x\":0.5}"
    f = check(Rec(9007199254740993, 0.5).serialize_json() == big, 1, f)
    f = check(rec_text(big) == big, 2, f)
    f = check(rec_text("{\"id\":-9223372036854775808,\"x\":1}") == "{\"id\":-9223372036854775808,\"x\":1}", 3, f)
    # A fraction or an out-of-range number is not an Int.
    f = check(core.strings.starts_with(rec_text("{\"id\":1.5,\"x\":1}"), "ERR"), 4, f)
    f = check(core.strings.starts_with(rec_text("{\"id\":9223372036854775808,\"x\":1}"), "ERR"), 5, f)
    f = check(core.strings.starts_with(rec_text("{\"id\":1e30,\"x\":1}"), "ERR"), 6, f)
    # An integral number in another form is an Int.
    f = check(rec_text("{\"id\":2.0,\"x\":1}") == "{\"id\":2,\"x\":1}", 7, f)
    f = check(rec_text("{\"id\":1e3,\"x\":1}") == "{\"id\":1000,\"x\":1}", 8, f)
    # Floats: the shortest text that reads back exactly.
    f = check(Rec(1, 3.14159265358979).serialize_json() == "{\"id\":1,\"x\":3.14159265358979}", 9, f)
    f = check(Rec(1, 0.1).serialize_json() == "{\"id\":1,\"x\":0.1}", 10, f)
    f = check(Rec(1, 1234567.0).serialize_json() == "{\"id\":1,\"x\":1234567}", 11, f)
    f = check(rec_text("{\"id\":1,\"x\":2.718281828459045}") == "{\"id\":1,\"x\":2.718281828459045}", 12, f)
    # NaN and infinity have no JSON form: null.
    Float: zero = 0.0
    f = check(Rec(1, zero / zero).serialize_json() == "{\"id\":1,\"x\":null}", 13, f)
    f = check(Rec(1, 1.0 / zero).serialize_json() == "{\"id\":1,\"x\":null}", 14, f)
    # Bytes: integers from 0 to 255.
    f = check(small_text("{\"b\":255}") == "{\"b\":255}", 15, f)
    f = check(core.strings.starts_with(small_text("{\"b\":256}"), "ERR"), 16, f)
    f = check(core.strings.starts_with(small_text("{\"b\":-1}"), "ERR"), 17, f)
    # stringify writes each number as it was written.
    f = check(stringified("{\"n\":1000000,\"big\":9007199254740993,\"e\":1.5e-7,\"f\":-0.25}")
              == "{\"n\":1000000,\"big\":9007199254740993,\"e\":1.5e-7,\"f\":-0.25}", 18, f)
    io.console.println("json numbers: " + (f as String))
    return f
