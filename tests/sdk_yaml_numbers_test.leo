module tests.sdk_yaml_numbers_test

# YAML numbers are kept exactly (docs/status.md, "YAML numbers kept
# exactly"), as JSON numbers are (tests/sdk_json_numbers_test.leo). Until
# 0.6:
# - an Int field was decoded through a Float, exact only up to 2^53
#   (9007199254740993 came back 9007199254740992), a fraction was
#   truncated (1.5 became 1), and a huge number hit an out-of-range
#   conversion;
# - a Float field was written with "%g", 6 significant digits
#   (3.14159265358979 became 3.14159), NaN as "nan" and infinity as
#   "inf", which core.yaml read back as numbers while YAML reads them as
#   strings.
# Run under valgrind by tests/valgrind_sweep.sh. Returns 0, or the first
# failing check.

import core.yaml as yaml
import io.console
import core.strings

type Rec(id: Int, x: Float)
type Small(b: Byte)
type Named(s: String)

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
    match Rec.deserialize_yaml_string(text)
        Ok(r: Rec) => return r.serialize_yaml()
        Err(err: YamlError) => return "ERR " + err.message

fn small_text(text: String) -> String
    match Small.deserialize_yaml_string(text)
        Ok(s: Small) => return s.serialize_yaml()
        Err(err: YamlError) => return "ERR " + err.message

fn named_text(text: String) -> String
    match Named.deserialize_yaml_string(text)
        Ok(n: Named) => return n.serialize_yaml()
        Err(err: YamlError) => return "ERR " + err.message

fn number_text(text: String) -> String
    match yaml.parse(text)
        Ok(v: YamlValue) =>
            match v.get("n")
                Some(n: YamlValue) => return n.number_text()
                None => return "MISSING"
        Err(e: YamlError) => return "ERR"

fn run() -> Int
    Int: f = 0
    # Int beyond 2^53, both ways.
    String: big = "id: 9007199254740993\nx: 0.5\n"
    f = check(Rec(9007199254740993, 0.5).serialize_yaml() == big, 1, f)
    f = check(rec_text(big) == big, 2, f)
    f = check(rec_text("id: -9223372036854775808\nx: 1\n") == "id: -9223372036854775808\nx: 1\n", 3, f)
    # A fraction or an out-of-range number is not an Int.
    f = check(rec_text("id: 1.5\nx: 1\n") == "ERR field 'id': expected an integer", 4, f)
    f = check(rec_text("id: 9223372036854775808\nx: 1\n") == "ERR field 'id': integer out of range", 5, f)
    f = check(rec_text("id: 1e30\nx: 1\n") == "ERR field 'id': integer out of range", 6, f)
    f = check(rec_text("id: .inf\nx: 1\n") == "ERR field 'id': expected an integer", 7, f)
    f = check(rec_text("id: .nan\nx: 1\n") == "ERR field 'id': expected an integer", 8, f)
    # An integral number in another form is an Int.
    f = check(rec_text("id: 2.0\nx: 1\n") == "id: 2\nx: 1\n", 9, f)
    f = check(rec_text("id: 1e3\nx: 1\n") == "id: 1000\nx: 1\n", 10, f)
    f = check(rec_text("id: +7\nx: 1\n") == "id: 7\nx: 1\n", 11, f)
    # Floats: the shortest text that reads back exactly.
    f = check(Rec(1, 3.14159265358979).serialize_yaml() == "id: 1\nx: 3.14159265358979\n", 12, f)
    f = check(Rec(1, 0.1).serialize_yaml() == "id: 1\nx: 0.1\n", 13, f)
    f = check(Rec(1, 1234567.0).serialize_yaml() == "id: 1\nx: 1234567\n", 14, f)
    f = check(rec_text("id: 1\nx: 2.718281828459045\n") == "id: 1\nx: 2.718281828459045\n", 15, f)
    # NaN and infinity in YAML's own spelling, and read back.
    Float: zero = 0.0
    f = check(Rec(1, zero / zero).serialize_yaml() == "id: 1\nx: .nan\n", 16, f)
    f = check(Rec(1, 1.0 / zero).serialize_yaml() == "id: 1\nx: .inf\n", 17, f)
    f = check(Rec(1, -1.0 / zero).serialize_yaml() == "id: 1\nx: -.inf\n", 18, f)
    f = check(rec_text("id: 1\nx: .nan\n") == "id: 1\nx: .nan\n", 19, f)
    f = check(rec_text("id: 1\nx: -.Inf\n") == "id: 1\nx: -.inf\n", 20, f)
    # strtod's own spellings are strings, as in YAML.
    f = check(named_text("s: inf\n") == "s: \"inf\"\n", 21, f)
    f = check(named_text("s: nan\n") == "s: \"nan\"\n", 22, f)
    f = check(core.strings.starts_with(rec_text("id: 1\nx: infinity\n"), "ERR"), 23, f)
    # Bytes: integers from 0 to 255.
    f = check(small_text("b: 255\n") == "b: 255\n", 24, f)
    f = check(small_text("b: 256\n") == "ERR field 'b': expected an integer from 0 to 255", 25, f)
    f = check(small_text("b: -1\n") == "ERR field 'b': expected an integer from 0 to 255", 26, f)
    f = check(small_text("b: 2.5\n") == "ERR field 'b': expected an integer from 0 to 255", 27, f)
    # A number keeps the text it was written with.
    f = check(number_text("n: 1.5e-7\n") == "1.5e-7", 28, f)
    f = check(number_text("n: 9007199254740993\n") == "9007199254740993", 29, f)
    f = check(number_text("n: \"12\"\n") == "", 30, f)
    io.console.println("yaml numbers: " + (f as String))
    return f
