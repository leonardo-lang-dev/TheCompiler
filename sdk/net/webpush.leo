# net.webpush — Web Push: RFC 8030 (protocol), RFC 8291 (message
# encryption), RFC 8292 (VAPID application-server identification).
#
# This module is the APPLICATION SERVER side only — Leonardo code that
# wants to push a notification to a subscribed browser. The browser
# (user agent) and the push service (FCM, Mozilla autopush, ...) are
# external parties this module talks to over plain HTTPS (net.http);
# neither is something this SDK implements.
#
# Built entirely on crypto.ec_p256/crypto.hkdf/crypto.aes_gcm/
# crypto.encoding — the RFC 8291 encryption pipeline (ECDH -> HKDF ->
# AES-128-GCM -> RFC 8188 record framing) was verified byte-for-byte
# against RFC 8291 Appendix A's own worked example (see
# tests/sdk_webpush_test.leo and docs/status.md) before this module was
# written on top of it.
#
# Usage shape:
#   EcP256KeyPair: vapid = net.webpush.generate_vapid_keys()   # once, persist the keys
#   ...
#   Result(PushSubscription): sub = net.webpush.parse_subscription(json_from_browser)
#   match sub
#       Ok(s: PushSubscription) =>
#           net.webpush.send(s, "hello", vapid, "mailto:ops@example.com", 2419200)
#       Err(e: WebPushError) => ...
module net.webpush

import crypto.ec_p256
import crypto.hkdf
import crypto.aes_gcm
import crypto.encoding
import core.json
import core.bytes
import net.http
import os.time

public type PushSubscription(endpoint: String, p256dh: Array(Byte), auth: Array(Byte))
type WebPushError(message: String)

# ── VAPID keys (RFC 8292) ───────────────────────────────────────────────
#
# One EC P-256 keypair identifies this application server to every push
# service it talks to. Generate once, persist private_key/public_key
# (crypto.encoding.to_base64url) in config/environment, and reload them
# on every subsequent run via vapid_keys_from_base64url — generating a
# fresh keypair per run would mean every push service treats this
# server as a brand-new, unrecognized sender each time.

public fn generate_vapid_keys() -> EcP256KeyPair
    return crypto.ec_p256.generate_keypair()

public fn vapid_keys_from_base64url(private_key_b64: String, public_key_b64: String) -> EcP256KeyPair
    return EcP256KeyPair(crypto.encoding.from_base64url(private_key_b64), crypto.encoding.from_base64url(public_key_b64))

# ── Subscription parsing ────────────────────────────────────────────────
#
# The browser's PushSubscription.toJSON() shape:
#   {"endpoint": "...", "keys": {"p256dh": "<base64url>", "auth": "<base64url>"}}
# A real application typically receives this as the body of its own
# REST endpoint (net.rest.parse_body gives a JsonValue directly).

# Wire shape only — `p256dh`/`auth` are base64url TEXT on the wire but
# `Array(Byte)` in `PushSubscription` itself, a transformation the JSON
# codec doesn't do on its own, so this intermediate type decodes the raw
# strings first and `parse_subscription` below finishes the base64url
# decode + length validation by hand.
type PushSubscriptionKeys(p256dh: String, auth: String)
type PushSubscriptionWire(endpoint: String, keys: PushSubscriptionKeys)

public fn parse_subscription(json: JsonValue) -> Result(PushSubscription)
    match PushSubscriptionWire.deserialize_json(json)
        Err(e: JsonError) => return Err(WebPushError("invalid subscription: " + e.message))
        Ok(w: PushSubscriptionWire) =>
            Array(Byte): p256dh = crypto.encoding.from_base64url(w.keys.p256dh)
            Array(Byte): auth = crypto.encoding.from_base64url(w.keys.auth)
            match p256dh.len() == 65
                false => return Err(WebPushError("subscription 'p256dh' must decode to 65 bytes"))
                true => ()
            match auth.len() == 16
                false => return Err(WebPushError("subscription 'auth' must decode to 16 bytes"))
                true => ()
            return Ok(PushSubscription(w.endpoint, p256dh, auth))

# ── VAPID JWT (RFC 8292 §2) ──────────────────────────────────────────────
#
# `Authorization: vapid t=<JWT>, k=<base64url public key>` — the JWT's
# signature segment is ES256 (ECDSA P-256/SHA-256) over
# base64url(header) + "." + base64url(claims), raw JWS r||s format
# (crypto.ec_p256.sign already produces exactly that, not DER).

const String: JWT_HEADER_B64 = "eyJ0eXAiOiJKV1QiLCJhbGciOiJFUzI1NiJ9"  # {"typ":"JWT","alg":"ES256"} — fixed, precomputed once

type VapidClaims(aud: String, exp: Int, sub: String)

fn build_vapid_jwt(aud: String, subject: String, vapid: EcP256KeyPair) -> String
    Int: exp = (os.time.now_millis() / 1000) + 43200  # 12h — RFC 8292 recommends <= 24h
    String: claims = VapidClaims(aud, exp, subject).serialize_json()
    String: claims_b64 = crypto.encoding.to_base64url(core.bytes.from_string(claims))
    String: signing_input = JWT_HEADER_B64 + "." + claims_b64
    Array(Byte): sig = crypto.ec_p256.sign(core.bytes.from_string(signing_input), vapid.private_key)
    String: sig_b64 = crypto.encoding.to_base64url(sig)
    return signing_input + "." + sig_b64

