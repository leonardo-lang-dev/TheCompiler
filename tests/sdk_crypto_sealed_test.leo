# sdk_crypto_sealed_test — crypto.sealed (ECIES on P-256, AES-256-GCM)
# and crypto.aes_gcm's AES-256 pair, docs/ai-http-driver-design.md HD-9.
module tests.sdk_crypto_sealed_test

import crypto.sealed
import crypto.aes_gcm
import crypto.encoding
import core.bytes
import core.strings
import core.testing

fn zeros(n: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        out.append(0 as Byte)
        i = i + 1
    return out

fn hex(b: Array(Byte)) -> String
    return crypto.encoding.to_hex(b)

# One base64url character of `text`'s "ct"/"epk" value changed.
fn tamper(text: String, field: String) -> String
    Int: at = core.strings.index_of(text, "\"" + field + "\": \"") otherwise -1
    Int: i = at + field.len() + 10
    String: c = text.substring(i, i + 1)
    String: other = "A"
    match c == "A"
        true =>
            other = "B"
        false => ()
    return text.substring(0, i) + other + text.substring(i + 1, text.len())

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # AES-256-GCM, the GCM specification's test case 14: key and nonce
    # all zero, 16 zero bytes of plaintext.
    Array(Byte): kat = crypto.aes_gcm.encrypt256(zeros(16), zeros(32), zeros(12))
    t.assert_eq_string("AES-256-GCM known answer (ciphertext || tag)", hex(kat), "cea7403d4d606b6e074ec5d3baf39d18d0d1c8a799996bf0265b98b5d48ab919")
    t.assert_eq_string("AES-256-GCM decrypts it", hex(crypto.aes_gcm.decrypt256(kat, zeros(32), zeros(12))), hex(zeros(16)))
    t.assert_eq_int("AES-256-GCM refuses a 16-byte key", crypto.aes_gcm.encrypt256(zeros(16), zeros(16), zeros(12)).len(), 0)
    t.assert_eq_int("AES-128-GCM still refuses a 32-byte key", crypto.aes_gcm.encrypt(zeros(16), zeros(32), zeros(12)).len(), 0)

    SealKey: k = crypto.sealed.new_key()
    SealKey: other = crypto.sealed.new_key()
    String: secret = "{\"ai\": {\"models\": {\"m\": {\"api_key\": \"k-1\"}}}}"

    match crypto.sealed.seal(core.bytes.from_string(secret), k.public_key)
        Ok(sealed: String) =>
            t.assert_true("the sealed text holds no plaintext", not core.strings.contains(sealed, "k-1"))
            t.assert_true("the sealed text names its algorithm", core.strings.contains(sealed, crypto.sealed.ALG))
            match crypto.sealed.open(sealed, k)
                Ok(plain: Array(Byte)) =>
                    t.assert_eq_string("round trip", core.bytes.to_string(plain), secret)
                Err(e: SealedError) =>
                    t.assert_true("open: " + e.message, false)
            match crypto.sealed.open(sealed, other)
                Ok(plain: Array(Byte)) =>
                    t.assert_true("another key opens it", false)
                Err(e: SealedError) =>
                    t.assert_true("another key: " + e.message, core.strings.contains(e.message, "another key"))
            match crypto.sealed.open(tamper(sealed, "ct"), k)
                Ok(plain: Array(Byte)) =>
                    t.assert_true("a changed ciphertext opens", false)
                Err(e: SealedError) =>
                    t.assert_true("a changed ciphertext: " + e.message, core.strings.contains(e.message, "changed"))
            match crypto.sealed.open(tamper(sealed, "epk"), k)
                Ok(plain: Array(Byte)) =>
                    t.assert_true("a changed ephemeral key opens", false)
                Err(e: SealedError) =>
                    t.assert_true("a changed ephemeral key fails (" + e.message + ")", true)
            match crypto.sealed.seal(core.bytes.from_string(secret), k.public_key)
                Ok(again: String) =>
                    t.assert_true("sealing twice gives two texts", again != sealed)
                Err(e: SealedError) =>
                    t.assert_true("seal again: " + e.message, false)
        Err(e: SealedError) =>
            t.assert_true("seal: " + e.message, false)

    match crypto.sealed.open("not json", k)
        Ok(plain: Array(Byte)) =>
            t.assert_true("garbage opens", false)
        Err(e: SealedError) =>
            t.assert_true("garbage: " + e.message, core.strings.contains(e.message, "not a sealed file"))
    match crypto.sealed.open("{\"v\": 2, \"alg\": \"x\"}", k)
        Ok(plain: Array(Byte)) =>
            t.assert_true("version 2 opens", false)
        Err(e: SealedError) =>
            t.assert_true("version 2: " + e.message, core.strings.contains(e.message, "version"))
    match crypto.sealed.seal([], k.public_key)
        Ok(s: String) =>
            t.assert_true("sealing nothing works", false)
        Err(e: SealedError) =>
            t.assert_true("sealing nothing fails", true)
    match crypto.sealed.seal(core.bytes.from_string("x"), zeros(65))
        Ok(s: String) =>
            t.assert_true("sealing to a non-key works", false)
        Err(e: SealedError) =>
            t.assert_true("sealing to a non-key fails", true)

    # Keys as text.
    String: ktext = crypto.sealed.key_to_text(k)
    match crypto.sealed.key_from_text(ktext)
        Ok(back: SealKey) =>
            t.assert_true("key text round trip", back.private_key == k.private_key and back.public_key == k.public_key)
        Err(e: SealedError) =>
            t.assert_true("key_from_text: " + e.message, false)
    String: mixed = "{\"v\": 1, \"crv\": \"P-256\", \"d\": \"" + crypto.encoding.to_base64url(k.private_key) + "\", \"pub\": \"" + crypto.encoding.to_base64url(other.public_key) + "\"}"
    match crypto.sealed.key_from_text(mixed)
        Ok(back: SealKey) =>
            t.assert_true("a key whose halves don't match is accepted", false)
        Err(e: SealedError) =>
            t.assert_true("halves that don't match: " + e.message, core.strings.contains(e.message, "not d's public key"))
    match crypto.sealed.public_key_from_text(crypto.sealed.public_key_text(k))
        Ok(pub: Array(Byte)) =>
            t.assert_true("public key text round trip", pub == k.public_key)
        Err(e: SealedError) =>
            t.assert_true("public_key_from_text: " + e.message, false)
    match crypto.sealed.public_key_from_text(ktext)
        Ok(pub: Array(Byte)) =>
            t.assert_true("a whole key's text gives its public key", pub == k.public_key)
        Err(e: SealedError) =>
            t.assert_true("public_key_from_text(key): " + e.message, false)
    match crypto.sealed.public_key_from_text("abc")
        Ok(pub: Array(Byte)) =>
            t.assert_true("'abc' is a public key", false)
        Err(e: SealedError) =>
            t.assert_true("'abc' is not a public key", true)

    t.print_summary("crypto.sealed (ECIES P-256, AES-256-GCM)")
    return t.failed
