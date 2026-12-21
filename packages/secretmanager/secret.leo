# gcp.secretmanager.secret — Secret/SecretVersion wire types + their JSON
# marshaling. Pure, no I/O — gcp.secretmanager.secretmanager owns the
# actual HTTP calls and response-status handling, the same "wire framing,
# no transport" split gcp.firestore.value/gcp.firestore.document already
# establish (and for the identical reason: this half is hermetically
# testable against fixed JSON vectors with no network at all, the other
# half genuinely needs a live server).
#
# Every field/shape below was pulled directly from Google's own official
# API Discovery document (https://secretmanager.googleapis.com/
# $discovery/rest?version=v1), not assumed.
module gcp.secretmanager.secret

import core.json
import crypto.encoding

type SecretError(message: String)
public type Secret(name: String, create_time: String)
public type SecretVersion(name: String, state: String, create_time: String)

# Both Secret and SecretVersion are plain string fields — no nested
# typed-value decode the way gcp.firestore.value's Document fields need
# — so nothing here can actually fail; these return the bare type rather
# than a Result a caller would always have to unwrap for no reason. A
# field simply missing from the response defaults to "" — the same
# "missing key is the empty case, not a parse error" leniency
# `gcp.firestore.value`'s own header comment documents.

public fn decode_secret(j: JsonValue) -> Secret
    String: name = ""
    match j.get("name")
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) =>
                    name = s
                None => ()
        None => ()
    String: create_time = ""
    match j.get("createTime")
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) =>
                    create_time = s
                None => ()
        None => ()
    return Secret(name, create_time)

public fn decode_secret_version(j: JsonValue) -> SecretVersion
    String: name = ""
    match j.get("name")
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) =>
                    name = s
                None => ()
        None => ()
    String: state = ""
    match j.get("state")
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) =>
                    state = s
                None => ()
        None => ()
    String: create_time = ""
    match j.get("createTime")
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) =>
                    create_time = s
                None => ()
        None => ()
    return SecretVersion(name, state, create_time)

# `{"replication":{"automatic":{}}}` — the simplest valid Secret Manager
# replication policy (no location restrictions); Secret Manager REJECTS a
# create with no replication policy at all, this isn't an arbitrary
# default. A real function rather than a literal string constant so a
# future user-managed (location-pinned) replication option has one place
# to extend, not every call site of create_secret.
public fn encode_create_secret_body() -> String
    return "{\"replication\":{\"automatic\":{}}}"

# `payload` is arbitrary binary data (a secret is rarely plain UTF-8 text
# — a private key, a binary token, ...), base64-encoded here for the wire
# (max 64KiB per Secret Manager's own documented payload limit — not
# enforced here; the server rejects an oversized one with a real `Err`).
public fn encode_add_version_body(payload: Array(Byte)) -> String
    return "{\"payload\":{\"data\":\"" + crypto.encoding.to_base64(payload) + "\"}}"

# Decodes an `AccessSecretVersionResponse`-shaped JSON value
# (`{"name":...,"payload":{"data":"<base64>"}}`) into the raw payload
# bytes. A genuinely EMPTY secret payload (0 bytes) legitimately omits
# "data" entirely from the response — the same "missing key is the empty
# case" leniency `decode_secret`/`decode_secret_version` already
# document, not a malformed-response error; base64 of 0 bytes is "" too,
# so this isn't a special case for what a present-but-empty "data" string
# would already produce. A response missing "payload" ENTIRELY, or one
# whose "data" is present but not a string, IS a genuine decode error —
# the response doesn't match the shape this call is documented to return
# at all.
public fn decode_access_payload(j: JsonValue) -> Result(Array(Byte))
    match j.get("payload")
        None => return Err(SecretError(message: "access response missing 'payload'"))
        Some(pv: JsonValue) =>
            match pv.get("data")
                None =>
                    Array(Byte): empty = []
                    return Ok(empty)
                Some(dv: JsonValue) =>
                    match dv.as_string()
                        Some(s: String) => return Ok(crypto.encoding.from_base64(s))
                        None => return Err(SecretError(message: "payload.data is not a string"))
