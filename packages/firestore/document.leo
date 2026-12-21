# gcp.firestore.document — Document: a Firestore document's name + typed
# field bag (https://cloud.google.com/firestore/docs/reference/rest/v1/projects.databases.documents#Document),
# plus the REST path-building helpers gcp.firestore.firestore needs to
# address one. Wire encode/decode of the field VALUES themselves lives in
# gcp.firestore.value — this module only adds the "name"/"createTime"/
# "updateTime" envelope around a field bag, and path construction.
module gcp.firestore.document

import core.json
import core.strings
import core.datatype.HashMap
import gcp.firestore.value as value

public type Document(name: String, fields: HashMap(String, FirestoreValue), create_time: String, update_time: String)
type DocumentError(message: String)

public fn new_fields() -> HashMap(String, FirestoreValue)
    return value.new_map()

# ── RFC 3986 percent-encoding for a single path SEGMENT ────────────────────
#
# No reusable percent-*encoder* exists anywhere in core/net today (only
# net.http_server.percent_decode, the DEcode direction) — s3.sigv4 hit the
# identical gap building AWS SigV4 support and wrote its own uri_encode;
# this is that same primitive, scoped to what a Firestore document-ID path
# segment needs: unlike s3.sigv4.uri_encode, there's no encode_slash
# parameter here, because a document ID is always exactly ONE path
# segment — any '/' inside one is a literal character to escape, never a
# path separator, unlike a bucket/key path.
public fn percent_encode_segment(s: String) -> String
    String: out = ""
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = s.byte_at(i)
        match is_unreserved(b)
            true =>
                out = out + core.strings.char_at(s, i)
            false =>
                out = out + "%" + hex_upper_digit((b >> 4) & 15) + hex_upper_digit(b & 15)
        i = i + 1
    return out

fn is_unreserved(b: Int) -> Bool
    return (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 45 or b == 95 or b == 46 or b == 126

sync fn hex_upper_digit(nibble: Int) -> String
    Int: v = when
        nibble < 10 => 48 + nibble
        _ => 55 + nibble
    Byte: vb = v as Byte
    return vb as String

# Joins an already-built collection path (e.g. "users" or "users/u1/orders"
# — every segment the CALLER supplies here is assumed pre-encoded, since a
# collection path is usually a compile-time-known literal, not untrusted
# data) with a document ID (percent-encoded here, since IDs routinely come
# from user data/generated keys). Pass "" as `document_id` to address the
# collection itself (used by list/create).
public fn join_path(collection_path: String, document_id: String) -> String
    match document_id.len() == 0
        true => return collection_path
        false => return collection_path + "/" + percent_encode_segment(document_id)

# ── Wire encode/decode ───────────────────────────────────────────────────

# The request BODY for create/patch — `{"fields": {...}}` — never includes
# name/createTime/updateTime (the server assigns/manages all three; a
# request body that included them would be rejected).
public fn encode_fields_body(fields: HashMap(String, FirestoreValue)) -> String
    return "{\"fields\":{" + value.encode_fields(fields) + "}}"

public fn decode(j: JsonValue) -> Result(Document)
    String: name = read_string_field(j, "name")
    HashMap(String, FirestoreValue): fields = new_fields()
    match j.get("fields")
        None => ()
        Some(fields_obj: JsonValue) =>
            match value.decode_fields(fields_obj)
                Err(e: FirestoreValueError) => return Err(DocumentError(message: "decoding document fields: " + e.message))
                Ok(m: HashMap(String, FirestoreValue)) =>
                    fields = m
    String: create_time = read_string_field(j, "createTime")
    String: update_time = read_string_field(j, "updateTime")
    return Ok(Document(name: name, fields: fields, create_time: create_time, update_time: update_time))

fn read_string_field(j: JsonValue, key: String) -> String
    match j.get(key)
        None => return ""
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) => return s
                None => return ""
