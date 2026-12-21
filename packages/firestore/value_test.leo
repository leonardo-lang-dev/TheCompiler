# packages/firestore/value_test.leo — gcp.firestore.value correctness.
# Hermetic: no network, no Firestore emulator — pure encode/decode
# round-trips plus the wire-format quirks (int-as-string, missing
# values/fields on empty array/map) checked against literal wire JSON.
module tests.firestore_value_test

import core.testing
import core.json
import core.datatype.HashMap
import gcp.firestore.value as value

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Scalars: encode, then decode the parsed wire text back ──────────
    t.assert_eq_string("null encodes", value.encode(value.fv_null()), "{\"nullValue\":null}")
    t.assert_eq_string("bool true encodes", value.encode(value.fv_bool(true)), "{\"booleanValue\":true}")
    t.assert_eq_string("bool false encodes", value.encode(value.fv_bool(false)), "{\"booleanValue\":false}")

    # integerValue is a JSON STRING on the wire, not a bare number.
    t.assert_eq_string("int encodes as a wire string", value.encode(value.fv_int(42)), "{\"integerValue\":\"42\"}")
    t.assert_eq_string("negative int encodes as a wire string", value.encode(value.fv_int(0 - 7)), "{\"integerValue\":\"-7\"}")

    t.assert_eq_string("string encodes with JSON escaping", value.encode(value.fv_string("a\"b")), "{\"stringValue\":\"a\\\"b\"}")
    t.assert_eq_string("reference encodes", value.encode(value.fv_reference("projects/p/databases/(default)/documents/c/d")), "{\"referenceValue\":\"projects/p/databases/(default)/documents/c/d\"}")
    t.assert_eq_string("timestamp encodes verbatim", value.encode(value.fv_timestamp("2023-01-01T00:00:00.000000Z")), "{\"timestampValue\":\"2023-01-01T00:00:00.000000Z\"}")

    # bytesValue: base64 of [0x01, 0x02, 0x03] is "AQID".
    Array(Byte): raw_bytes = [1 as Byte, 2 as Byte, 3 as Byte]
    t.assert_eq_string("bytes encodes as base64", value.encode(value.fv_bytes(raw_bytes)), "{\"bytesValue\":\"AQID\"}")

    t.assert_eq_string("geopoint encodes", value.encode(value.fv_geopoint(45.5, 0.0 - 122.25)), "{\"geoPointValue\":{\"latitude\":45.5,\"longitude\":-122.25}}")

    # ── Round-trip through the parser for every scalar variant ──────────
    round_trip_check(t, "null", value.fv_null())
    round_trip_check(t, "bool", value.fv_bool(true))
    round_trip_check(t, "int", value.fv_int(1234567))
    round_trip_check(t, "double", value.fv_double(3.5))
    round_trip_check(t, "string", value.fv_string("hello, firestore"))
    round_trip_check(t, "bytes", value.fv_bytes(raw_bytes))
    round_trip_check(t, "timestamp", value.fv_timestamp("2024-06-01T12:30:00.000000Z"))
    round_trip_check(t, "reference", value.fv_reference("projects/p/databases/(default)/documents/c/d"))
    round_trip_check(t, "geopoint", value.fv_geopoint(1.5, 2.5))

    # ── Array: empty array omits "values" on the wire, still round-trips ─
    Array(FirestoreValue): empty_items = []
    FirestoreValue: empty_arr = value.fv_array(empty_items)
    t.assert_eq_string("empty array omits 'values'", value.encode(empty_arr), "{\"arrayValue\":{\"values\":[]}}")
    round_trip_check(t, "empty array", empty_arr)

    match core.json.parse("{\"arrayValue\":{}}")
        Err(e: JsonError) => t.assert_true("parses arrayValue with no 'values' key", false)
        Ok(j: JsonValue) =>
            match value.decode(j)
                Err(e: FirestoreValueError) => t.assert_true("decodes arrayValue with no 'values' key (" + e.message + ")", false)
                Ok(v: FirestoreValue) => t.assert_eq_int("arrayValue with no 'values' key decodes to 0 items", v.as_array().len(), 0)

    Array(FirestoreValue): items = [value.fv_int(1), value.fv_string("two"), value.fv_bool(true)]
    FirestoreValue: arr = value.fv_array(items)
    round_trip_check(t, "mixed array", arr)
    match core.json.parse(value.encode(arr))
        Err(e: JsonError) => t.assert_true("mixed array re-parses", false)
        Ok(j: JsonValue) =>
            match value.decode(j)
                Err(e: FirestoreValueError) => t.assert_true("mixed array re-decodes (" + e.message + ")", false)
                Ok(v: FirestoreValue) =>
                    Array(FirestoreValue): got_items = v.as_array()
                    t.assert_eq_int("mixed array has 3 items", got_items.len(), 3)
                    match got_items.len() > 1
                        true =>
                            FirestoreValue: second = got_items.get(1)
                            t.assert_eq_string("mixed array element 1 is 'two'", second.as_string(), "two")
                        false => t.assert_true("mixed array element 1 present", false)

    # ── Map: empty map omits "fields" on the wire, still round-trips ────
    HashMap(String, FirestoreValue): empty_fields = value.new_map()
    FirestoreValue: empty_map_val = value.fv_map(empty_fields)
    t.assert_eq_string("empty map omits 'fields'", value.encode(empty_map_val), "{\"mapValue\":{\"fields\":{}}}")
    round_trip_check(t, "empty map", empty_map_val)

    match core.json.parse("{\"mapValue\":{}}")
        Err(e: JsonError) => t.assert_true("parses mapValue with no 'fields' key", false)
        Ok(j: JsonValue) =>
            match value.decode(j)
                Err(e: FirestoreValueError) => t.assert_true("decodes mapValue with no 'fields' key (" + e.message + ")", false)
                Ok(v: FirestoreValue) => t.assert_eq_int("mapValue with no 'fields' key decodes to 0 entries", v.as_map().len(), 0)

    HashMap(String, FirestoreValue): fields = value.new_map()
    fields.set("name", value.fv_string("Ada"))
    fields.set("age", value.fv_int(36))
    FirestoreValue: nested_map = value.fv_map(fields)
    round_trip_check(t, "nested map", nested_map)
    match nested_map.map_get("name")
        Some(nv: FirestoreValue) => t.assert_eq_string("nested map map_get('name')", nv.as_string(), "Ada")
        None => t.assert_true("nested map map_get('name') present", false)

    # A map inside an array inside a map — exercises real recursion, not
    # just one level.
    Array(FirestoreValue): nested_items = [nested_map, value.fv_int(0)]
    HashMap(String, FirestoreValue): outer_fields = value.new_map()
    outer_fields.set("people", value.fv_array(nested_items))
    FirestoreValue: deep = value.fv_map(outer_fields)
    round_trip_check(t, "deeply nested map/array", deep)

    # ── Ownership: constructor arguments are cloned, never aliased ──────
    # docs/ownership.md §5 — a named-variable constructor argument is
    # deep-cloned. Mutate the source AFTER constructing, and confirm the
    # constructed FirestoreValue kept its own independent copy.
    HashMap(String, FirestoreValue): src_fields = value.new_map()
    src_fields.set("k", value.fv_string("original"))
    FirestoreValue: cloned = value.fv_map(src_fields)
    src_fields.set("k", value.fv_string("mutated-after"))
    src_fields.set("new-key", value.fv_string("added-after"))
    match cloned.map_get("k")
        Some(kv: FirestoreValue) => t.assert_eq_string("fv_map clones its HashMap argument (mutation after construction is invisible)", kv.as_string(), "original")
        None => t.assert_true("fv_map clones its HashMap argument", false)
    t.assert_eq_int("fv_map's clone did not gain the post-construction key", cloned.as_map().len(), 1)

    String: src_str = "before"
    FirestoreValue: cloned_str = value.fv_string(src_str)
    src_str = "after"
    t.assert_eq_string("fv_string clones its String argument", cloned_str.as_string(), "before")

    # ── Regression: as_array()/as_map()/as_string() must not expose a
    # value the caller's own field-teardown can free out from under us.
    # A COMPILER bug (see docs/gcp-firestore-design.md's "Known compiler
    # limitation") means a bare `return <pointer field>` accessor hands
    # the caller something the caller's OWN codegen treats as freshly
    # owned — adopted and later freed on that caller's frame teardown,
    # destroying the field this instance still holds. Passing a
    # FirestoreValue through a plain (non-sync) function call and then
    # reusing the ORIGINAL variable afterward is what actually triggers
    # it (calling `.encode()` internally calls `.as_array()`/`.as_string()`
    # on its parameter) — found via a standalone minimal repro during
    # development (not committed; see the design doc for the write-up).
    # `value.leo`'s accessors now defensively return independent copies
    # specifically so this passes.
    Array(FirestoreValue): reuse_items = [value.fv_int(1), value.fv_string("two"), value.fv_bool(true)]
    FirestoreValue: reuse_arr = value.fv_array(reuse_items)
    round_trip_check(t, "reuse array before further use", reuse_arr)
    t.assert_eq_string("array survives a prior function call using its accessors", value.encode(reuse_arr), "{\"arrayValue\":{\"values\":[{\"integerValue\":\"1\"},{\"stringValue\":\"two\"},{\"booleanValue\":true}]}}")
    Array(FirestoreValue): reuse_got = reuse_arr.as_array()
    t.assert_eq_int("array still has all 3 elements after reuse", reuse_got.len(), 3)
    match reuse_got.len() > 1
        true =>
            FirestoreValue: reuse_second = reuse_got.get(1)
            t.assert_eq_string("array's 2nd element still reads correctly after reuse", reuse_second.as_string(), "two")
        false => t.assert_true("array's 2nd element present after reuse", false)

    t.print_summary("gcp.firestore.value")
    return t.failed

sync fn round_trip_check(t: TestReport, label: String, v: FirestoreValue) -> ()
    String: wire = value.encode(v)
    match core.json.parse(wire)
        Err(e: JsonError) => t.assert_true(label + ": encoded wire form re-parses as JSON (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match value.decode(j)
                Err(e: FirestoreValueError) => t.assert_true(label + ": decodes back (" + e.message + ")", false)
                Ok(v2: FirestoreValue) => t.assert_eq_string(label + ": re-encodes identically after round-trip", value.encode(v2), wire)
    return ()
