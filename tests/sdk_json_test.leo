module tests.sdk_json_test

import core.json
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── scalars ──────────────────────────────────────────────────────────────
    match core.json.parse("null")
        Ok(v: JsonValue) => t.assert_true("null is_null", v.is_null())
        Err(e: JsonError) => t.assert_true("null parse failed: " + e.message, false)

    match core.json.parse("true")
        Ok(v: JsonValue) =>
            t.assert_true("true is_bool", v.is_bool())
            t.assert_eq_bool("true value", v.as_bool(), true)
        Err(e: JsonError) => t.assert_true("true parse failed", false)

    match core.json.parse("false")
        Ok(v: JsonValue) => t.assert_eq_bool("false value", v.as_bool(), false)
        Err(e: JsonError) => t.assert_true("false parse failed", false)

    match core.json.parse("42")
        Ok(v: JsonValue) =>
            t.assert_true("42 is_number", v.is_number())
            t.assert_eq_float("42 value", v.as_number(), 42.0, 0.0001)
        Err(e: JsonError) => t.assert_true("42 parse failed", false)

    match core.json.parse("-3.5")
        Ok(v: JsonValue) => t.assert_eq_float("-3.5 value", v.as_number(), -3.5, 0.0001)
        Err(e: JsonError) => t.assert_true("-3.5 parse failed", false)

    match core.json.parse("1.5e2")
        Ok(v: JsonValue) => t.assert_eq_float("1.5e2 value", v.as_number(), 150.0, 0.0001)
        Err(e: JsonError) => t.assert_true("1.5e2 parse failed", false)

    match core.json.parse("\"hello\"")
        Ok(v: JsonValue) =>
            t.assert_true("string is_string", v.is_string())
            match v.as_string()
                Some(s: String) => t.assert_eq_string("string value", s, "hello")
                None => t.assert_true("string as_string returned None", false)
        Err(e: JsonError) => t.assert_true("string parse failed", false)

    match core.json.parse("\"a\\nb\\tc\\\"d\"")
        Ok(v: JsonValue) =>
            match v.as_string()
                Some(s: String) => t.assert_eq_string("escape sequences", s, "a\nb\tc\"d")
                None => t.assert_true("escape as_string returned None", false)
        Err(e: JsonError) => t.assert_true("escape parse failed", false)

    # ── arrays ───────────────────────────────────────────────────────────────
    match core.json.parse("[1, 2, 3]")
        Ok(v: JsonValue) =>
            t.assert_true("array is_array", v.is_array())
            t.assert_eq_int("array len", v.len(), 3)
            match v.at(0)
                Some(e: JsonValue) => t.assert_eq_float("array[0]", e.as_number(), 1.0, 0.0001)
                None => t.assert_true("array[0] missing", false)
            match v.at(2)
                Some(e: JsonValue) => t.assert_eq_float("array[2]", e.as_number(), 3.0, 0.0001)
                None => t.assert_true("array[2] missing", false)
            match v.at(99)
                Some(e: JsonValue) => t.assert_true("array[99] should be None", false)
                None => t.assert_true("array[99] correctly None", true)
        Err(e: JsonError) => t.assert_true("array parse failed", false)

    match core.json.parse("[]")
        Ok(v: JsonValue) =>
            t.assert_true("empty array is_array", v.is_array())
            t.assert_eq_int("empty array len", v.len(), 0)
        Err(e: JsonError) => t.assert_true("empty array parse failed", false)

    match core.json.parse("[1, \"two\", true, null, [4, 5]]")
        Ok(v: JsonValue) =>
            t.assert_eq_int("mixed array len", v.len(), 5)
            match v.at(4)
                Some(e: JsonValue) =>
                    t.assert_true("nested array is_array", e.is_array())
                    t.assert_eq_int("nested array len", e.len(), 2)
                None => t.assert_true("nested array missing", false)
        Err(e: JsonError) => t.assert_true("mixed array parse failed", false)

    # ── objects ──────────────────────────────────────────────────────────────
    match core.json.parse("{\"name\": \"Alice\", \"age\": 30}")
        Ok(v: JsonValue) =>
            t.assert_true("object is_object", v.is_object())
            t.assert_eq_int("object len", v.len(), 2)
            match v.get("name")
                Some(nv: JsonValue) =>
                    match nv.as_string()
                        Some(s: String) => t.assert_eq_string("object.name", s, "Alice")
                        None => t.assert_true("object.name as_string None", false)
                None => t.assert_true("object.name missing", false)
            match v.get("age")
                Some(av: JsonValue) => t.assert_eq_float("object.age", av.as_number(), 30.0, 0.0001)
                None => t.assert_true("object.age missing", false)
            match v.get("nonexistent")
                Some(x: JsonValue) => t.assert_true("object.nonexistent should be None", false)
                None => t.assert_true("object.nonexistent correctly None", true)
            Array(String): ks = v.keys()
            t.assert_eq_int("object keys count", ks.len(), 2)
            t.assert_eq_string("object keys[0]", ks.get(0), "name")
        Err(e: JsonError) => t.assert_true("object parse failed", false)

    match core.json.parse("{}")
        Ok(v: JsonValue) =>
            t.assert_true("empty object is_object", v.is_object())
            t.assert_eq_int("empty object len", v.len(), 0)
        Err(e: JsonError) => t.assert_true("empty object parse failed", false)

    # ── nested structures ────────────────────────────────────────────────────
    String: nested_doc = "{\"users\": [{\"id\": 1, \"active\": true}, {\"id\": 2, \"active\": false}], \"count\": 2}"
    match core.json.parse(nested_doc)
        Ok(v: JsonValue) =>
            match v.get("users")
                Some(users: JsonValue) =>
                    t.assert_eq_int("nested users len", users.len(), 2)
                    match users.at(0)
                        Some(u0: JsonValue) =>
                            match u0.get("id")
                                Some(idv: JsonValue) => t.assert_eq_float("nested users[0].id", idv.as_number(), 1.0, 0.0001)
                                None => t.assert_true("nested users[0].id missing", false)
                        None => t.assert_true("nested users[0] missing", false)
                None => t.assert_true("nested users missing", false)
            match v.get("count")
                Some(cv: JsonValue) => t.assert_eq_float("nested count", cv.as_number(), 2.0, 0.0001)
                None => t.assert_true("nested count missing", false)
        Err(e: JsonError) => t.assert_true("nested doc parse failed: " + e.message, false)

    # ── whitespace tolerance ─────────────────────────────────────────────────
    match core.json.parse("  {  \"a\"  :  1  ,  \"b\"  :  2  }  ")
        Ok(v: JsonValue) => t.assert_eq_int("whitespace object len", v.len(), 2)
        Err(e: JsonError) => t.assert_true("whitespace parse failed", false)

    # ── error paths ──────────────────────────────────────────────────────────
    match core.json.parse("")
        Ok(v: JsonValue) => t.assert_true("empty input should fail", false)
        Err(e: JsonError) => t.assert_true("empty input correctly failed", true)

    match core.json.parse("{invalid}")
        Ok(v: JsonValue) => t.assert_true("malformed object should fail", false)
        Err(e: JsonError) => t.assert_true("malformed object correctly failed", true)

    match core.json.parse("[1, 2,")
        Ok(v: JsonValue) => t.assert_true("truncated array should fail", false)
        Err(e: JsonError) => t.assert_true("truncated array correctly failed", true)

    match core.json.parse("{\"a\": 1} trailing garbage")
        Ok(v: JsonValue) => t.assert_true("trailing garbage should fail", false)
        Err(e: JsonError) => t.assert_true("trailing garbage correctly failed", true)

    match core.json.parse("nul")
        Ok(v: JsonValue) => t.assert_true("truncated literal should fail", false)
        Err(e: JsonError) => t.assert_true("truncated literal correctly failed", true)

    t.print_summary("core.json")
    return t.failed
