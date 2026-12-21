# gcp.firestore.value — FirestoreValue: Firestore's typed document-field
# wire format (https://cloud.google.com/firestore/docs/reference/rest/v1/Value),
# and its JSON encode/decode. Pure marshaling, no socket I/O — mirrors
# db.postgres.message's/s3.sigv4's own "wire framing, no transport" split.
#
# One flat tagged interface for every Value variant (null/boolean/integer/
# double/string/bytes/timestamp/reference/geoPoint/array/map) — same shape
# as core.json.JsonValue, which this module leans on directly: encoding
# produces the wire JSON TEXT by plain string concatenation (core.json has
# no public tree-BUILDER API — only parse()/stringify() and read-only
# accessors are public, see that module's own header comment on why
# make_string/make_array/make_object stayed unexported), and decoding
# walks an already-parsed core.json.JsonValue tree via its public
# .get()/.as_string()/.as_number() accessors — exactly net.rest's own
# core.json.parse()-then-walk idiom.
#
# Wire quirks handled here, not left for callers to trip over:
#   - integerValue is a JSON STRING on the wire ("123", not 123) — every
#     other JSON library has the same int64-precision workaround, this is
#     not Firestore-specific.
#   - bytesValue is standard (padded) base64, not base64url.
#   - arrayValue/mapValue may omit their own "values"/"fields" key
#     entirely when empty, rather than sending an empty array/object —
#     decode treats a missing key as the empty case, not a parse error.
#
# Field-bag representation: HashMap(String, FirestoreValue), both for a
# mapValue's own nested fields and (via gcp.firestore.document) a whole
# Document's top-level fields — a Firestore document IS naturally a
# HashMap(String, FirestoreValue), not a fixed schema, so this is the one
# genuinely-generic-collection case core.datatype.HashMap exists for.
module gcp.firestore.value

import core.json
import core.strings
import core.bytes
import core.datatype.HashMap
import crypto.hashing
import crypto.encoding

const Int: FV_NULL = 0
const Int: FV_BOOL = 1
const Int: FV_INT = 2
const Int: FV_DOUBLE = 3
const Int: FV_STRING = 4
const Int: FV_BYTES = 5
const Int: FV_TIMESTAMP = 6
const Int: FV_REFERENCE = 7
const Int: FV_GEOPOINT = 8
const Int: FV_ARRAY = 9
const Int: FV_MAP = 10

type FirestoreValueError(message: String)

# `double_val` doubles as geoPoint's latitude (`lng` is the only field
# that exists purely for geoPoint) — trims the field count to 8, the same
# order of magnitude as JsonValue's own 7, rather than a separate lat/lng
# pair plus an unused double_val on every non-geoPoint variant.
public interface FirestoreValue
    Int: tag
    Bool: bool_val
    Int: int_val
    Float: double_val
    Float: lng
    String: str_val
    Array(FirestoreValue): arr_val
    HashMap(String, FirestoreValue): map_val

    public sync fn is_null() -> Bool
        return tag == FV_NULL

    public sync fn is_bool() -> Bool
        return tag == FV_BOOL

    public sync fn is_int() -> Bool
        return tag == FV_INT

    public sync fn is_double() -> Bool
        return tag == FV_DOUBLE

    public sync fn is_string() -> Bool
        return tag == FV_STRING

    public sync fn is_bytes() -> Bool
        return tag == FV_BYTES

    public sync fn is_timestamp() -> Bool
        return tag == FV_TIMESTAMP

    public sync fn is_reference() -> Bool
        return tag == FV_REFERENCE

    public sync fn is_geopoint() -> Bool
        return tag == FV_GEOPOINT

    public sync fn is_array() -> Bool
        return tag == FV_ARRAY

    public sync fn is_map() -> Bool
        return tag == FV_MAP

    # false/0/0.0/"" if this value isn't the matching variant — check the
    # is_x() predicate first if that distinction matters, same leniency
    # contract as core.json.JsonValue.as_bool()/as_number().
    public sync fn as_bool() -> Bool
        return bool_val

    public sync fn as_int() -> Int
        return int_val

    public sync fn as_double() -> Float
        return double_val

    # Bare field passthrough — safe. A compiler bug used to mean a method
    # whose body is `return <pointer-typed field>` handed the caller a
    # value the caller's own codegen treated as freshly owned (adopted,
    # later freed on frame teardown, destroying the field this instance
    # still holds). Fixed at the source in codegen.rs's gen_return: a
    # bare `return <field>` is now recognized as a field-passthrough and
    # skipped past the adopt/escape path, the same way `return <param>`
    # already was. See docs/gcp-firestore-design.md for the history.
    public sync fn as_string() -> String
        return str_val

    # bytesValue's wire form is base64 text, decoded here on demand
    # rather than eagerly at parse time — most callers of a document with
    # a bytes field want the raw bytes exactly once, not the base64
    # string form at all. Already a fresh allocation (from_base64 builds
    # its own Array(Byte)), not a bare field return — unaffected by the
    # bug documented above.
    public sync fn as_bytes() -> Array(Byte)
        return crypto.encoding.from_base64(str_val)

    public sync fn as_array() -> Array(FirestoreValue)
        return arr_val

    public sync fn as_map() -> HashMap(String, FirestoreValue)
        return map_val

    public sync fn latitude() -> Float
        return double_val

    public sync fn longitude() -> Float
        return lng

    public sync fn map_get(key: String) -> Option(FirestoreValue)
        return map_val.get(key)

    public sync fn map_keys() -> Array(String)
        return map_val.key_list()

