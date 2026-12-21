# sdk_scram_test.leo — crypto.scram (RFC 5802/7677 SCRAM-SHA-256)
# correctness. The full-handshake vector (client-first/server-first/
# client-final/server-final messages, and the ServerSignature) was
# computed independently in Python (hashlib.pbkdf2_hmac + hmac +
# hashlib.sha256 + base64, not scram.leo's own code) for
# username="", password="pencil", a fixed client nonce and salt — same
# cross-validation discipline as crypto.pbkdf2's own test, and the
# WebSocket/HTTP2 Python/Go cross-validation this codebase already
# established. `ScramClientFirst` is a `type` (public fields, see
# CLAUDE.md's type-vs-interface table), so a fixed nonce can be
# constructed directly here instead of depending on
# client_first_message's own real randomness.
module tests.sdk_scram_test

import core.testing
import core.bytes
import core.strings
import crypto.scram

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── client_first_message: shape + a genuinely random nonce each call ──
    ScramClientFirst: cf1 = crypto.scram.client_first_message("alice")
    String: cf1_msg = core.bytes.to_string(cf1.message)
    t.assert_true("client_first_message starts with gs2-header n,,", core.strings.starts_with(cf1_msg, "n,,n=alice,r="))
    t.assert_true("client_nonce is non-empty", cf1.client_nonce.len() > 0)

    ScramClientFirst: cf2 = crypto.scram.client_first_message("alice")
    t.assert_true("two calls produce different nonces", cf1.client_nonce != cf2.client_nonce)

    # ── parse_server_first_message: fixed synthetic vector ─────────────────
    Array(Byte): sf_raw = core.bytes.from_string("r=abc123,s=c2FsdA==,i=4096")
    match crypto.scram.parse_server_first_message(sf_raw)
        Err(e: ScramError) => t.assert_true("parse_server_first_message succeeds", false)
        Ok(sf: ScramServerFirst) =>
            t.assert_eq_string("combined_nonce parsed", sf.combined_nonce, "abc123")
            t.assert_eq_int("iterations parsed", sf.iterations, 4096)
            t.assert_eq_int("salt decoded length", sf.salt.len(), 4)

    match crypto.scram.parse_server_first_message(core.bytes.from_string("garbage"))
        Err(e: ScramError) => t.assert_true("malformed server-first-message correctly rejected", true)
        Ok(sf: ScramServerFirst) => t.assert_true("malformed server-first-message unexpectedly accepted", false)

    match crypto.scram.parse_server_first_message(core.bytes.from_string("r=x,s=y,i=notanumber"))
        Err(e: ScramError) => t.assert_true("non-numeric iteration count correctly rejected", true)
        Ok(sf: ScramServerFirst) => t.assert_true("non-numeric iteration count unexpectedly accepted", false)

    # ── Full handshake — independently cross-validated vector (see header) ──
    ScramClientFirst: first = ScramClientFirst(
        client_nonce: "fyko+d2lbbFgONRv9qkxdawL",
        client_first_bare: "n=,r=fyko+d2lbbFgONRv9qkxdawL",
        message: core.bytes.from_string("n,,n=,r=fyko+d2lbbFgONRv9qkxdawL"))
    Array(Byte): server_first_raw = core.bytes.from_string("r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096")
    match crypto.scram.parse_server_first_message(server_first_raw)
        Err(e: ScramError) => t.assert_true("full-handshake server-first-message parses", false)
        Ok(server_first: ScramServerFirst) =>
            ScramClientFinal: final = crypto.scram.compute_client_final("pencil", first, server_first_raw, server_first)
            String: final_msg = core.bytes.to_string(final.message)
            t.assert_eq_string("client-final-message matches independently-computed vector", final_msg,
                "c=biws,r=fyko+d2lbbFgONRv9qkxdawL3rfcNHYJY1ZVvWVs7j,p=lQ43aVJCofJLNfN081XB1uDTAvw65G9cSn6J4ldl/8E=")

            Array(Byte): server_final_ok = core.bytes.from_string("v=qUxkww+5DO98Iq7dvaL9M9V9einaXfPTZrZgHOTJpmQ=")
            match crypto.scram.verify_server_final(final.expected_server_signature, server_final_ok)
                Err(e: ScramError) => t.assert_true("verify_server_final succeeds on matching signature", false)
                Ok(valid: Bool) => t.assert_true("genuine server signature verifies as valid", valid)

            Array(Byte): server_final_bad = core.bytes.from_string("v=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
            match crypto.scram.verify_server_final(final.expected_server_signature, server_final_bad)
                Err(e: ScramError) => t.assert_true("verify_server_final succeeds on mismatching signature", false)
                Ok(valid: Bool) => t.assert_true("tampered/wrong server signature correctly rejected", valid == false)

            match crypto.scram.verify_server_final(final.expected_server_signature, core.bytes.from_string("garbage"))
                Err(e: ScramError) => t.assert_true("malformed server-final-message correctly rejected", true)
                Ok(valid: Bool) => t.assert_true("malformed server-final-message unexpectedly accepted", false)

    t.print_summary("crypto.scram (SCRAM-SHA-256, RFC 5802/7677)")
    return t.failed
