module tests.sdk_json_value_field_test

# A `JsonValue` inside a record goes through the native JSON codec as the
# JSON it holds, not as its internal layout (`tag`, `bool_val`, ...).
# Until 0.5.1, `.serialize_json()` wrote that layout, and decoding real
# JSON into a `JsonValue` field failed with "field 'tag': missing field"
# (reported by a user team: an arbitrary JSON Schema inside a typed LLM request
# body). Covers a `JsonValue` field, `Option(JsonValue)` (Some and None),
# `Array(JsonValue)`, a record nesting one, scalars and `null` as the
# value, `JsonValue`'s own `.serialize_json()` / `.deserialize_json_string`
# / `.deserialize_json`, and the round trip. Run under valgrind by
# tests/valgrind_sweep.sh: the decoded copies must be owned and freed.
# Returns 0, or the first failing check.

import core.json as json
import io.console

type Envelope(model: String, response_format: JsonValue)
type Maybe(name: String, extra: Option(JsonValue))
type Batch(items: Array(JsonValue))
type Outer(id: Int, env: Envelope)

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

fn env_text(text: String) -> String
    match Envelope.deserialize_json_string(text)
        Ok(e: Envelope) => return e.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn maybe_text(text: String) -> String
    match Maybe.deserialize_json_string(text)
        Ok(m: Maybe) => return m.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn batch_text(text: String) -> String
    match Batch.deserialize_json_string(text)
        Ok(b: Batch) => return b.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn outer_text(text: String) -> String
    match Outer.deserialize_json_string(text)
        Ok(o: Outer) => return o.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

fn value_text(text: String) -> String
    match JsonValue.deserialize_json_string(text)
        Ok(v: JsonValue) => return v.serialize_json()
        Err(err: JsonError) => return "ERR " + err.message

# A copy taken from an existing value, printed through core.json itself.
fn copy_text(v: JsonValue) -> String
    match JsonValue.deserialize_json(v)
        Ok(c: JsonValue) => return json.stringify(c)
        Err(err: JsonError) => return "ERR " + err.message

fn run() -> Int
    String: schema_text = "{\"type\":\"object\",\"required\":[\"a\"],\"n\":[1,2.5,true,null,\"x\"]}"
    JsonValue: schema = parsed(schema_text)
    Int: f = 0
    # The value itself.
    f = check(schema.serialize_json() == schema_text, 1, f)
    # As a field: written verbatim.
    f = check(Envelope("m", schema).serialize_json() == "{\"model\":\"m\",\"response_format\":" + schema_text + "}", 2, f)
    # Read from any JSON value, and the round trip is the identity.
    String: body = "{\"model\":\"m\",\"response_format\":" + schema_text + "}"
    f = check(env_text(body) == body, 3, f)
    f = check(env_text("{\"model\":\"m\",\"response_format\":42}") == "{\"model\":\"m\",\"response_format\":42}", 4, f)
    f = check(env_text("{\"model\":\"m\",\"response_format\":\"s\"}") == "{\"model\":\"m\",\"response_format\":\"s\"}", 5, f)
    f = check(env_text("{\"model\":\"m\",\"response_format\":null}") == "{\"model\":\"m\",\"response_format\":null}", 6, f)
    f = check(env_text("{\"model\":\"m\",\"response_format\":[1,{\"k\":[]}]}") == "{\"model\":\"m\",\"response_format\":[1,{\"k\":[]}]}", 7, f)
    # A missing member is still an error.
    f = check(env_text("{\"model\":\"m\"}") != "{\"model\":\"m\",\"response_format\":null}", 8, f)
    # Option(JsonValue): Some is the JSON, None is null.
    f = check(Maybe("a", Some(schema)).serialize_json() == "{\"name\":\"a\",\"extra\":" + schema_text + "}", 9, f)
    f = check(Maybe("a", None).serialize_json() == "{\"name\":\"a\",\"extra\":null}", 10, f)
    f = check(maybe_text("{\"name\":\"b\",\"extra\":{\"z\":1}}") == "{\"name\":\"b\",\"extra\":{\"z\":1}}", 11, f)
    # Array(JsonValue).
    f = check(batch_text("{\"items\":[{\"a\":1},[2],\"three\",null]}") == "{\"items\":[{\"a\":1},[2],\"three\",null]}", 12, f)
    # Nested one level down.
    String: outer = "{\"id\":7,\"env\":{\"model\":\"q\",\"response_format\":{\"deep\":{\"er\":[true]}}}}"
    f = check(outer_text(outer) == outer, 13, f)
    # JsonValue's own static decoders.
    f = check(value_text("[1,\"two\"]") == "[1,\"two\"]", 14, f)
    f = check(copy_text(schema) == schema_text, 15, f)
    io.console.println("json value field: " + (f as String))
    return f