# ── Construction ─────────────────────────────────────────────────────────
#
# Every field here is a NAMED VARIABLE at the constructor-argument
# position (the parameter itself, or a fresh literal built in this same
# frame) — per docs/ownership.md §5, a named-variable constructor argument
# is deep-cloned, so each caller's own copy of a String/Array it passes in
# stays theirs, untouched, after these return. See value_test.leo's own
# "constructor clones, doesn't alias" case for a concrete regression check
# of exactly this contract.

public fn new_map() -> HashMap(String, FirestoreValue)
    return HashMap(hasher: fn(k) => crypto.hashing.hash_str(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

public fn fv_null() -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_NULL, false, 0, 0.0, 0.0, "", no_arr, new_map())

public fn fv_bool(b: Bool) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_BOOL, b, 0, 0.0, 0.0, "", no_arr, new_map())

public fn fv_int(i: Int) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_INT, false, i, 0.0, 0.0, "", no_arr, new_map())

public fn fv_double(d: Float) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_DOUBLE, false, 0, d, 0.0, "", no_arr, new_map())

public fn fv_string(s: String) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_STRING, false, 0, 0.0, 0.0, s, no_arr, new_map())

public fn fv_bytes(b: Array(Byte)) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_BYTES, false, 0, 0.0, 0.0, crypto.encoding.to_base64(b), no_arr, new_map())

# `rfc3339`: Firestore's own required form, e.g.
# "2023-01-01T00:00:00.000000Z" — this module does not validate or
# reformat it, just carries it through verbatim (see README.md's scope
# note: no core.datetime <-> RFC3339 formatter exists yet).
public fn fv_timestamp(rfc3339: String) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_TIMESTAMP, false, 0, 0.0, 0.0, rfc3339, no_arr, new_map())

# `resource_name`: full form, e.g.
# "projects/P/databases/(default)/documents/coll/doc".
public fn fv_reference(resource_name: String) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_REFERENCE, false, 0, 0.0, 0.0, resource_name, no_arr, new_map())

public fn fv_geopoint(lat: Float, lng: Float) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_GEOPOINT, false, 0, lat, lng, "", no_arr, new_map())

public fn fv_array(items: Array(FirestoreValue)) -> FirestoreValue
    return FirestoreValue(FV_ARRAY, false, 0, 0.0, 0.0, "", items, new_map())

public fn fv_map(m: HashMap(String, FirestoreValue)) -> FirestoreValue
    Array(FirestoreValue): no_arr = []
    return FirestoreValue(FV_MAP, false, 0, 0.0, 0.0, "", no_arr, m)

