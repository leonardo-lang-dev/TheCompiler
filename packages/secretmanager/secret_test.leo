# packages/secretmanager/secret_test.leo — gcp.secretmanager.secret
# correctness. Hermetic: no network, no live Secret Manager project —
# pure encode/decode against fixed JSON vectors, same split
# gcp.firestore.value_test.leo already establishes for the identical
# reason (this half is genuinely testable without a server; the HTTP
# half in secretmanager.leo is not).
module tests.secretmanager_secret_test

import core.testing
import core.json
import gcp.secretmanager.secret as secret

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── decode_secret: fields present ─────────────────────────────────────
    match core.json.parse("{\"name\":\"projects/p/secrets/s\",\"createTime\":\"2024-01-01T00:00:00.000000Z\"}")
        Err(e: JsonError) => t.assert_true("decode_secret: fixture JSON parses", false)
        Ok(j: JsonValue) =>
            Secret: s = secret.decode_secret(j)
            t.assert_eq_string("decode_secret reads 'name'", s.name, "projects/p/secrets/s")
            t.assert_eq_string("decode_secret reads 'createTime'", s.create_time, "2024-01-01T00:00:00.000000Z")

    # decode_secret: a missing field defaults to "" rather than erroring —
    # this type can't fail to decode at all (see secret.leo's own header
    # comment), so there's no Err path to exercise here.
    match core.json.parse("{}")
        Err(e: JsonError) => t.assert_true("decode_secret: empty object parses", false)
        Ok(j: JsonValue) =>
            Secret: s = secret.decode_secret(j)
            t.assert_eq_string("decode_secret defaults 'name' to empty when missing", s.name, "")
            t.assert_eq_string("decode_secret defaults 'createTime' to empty when missing", s.create_time, "")

    # ── decode_secret_version: fields present ─────────────────────────────
    match core.json.parse("{\"name\":\"projects/p/secrets/s/versions/1\",\"state\":\"ENABLED\",\"createTime\":\"2024-01-01T00:00:00.000000Z\"}")
        Err(e: JsonError) => t.assert_true("decode_secret_version: fixture JSON parses", false)
        Ok(j: JsonValue) =>
            SecretVersion: v = secret.decode_secret_version(j)
            t.assert_eq_string("decode_secret_version reads 'name'", v.name, "projects/p/secrets/s/versions/1")
            t.assert_eq_string("decode_secret_version reads 'state'", v.state, "ENABLED")
            t.assert_eq_string("decode_secret_version reads 'createTime'", v.create_time, "2024-01-01T00:00:00.000000Z")

    match core.json.parse("{}")
        Err(e: JsonError) => t.assert_true("decode_secret_version: empty object parses", false)
        Ok(j: JsonValue) =>
            SecretVersion: v = secret.decode_secret_version(j)
            t.assert_eq_string("decode_secret_version defaults 'name' to empty when missing", v.name, "")
            t.assert_eq_string("decode_secret_version defaults 'state' to empty when missing", v.state, "")
            t.assert_eq_string("decode_secret_version defaults 'createTime' to empty when missing", v.create_time, "")

    # ── encode_create_secret_body: fixed automatic-replication policy ────
    t.assert_eq_string("encode_create_secret_body emits automatic replication", secret.encode_create_secret_body(), "{\"replication\":{\"automatic\":{}}}")

    # ── encode_add_version_body: payload is base64-encoded on the wire ──
    Array(Byte): raw = [1 as Byte, 2 as Byte, 3 as Byte]
    t.assert_eq_string("encode_add_version_body base64-encodes the payload", secret.encode_add_version_body(raw), "{\"payload\":{\"data\":\"AQID\"}}")

    Array(Byte): empty_payload = []
    t.assert_eq_string("encode_add_version_body encodes an empty payload as empty base64", secret.encode_add_version_body(empty_payload), "{\"payload\":{\"data\":\"\"}}")

    # ── decode_access_payload: happy path, round-trips through base64 ───
    match core.json.parse("{\"name\":\"projects/p/secrets/s/versions/1\",\"payload\":{\"data\":\"AQID\"}}")
        Err(e: JsonError) => t.assert_true("decode_access_payload: fixture JSON parses", false)
        Ok(j: JsonValue) =>
            match secret.decode_access_payload(j)
                Err(e: SecretError) => t.assert_true("decode_access_payload decodes a present payload (" + e.message + ")", false)
                Ok(data: Array(Byte)) =>
                    t.assert_eq_int("decode_access_payload returns all 3 bytes", data.len(), 3)
                    match data.len() > 2
                        true => t.assert_eq_int("decode_access_payload's 3rd byte round-trips", data.get(2) as Int, 3)
                        false => t.assert_true("decode_access_payload's 3rd byte present", false)

    # decode_access_payload: "payload" present but "data" missing — a
    # genuinely empty secret payload, Ok(empty) not an Err (see
    # secret.leo's own header comment on this leniency).
    match core.json.parse("{\"name\":\"projects/p/secrets/s/versions/1\",\"payload\":{}}")
        Err(e: JsonError) => t.assert_true("decode_access_payload: missing-'data' fixture parses", false)
        Ok(j: JsonValue) =>
            match secret.decode_access_payload(j)
                Err(e: SecretError) => t.assert_true("decode_access_payload treats a missing 'data' as an empty payload, not an error (" + e.message + ")", false)
                Ok(data: Array(Byte)) => t.assert_eq_int("decode_access_payload with no 'data' returns 0 bytes", data.len(), 0)

    # decode_access_payload: "payload" entirely missing — a genuine decode
    # error, the response doesn't match the documented shape at all.
    match core.json.parse("{\"name\":\"projects/p/secrets/s/versions/1\"}")
        Err(e: JsonError) => t.assert_true("decode_access_payload: missing-'payload' fixture parses", false)
        Ok(j: JsonValue) =>
            match secret.decode_access_payload(j)
                Err(e: SecretError) => t.assert_true("decode_access_payload fails when 'payload' is entirely missing", true)
                Ok(data: Array(Byte)) => t.assert_true("decode_access_payload fails when 'payload' is entirely missing", false)

    # decode_access_payload: "data" present but not a string — also a
    # genuine decode error, not silently coerced.
    match core.json.parse("{\"payload\":{\"data\":123}}")
        Err(e: JsonError) => t.assert_true("decode_access_payload: non-string-'data' fixture parses", false)
        Ok(j: JsonValue) =>
            match secret.decode_access_payload(j)
                Err(e: SecretError) => t.assert_true("decode_access_payload fails when 'data' is not a string", true)
                Ok(data: Array(Byte)) => t.assert_true("decode_access_payload fails when 'data' is not a string", false)

    t.print_summary("gcp.secretmanager.secret")
    return t.failed
