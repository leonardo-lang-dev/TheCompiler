# crypto.sealed — data sealed to a key pair: ECIES on P-256.
#
# Anyone with the public key can seal; only the private key opens. A
# node's secrets file is sealed this way (docs/ai-http-driver-design.md
# HD-9): the sealed file can be copied and deployed with the settings,
# only the key file must be protected.
#
# Sealing makes an ephemeral P-256 key pair, takes ECDH with the
# recipient's public key, derives a 32-byte key with HKDF-SHA256 (salt:
# the ephemeral public key then the recipient's; info: INFO), and
# encrypts with AES-256-GCM under a random 12-byte nonce. The sealed text
# is JSON:
#
#   {"v": 1, "alg": "ECIES-P256-HKDF-SHA256-A256GCM",
#    "epk": <base64url>, "nonce": <base64url>, "ct": <base64url>}
#
# GCM's tag makes a tampered text, or the wrong key, fail to open: never
# a wrong plaintext.
#
# A key, as text (key_to_text), is JSON too:
#
#   {"v": 1, "crv": "P-256", "d": <base64url, 32 bytes>,
#    "pub": <base64url, 65 bytes, SEC1 uncompressed>}
#
# The public key alone, as text, is its base64url (public_key_text).
module crypto.sealed

import crypto.ec_p256
import crypto.hkdf
import crypto.aes_gcm
import crypto.encoding
import core.bytes
import core.json
import core.strings

public type SealedError(message: String)
public type SealKey(private_key: Array(Byte), public_key: Array(Byte))

public const String: ALG = "ECIES-P256-HKDF-SHA256-A256GCM"
const String: INFO = "leonardo crypto.sealed v1"

# A new key pair, from OS randomness.
public fn new_key() -> SealKey
    EcP256KeyPair: kp = crypto.ec_p256.generate_keypair()
    return SealKey(kp.private_key, kp.public_key)

public fn key_to_text(k: SealKey) -> String
    return "{\"v\": 1, \"crv\": \"P-256\", \"d\": \"" + crypto.encoding.to_base64url(k.private_key) + "\", \"pub\": \"" + crypto.encoding.to_base64url(k.public_key) + "\"}\n"

# Reads a key written by key_to_text, and checks that its two halves are
# one key pair.
public fn key_from_text(text: String) -> Result(SealKey)
    JsonValue: j = core.json.parse(text) bail fn(e: JsonError) => SealedError("not a key: not JSON")
    match j.is_object()
        false => return Err(SealedError("not a key: not a JSON object"))
        true => ()
    match field_string(j, "crv")
        Some(c: String) =>
            match c == "P-256"
                false => return Err(SealedError("not a P-256 key (crv " + c + ")"))
                true => ()
        None => return Err(SealedError("not a key: no crv"))
    String: d_text = field_string(j, "d") bail fn() => SealedError("not a key: no d")
    String: pub_text = field_string(j, "pub") bail fn() => SealedError("not a key: no pub")
    Array(Byte): d = crypto.encoding.from_base64url(d_text)
    Array(Byte): pub = crypto.encoding.from_base64url(pub_text)
    match d.len() == 32 and pub.len() == 65
        false => return Err(SealedError("not a key: d must be 32 bytes and pub 65"))
        true => ()
    # Its halves belong together: what d signs, pub verifies.
    Array(Byte): probe = core.bytes.from_string("crypto.sealed key check")
    match crypto.ec_p256.verify(probe, crypto.ec_p256.sign(probe, d), pub)
        false => return Err(SealedError("not a key: pub is not d's public key"))
        true => ()
    return Ok(SealKey(d, pub))

public fn public_key_text(k: SealKey) -> String
    return crypto.encoding.to_base64url(k.public_key)

# A public key from its text (public_key_text's), or from a key's whole
# text (key_to_text's): either can be handed to `seal`.
public fn public_key_from_text(text: String) -> Result(Array(Byte))
    String: t = core.strings.trim(text)
    match core.strings.starts_with(t, "{")
        true =>
            SealKey: k = key_from_text(t) bail
            return Ok(k.public_key)
        false => ()
    Array(Byte): pub = crypto.encoding.from_base64url(t)
    match pub.len() == 65 and (pub.get(0) as Int) == 4
        false => return Err(SealedError("not a P-256 public key (expected 65 bytes, base64url)"))
        true => return Ok(pub)

