# crypto.scram — SCRAM-SHA-256 client-side state machine (RFC 5802,
# RFC 7677). No channel binding (the plain `n,,` gs2-header, not
# `-PLUS` — TLS channel binding is future work, not in scope here).
# No SASLprep normalization (RFC 4013) — a documented v1 gap, not
# silently assumed away: usernames/passwords with non-ASCII characters
# needing normalization are out of scope until SASLprep itself exists
# somewhere in the SDK.
#
# Generic — not written for one specific caller. Any future SCRAM-
# SHA-256 SASL consumer (MongoDB, XMPP, Kafka SASL, ...) can reuse this
# directly; db.postgres.postgres is only the first.
module crypto.scram

import core.bytes
import core.strings
import crypto.encoding
import crypto.hashing
import crypto.hmac
import crypto.pbkdf2
import os.random

type ScramError(message: String)

# ── client-first-message ────────────────────────────────────────────────

public type ScramClientFirst(client_nonce: String, client_first_bare: String, message: Array(Byte))

public fn client_first_message(username: String) -> ScramClientFirst
    String: nonce = generate_nonce()
    String: bare = "n=" + username + ",r=" + nonce
    String: full = "n,," + bare
    return ScramClientFirst(client_nonce: nonce, client_first_bare: bare, message: core.bytes.from_string(full))

# 18 random bytes, base64-encoded — same os.random.range(0,255) as Byte
# loop already established by net.websocket_client.leo's own nonce
# generation.
fn generate_nonce() -> String
    Array(Byte): raw = []
    Int: i = 0
    loop
        match i >= 18
            true => break
            false =>
                raw.append(os.random.range(0, 255) as Byte)
                i = i + 1
    return crypto.encoding.to_base64(raw)

# ── server-first-message ────────────────────────────────────────────────

type ScramServerFirst(combined_nonce: String, salt: Array(Byte), iterations: Int)

public fn parse_server_first_message(raw: Array(Byte)) -> Result(ScramServerFirst)
    String: s = core.bytes.to_string(raw)
    Array(String): parts = core.strings.split(s, ",")
    match parts.len() != 3
        true => return Err(ScramError(message: "server-first-message: expected 3 comma-separated fields"))
        false => ()
    String: r_field = parts.get(0)
    String: s_field = parts.get(1)
    String: i_field = parts.get(2)
    match core.strings.starts_with(r_field, "r=") and core.strings.starts_with(s_field, "s=") and core.strings.starts_with(i_field, "i=")
        false => return Err(ScramError(message: "server-first-message: malformed field prefixes"))
        true => ()
    String: combined_nonce = r_field.substring(2, r_field.len())
    String: salt_b64 = s_field.substring(2, s_field.len())
    String: iter_str = i_field.substring(2, i_field.len())
    match parse_positive_int(iter_str)
        None => return Err(ScramError(message: "server-first-message: non-numeric iteration count"))
        Some(iterations: Int) =>
            Array(Byte): salt = crypto.encoding.from_base64(salt_b64)
            return Ok(ScramServerFirst(combined_nonce: combined_nonce, salt: salt, iterations: iterations))

fn parse_positive_int(s: String) -> Option(Int)
    Int: n = s.len()
    match n == 0
        true => return None
        false => ()
    Int: val = 0
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                Int: c = s.byte_at(i)
                match c < 48 or c > 57
                    true => return None
                    false =>
                        val = val * 10 + (c - 48)
                        i = i + 1
    return Some(val)

# ── client-final-message ────────────────────────────────────────────────

public type ScramClientFinal(message: Array(Byte), expected_server_signature: Array(Byte))

# `channel_binding` = base64("n,,") — always the same 4-byte constant
# ("biws") for this no-channel-binding client, computed rather than
# hardcoded so the derivation stays self-documenting.
public fn compute_client_final(password: String, first: ScramClientFirst, server_first_raw: Array(Byte), server_first: ScramServerFirst) -> ScramClientFinal
    Array(Byte): salted_password = crypto.pbkdf2.pbkdf2_hmac_sha256(
        core.bytes.from_string(password), server_first.salt, server_first.iterations, 32)
    Array(Byte): client_key = crypto.hmac.hmac_sha256(salted_password, core.bytes.from_string("Client Key"))
    Array(Byte): stored_key = crypto.hashing.sha256(client_key)
    Array(Byte): server_key = crypto.hmac.hmac_sha256(salted_password, core.bytes.from_string("Server Key"))

    String: channel_binding = crypto.encoding.to_base64(core.bytes.from_string("n,,"))
    String: client_final_without_proof = "c=" + channel_binding + ",r=" + server_first.combined_nonce

    Array(Byte): auth_message = build_auth_message(first.client_first_bare, server_first_raw, client_final_without_proof)

    Array(Byte): client_signature = crypto.hmac.hmac_sha256(stored_key, auth_message)
    Array(Byte): client_proof = xor_bytes(client_key, client_signature)
    String: client_final = client_final_without_proof + ",p=" + crypto.encoding.to_base64(client_proof)

    Array(Byte): expected_server_signature = crypto.hmac.hmac_sha256(server_key, auth_message)

    return ScramClientFinal(message: core.bytes.from_string(client_final), expected_server_signature: expected_server_signature)

# AuthMessage = client-first-bare + "," + server-first-message + "," +
# client-final-message-without-proof (RFC 5802 §3). `server_first_raw`
# is the caller's own copy of the exact bytes the server sent — reused
# only as a RHS argument to .concat() below (never the receiver), safe
# regardless of the array-concat-mutates-receiver ownership rule.
fn build_auth_message(client_first_bare: String, server_first_raw: Array(Byte), client_final_without_proof: String) -> Array(Byte)
    Array(Byte): out = core.bytes.from_string(client_first_bare + ",")
    out = out.concat(server_first_raw)
    out = out.concat(core.bytes.from_string("," + client_final_without_proof))
    return out

fn xor_bytes(a: Array(Byte), b: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = a.len()
    loop
        match i >= n
            true => break
            false =>
                Int: ab = a.get(i) as Int
                Int: bb = b.get(i) as Int
                out.append((ab ^ bb) as Byte)
                i = i + 1
    return out

# ── server-final-message ────────────────────────────────────────────────

# Verifies "v=<base64 ServerSignature>" against the ServerSignature
# already computed in compute_client_final — a genuine security check
# (proves the server actually knows the stored key), not decorative.
public fn verify_server_final(expected_server_signature: Array(Byte), raw: Array(Byte)) -> Result(Bool)
    String: s = core.bytes.to_string(raw)
    match core.strings.starts_with(s, "v=")
        false => return Err(ScramError(message: "server-final-message: missing 'v=' field"))
        true => ()
    String: sig_b64 = s.substring(2, s.len())
    Array(Byte): actual = crypto.encoding.from_base64(sig_b64)
    return Ok(bytes_equal(expected_server_signature, actual))

fn bytes_equal(a: Array(Byte), b: Array(Byte)) -> Bool
    match a.len() != b.len()
        true => return false
        false => ()
    Int: i = 0
    Int: n = a.len()
    loop
        match i >= n
            true => break
            false =>
                match a.get(i) != b.get(i)
                    true => return false
                    false => ()
                i = i + 1
    return true