# scheme://host[:port] of a URL — RFC 8292's `aud` claim must be exactly
# the push service's origin, not the full endpoint path.
fn origin_of(url: String) -> Result(String)
    match net.http.parse_url(url)
        None => return Err(WebPushError("cannot parse push endpoint URL: " + url))
        Some(parts: UrlParts) =>
            Int: default_port = default_port_for(parts.scheme)
            match parts.port == default_port
                true  => return Ok(parts.scheme + "://" + parts.host)
                false => return Ok(parts.scheme + "://" + parts.host + ":" + (parts.port as String))

fn default_port_for(scheme: String) -> Int
    match scheme == "https"
        true  => return 443
        false => return 80

fn vapid_authorization_header(endpoint: String, subject: String, vapid: EcP256KeyPair) -> Result(String)
    String: aud = origin_of(endpoint) bail
    String: jwt = build_vapid_jwt(aud, subject, vapid)
    String: pubkey_b64 = crypto.encoding.to_base64url(vapid.public_key)
    return Ok("vapid t=" + jwt + ", k=" + pubkey_b64)

# ── RFC 8291 message encryption ─────────────────────────────────────────

fn encrypt_payload(payload: Array(Byte), subscription: PushSubscription) -> Result(Array(Byte))
    EcP256KeyPair: as_kp = crypto.ec_p256.generate_keypair()
    Array(Byte): salt = crypto.aes_gcm.secure_random_bytes(16)
    Array(Byte): shared_secret = crypto.ec_p256.ecdh(as_kp.private_key, subscription.p256dh)
    match shared_secret.len() == 32
        false => return Err(WebPushError("ECDH failed — subscription p256dh is not a valid P-256 point"))
        true => ()

    Array(Byte): key_info = core.bytes.from_string("WebPush: info")
    key_info.append(0 as Byte)
    key_info = key_info.concat(subscription.p256dh)
    key_info = key_info.concat(as_kp.public_key)
    Array(Byte): prk_key = crypto.hkdf.extract(subscription.auth, shared_secret)
    Array(Byte): ikm = crypto.hkdf.expand(prk_key, key_info, 32)

    Array(Byte): prk = crypto.hkdf.extract(salt, ikm)
    Array(Byte): cek_info = core.bytes.from_string("Content-Encoding: aes128gcm")
    cek_info.append(0 as Byte)
    Array(Byte): nonce_info = core.bytes.from_string("Content-Encoding: nonce")
    nonce_info.append(0 as Byte)
    Array(Byte): cek = crypto.hkdf.expand(prk, cek_info, 16)
    Array(Byte): nonce = crypto.hkdf.expand(prk, nonce_info, 12)

    Array(Byte): record_header = salt.copy(0, salt.len())
    record_header.append(0 as Byte)
    record_header.append(0 as Byte)
    record_header.append(16 as Byte)
    record_header.append(0 as Byte)
    record_header.append(65 as Byte)
    record_header = record_header.concat(as_kp.public_key)

    Array(Byte): padded = payload.copy(0, payload.len())
    padded.append(2 as Byte)  # last (and only) record delimiter, RFC 8188 §2

    Array(Byte): ciphertext = crypto.aes_gcm.encrypt(padded, cek, nonce)
    return Ok(record_header.concat(ciphertext))

# ── RFC 8030 send ────────────────────────────────────────────────────────
#
# `payload`: the notification body. Empty is valid (RFC 8030 §5 permits a
# push with no data, e.g. "something changed, go re-fetch") and skips
# encryption entirely — no Content-Encoding header, no body.
# `subject`: VAPID's contact URI, "mailto:you@example.com" or an
# "https://" URL the push service's operator can reach if this server
# misbehaves (RFC 8292 §2's own recommendation).
# `ttl_seconds`: how long the push service should retain the message if
# the browser is offline (RFC 8030 §5.2); 0 means "deliver now or drop".
public fn send(subscription: PushSubscription, payload: String, vapid: EcP256KeyPair, subject: String, ttl_seconds: Int) -> Result(HttpResponse)
    String: auth_header = vapid_authorization_header(subscription.endpoint, subject, vapid) bail fn(e: WebPushError) => HttpError(e.message)
    String: headers = "Authorization: " + auth_header + "\r\nTTL: " + (ttl_seconds as String) + "\r\n"
    match payload.len() == 0
        true =>
            Array(Byte): empty_body = []
            return net.http.request("POST", subscription.endpoint, headers, empty_body)
        false =>
            Array(Byte): body = encrypt_payload(core.bytes.from_string(payload), subscription) bail fn(e: WebPushError) => HttpError(e.message)
            headers = headers + "Content-Encoding: aes128gcm\r\nContent-Type: application/octet-stream\r\n"
            return net.http.request("POST", subscription.endpoint, headers, body)