# ── Encode: FirestoreValue -> wire JSON text ───────────────────────────────

fn bool_str(b: Bool) -> String
    match b
        true => return "true"
        false => return "false"

# Chained binary equality checks, not a multi-arm `match v.tag: FV_NULL
# => ...; FV_BOOL => ...` — a bare uppercase identifier in an arm
# position has no confirmed precedent anywhere else in this SDK as a
# "compare against this named constant" pattern (every existing multi-arm
# Int match uses literal numbers, e.g. db.postgres.message's field_type
# dispatch), and nothing rules out the parser instead treating it as a
# fresh variable-binding pattern that matches unconditionally — the
# is_null()/is_bool()/... chain below is the same proven idiom
# core.json.stringify uses for its own tag dispatch.
public fn encode(v: FirestoreValue) -> String
    match v.is_null()
        true => return "{\"nullValue\":null}"
        false => ()
    match v.is_bool()
        true => return "{\"booleanValue\":" + bool_str(v.as_bool()) + "}"
        false => ()
    match v.is_int()
        true => return "{\"integerValue\":\"" + (v.as_int() as String) + "\"}"
        false => ()
    match v.is_double()
        true => return "{\"doubleValue\":" + (v.as_double() as String) + "}"
        false => ()
    match v.is_string()
        true => return "{\"stringValue\":\"" + core.json.escape_string(v.as_string()) + "\"}"
        false => ()
    match v.is_bytes()
        true => return "{\"bytesValue\":\"" + v.as_string() + "\"}"
        false => ()
    match v.is_timestamp()
        true => return "{\"timestampValue\":\"" + core.json.escape_string(v.as_string()) + "\"}"
        false => ()
    match v.is_reference()
        true => return "{\"referenceValue\":\"" + core.json.escape_string(v.as_string()) + "\"}"
        false => ()
    match v.is_geopoint()
        true => return "{\"geoPointValue\":{\"latitude\":" + (v.latitude() as String) + ",\"longitude\":" + (v.longitude() as String) + "}}"
        false => ()
    match v.is_array()
        true => return "{\"arrayValue\":{\"values\":[" + encode_array_items(v.as_array()) + "]}}"
        false => ()
    match v.is_map()
        true => return "{\"mapValue\":{\"fields\":{" + encode_fields(v.as_map()) + "}}}"
        false => ()
    return "{\"nullValue\":null}"

fn encode_array_items(items: Array(FirestoreValue)) -> String
    String: out = ""
    Int: i = 0
    Int: n = items.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        out = out + encode(items.get(i))
        i = i + 1
    return out

# Renders a field bag's INNER body — `{"key":<Value JSON>, ...}` without
# the enclosing braces — shared by mapValue's own encoding above and by
# gcp.firestore.document's top-level Document "fields" body, since both
# are the exact same HashMap(String, FirestoreValue) -> wire-object
# rendering.
public fn encode_fields(fields: HashMap(String, FirestoreValue)) -> String
    String: out = ""
    Array(String): ks = fields.key_list()
    Int: i = 0
    Int: n = ks.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        String: k = ks.get(i)
        match fields.get(k)
            Some(fv: FirestoreValue) =>
                out = out + "\"" + core.json.escape_string(k) + "\":" + encode(fv)
            None => ()
        i = i + 1
    return out

# ── Decode: parsed wire JSON tree -> FirestoreValue ────────────────────────
#
# Tries each of the eleven known wrapper keys in turn — Firestore's own
# Value message is itself a oneof, so exactly one is ever present on a
# well-formed response. `j.get("nullValue")` correctly returns Some(...)
# even though the wrapped value's own tag is JSON_NULL (Some wraps the
# JsonValue node, not its truthiness) — so the null case is not a special
# case here at all.