# Seals `plain` to the holder of `recipient`'s private key.
public fn seal(plain: Array(Byte), recipient: Array(Byte)) -> Result(String)
    match plain.len() == 0
        true => return Err(SealedError("nothing to seal"))
        false => ()
    EcP256KeyPair: eph = crypto.ec_p256.generate_keypair()
    Array(Byte): shared = crypto.ec_p256.ecdh(eph.private_key, recipient)
    match shared.len() == 32
        false => return Err(SealedError("not a P-256 public key"))
        true => ()
    Array(Byte): key = derive_key(shared, eph.public_key, recipient)
    Array(Byte): nonce = crypto.aes_gcm.secure_random_bytes(12)
    Array(Byte): ct = crypto.aes_gcm.encrypt256(plain, key, nonce)
    match ct.len() == plain.len() + 16
        false => return Err(SealedError("encryption failed"))
        true => ()
    return Ok("{\"v\": 1, \"alg\": \"" + ALG + "\", \"epk\": \"" + crypto.encoding.to_base64url(eph.public_key) + "\", \"nonce\": \"" + crypto.encoding.to_base64url(nonce) + "\", \"ct\": \"" + crypto.encoding.to_base64url(ct) + "\"}\n")

# Opens a text `seal` made for `key`'s public key. Err when the text isn't
# one, when it was changed, or when it was sealed to another key: the
# message never contains any of the plaintext.
public fn open(sealed: String, key: SealKey) -> Result(Array(Byte))
    JsonValue: j = core.json.parse(sealed) bail fn(e: JsonError) => SealedError("not a sealed file: not JSON")
    match j.is_object()
        false => return Err(SealedError("not a sealed file: not a JSON object"))
        true => ()
    match j.get("v")
        Some(v: JsonValue) =>
            match v.is_number() and v.as_int() == 1
                false => return Err(SealedError("unsupported sealed file version"))
                true => ()
        None => return Err(SealedError("not a sealed file: no v"))
    String: alg = field_string(j, "alg") bail fn() => SealedError("not a sealed file: no alg")
    match alg == ALG
        false => return Err(SealedError("unsupported algorithm " + alg))
        true => ()
    String: epk_text = field_string(j, "epk") bail fn() => SealedError("not a sealed file: no epk")
    String: nonce_text = field_string(j, "nonce") bail fn() => SealedError("not a sealed file: no nonce")
    String: ct_text = field_string(j, "ct") bail fn() => SealedError("not a sealed file: no ct")
    Array(Byte): epk = crypto.encoding.from_base64url(epk_text)
    Array(Byte): nonce = crypto.encoding.from_base64url(nonce_text)
    Array(Byte): ct = crypto.encoding.from_base64url(ct_text)
    match nonce.len() == 12 and ct.len() > 16
        false => return Err(SealedError("not a sealed file: bad nonce or ciphertext"))
        true => ()
    Array(Byte): shared = crypto.ec_p256.ecdh(key.private_key, epk)
    match shared.len() == 32
        false => return Err(SealedError("not a sealed file: bad ephemeral key"))
        true => ()
    Array(Byte): plain = crypto.aes_gcm.decrypt256(ct, derive_key(shared, epk, key.public_key), nonce)
    match plain.len() == 0
        true => return Err(SealedError("cannot open: sealed to another key, or changed since it was sealed"))
        false => return Ok(plain)

fn derive_key(shared: Array(Byte), epk: Array(Byte), recipient: Array(Byte)) -> Array(Byte)
    Array(Byte): salt = epk.copy(0, epk.len()).concat(recipient)
    Array(Byte): prk = crypto.hkdf.extract(salt, shared)
    return crypto.hkdf.expand(prk, core.bytes.from_string(INFO), 32)

fn field_string(j: JsonValue, name: String) -> Option(String)
    match j.get(name)
        Some(v: JsonValue) => return v.as_string()
        None => return None