public fn decode(j: JsonValue) -> Result(FirestoreValue)
    match j.get("nullValue")
        Some(x: JsonValue) => return Ok(fv_null())
        None => ()
    match j.get("booleanValue")
        Some(x: JsonValue) => return Ok(fv_bool(x.as_bool()))
        None => ()
    match j.get("integerValue")
        Some(x: JsonValue) => return decode_int_value(x)
        None => ()
    match j.get("doubleValue")
        Some(x: JsonValue) => return Ok(fv_double(x.as_number()))
        None => ()
    match j.get("stringValue")
        Some(x: JsonValue) =>
            match x.as_string()
                Some(s: String) => return Ok(fv_string(s))
                None => return Err(FirestoreValueError(message: "stringValue must be a JSON string"))
        None => ()
    match j.get("bytesValue")
        Some(x: JsonValue) => return decode_bytes_value(x)
        None => ()
    match j.get("timestampValue")
        Some(x: JsonValue) =>
            match x.as_string()
                Some(s: String) => return Ok(fv_timestamp(s))
                None => return Err(FirestoreValueError(message: "timestampValue must be a JSON string"))
        None => ()
    match j.get("referenceValue")
        Some(x: JsonValue) =>
            match x.as_string()
                Some(s: String) => return Ok(fv_reference(s))
                None => return Err(FirestoreValueError(message: "referenceValue must be a JSON string"))
        None => ()
    match j.get("geoPointValue")
        Some(x: JsonValue) => return decode_geopoint(x)
        None => ()
    match j.get("arrayValue")
        Some(x: JsonValue) => return decode_array(x)
        None => ()
    match j.get("mapValue")
        Some(x: JsonValue) => return decode_map(x)
        None => ()
    return Err(FirestoreValueError(message: "unrecognized Firestore Value: no known value-type key present"))

fn decode_int_value(x: JsonValue) -> Result(FirestoreValue)
    match x.as_string()
        None => return Err(FirestoreValueError(message: "integerValue must be a JSON string"))
        Some(s: String) =>
            Int: iv = (s as Int) otherwise 0
            return Ok(fv_int(iv))

fn decode_bytes_value(x: JsonValue) -> Result(FirestoreValue)
    match x.as_string()
        None => return Err(FirestoreValueError(message: "bytesValue must be a JSON string"))
        Some(s: String) => return Ok(fv_bytes(crypto.encoding.from_base64(s)))

fn decode_geopoint(x: JsonValue) -> Result(FirestoreValue)
    Float: lat = 0.0
    Float: lng = 0.0
    match x.get("latitude")
        Some(v: JsonValue) =>
            lat = v.as_number()
        None => ()
    match x.get("longitude")
        Some(v: JsonValue) =>
            lng = v.as_number()
        None => ()
    return Ok(fv_geopoint(lat, lng))

fn decode_array(x: JsonValue) -> Result(FirestoreValue)
    Array(FirestoreValue): items = []
    match x.get("values")
        None => ()
        Some(vals: JsonValue) =>
            Int: i = 0
            Int: n = vals.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match vals.at(i)
                    Some(elem: JsonValue) =>
                        FirestoreValue: fv = decode(elem) bail fn(e: FirestoreValueError) => e
                        items.append(fv)
                    None => ()
                i = i + 1
    return Ok(fv_array(items))

fn decode_map(x: JsonValue) -> Result(FirestoreValue)
    match x.get("fields")
        None => return Ok(fv_map(new_map()))
        Some(fields_obj: JsonValue) =>
            HashMap(String, FirestoreValue): m = decode_fields(fields_obj) bail fn(e: FirestoreValueError) => e
            return Ok(fv_map(m))

# Shared with gcp.firestore.document's own top-level Document.fields decode
# — a Document's "fields" object and a mapValue's "fields" object are the
# identical wire shape.
public fn decode_fields(fields_obj: JsonValue) -> Result(HashMap(String, FirestoreValue))
    HashMap(String, FirestoreValue): m = new_map()
    Array(String): ks = fields_obj.keys()
    Int: i = 0
    Int: n = ks.len()
    loop
        match i >= n
            true => break
            false => ()
        String: k = ks.get(i)
        match fields_obj.get(k)
            Some(vj: JsonValue) =>
                FirestoreValue: fv = decode(vj) bail fn(e: FirestoreValueError) => e
                m.set(k, fv)
            None => ()
        i = i + 1
    return Ok(m)
