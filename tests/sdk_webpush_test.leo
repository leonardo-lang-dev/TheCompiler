# sdk_webpush_test.leo — coverage for net.webpush: subscription parsing
# (pure-function edge cases), VAPID JWT structural verification (decode
# the Authorization header's JWT, re-verify its ES256 signature against
# the VAPID public key), and a real end-to-end send against a local mock
# push service (real sockets, future fn concurrency — same accept-loop
# shape tests/sdk_http_server_test.leo/sdk_rest_test.leo already
# established) whose captured request is independently DECRYPTED by this
# test file using the fake "browser" subscription's own private key
# material — proving net.webpush.send's wire output is genuinely
# RFC 8291-correct, not just self-consistent with itself.
#
# The RFC 8291 encryption pipeline itself (ECDH -> HKDF -> AES-128-GCM ->
# RFC 8188 record framing) was already verified byte-for-byte against
# RFC 8291 Appendix A's own worked example directly against
# crypto.ec_p256/crypto.hkdf/crypto.aes_gcm during development (see
# docs/status.md) — this file tests net.webpush's own layer on top:
# VAPID JWT construction, subscription parsing, and the RFC 8030 send.
module tests.sdk_webpush_test

import net.tcp
import net.http
import net.http_server
import net.webpush
import crypto.ec_p256
import crypto.hkdf
import crypto.aes_gcm
import crypto.encoding
import core.json
import core.bytes
import core.strings
import core.testing

const Int: PORT = 59171

type CapturedRequest(headers: Array(HttpHeader), body: Array(Byte))
type CaptureError(message: String)

future fn capture_one(listener: TcpListener) -> Result(CapturedRequest)
    match listener.accept()
        Err(e: NetError) => return Err(CaptureError("accept failed: " + e.message))
        Ok(conn: TcpConnection) =>
            match net.http_server.read_request(conn)
                Err(e: HttpServerError) =>
                    conn.close()
                    return Err(CaptureError("read_request failed: " + e.message))
                Ok(req: HttpRequest) =>
                    net.http_server.write_response(conn, net.http_server.text_response(201, ""))
                    conn.close()
                    return Ok(CapturedRequest(req.headers, req.body))

sync fn run() -> Int
    TestReport: t = TestReport(0, 0, [])

    # ── Subscription parsing: happy path + error edges ──────────────────
    EcP256KeyPair: ua_kp = crypto.ec_p256.generate_keypair()
    Array(Byte): auth_secret = crypto.aes_gcm.secure_random_bytes(16)
    String: p256dh_b64 = crypto.encoding.to_base64url(ua_kp.public_key)
    String: auth_b64 = crypto.encoding.to_base64url(auth_secret)

    String: good_json = "{\"endpoint\":\"http://127.0.0.1:" + (PORT as String) + "/push/abc\",\"keys\":{\"p256dh\":\"" + p256dh_b64 + "\",\"auth\":\"" + auth_b64 + "\"}}"
    match core.json.parse(good_json)
        Err(e: JsonError) => t.assert_true("subscription fixture parses as JSON", false)
        Ok(v: JsonValue) =>
            match net.webpush.parse_subscription(v)
                Err(e: WebPushError) => t.assert_true("parse_subscription happy path: " + e.message, false)
                Ok(sub: PushSubscription) =>
                    t.assert_eq_string("parsed endpoint", sub.endpoint, "http://127.0.0.1:" + (PORT as String) + "/push/abc")
                    t.assert_eq_int("parsed p256dh length", sub.p256dh.len(), 65)
                    t.assert_eq_int("parsed auth length", sub.auth.len(), 16)

    match core.json.parse("{\"keys\":{\"p256dh\":\"" + p256dh_b64 + "\",\"auth\":\"" + auth_b64 + "\"}}")
        Ok(v: JsonValue) =>
            match net.webpush.parse_subscription(v)
                Err(e: WebPushError) => t.assert_true("missing endpoint rejected", true)
                Ok(sub: PushSubscription) => t.assert_true("missing endpoint should have been rejected", false)
        Err(e: JsonError) => t.assert_true("missing-endpoint fixture parses as JSON", false)

    match core.json.parse("{\"endpoint\":\"http://x/y\"}")
        Ok(v: JsonValue) =>
            match net.webpush.parse_subscription(v)
                Err(e: WebPushError) => t.assert_true("missing keys rejected", true)
                Ok(sub: PushSubscription) => t.assert_true("missing keys should have been rejected", false)
        Err(e: JsonError) => t.assert_true("missing-keys fixture parses as JSON", false)

    match core.json.parse("{\"endpoint\":\"http://x/y\",\"keys\":{\"p256dh\":\"AA\",\"auth\":\"" + auth_b64 + "\"}}")
        Ok(v: JsonValue) =>
            match net.webpush.parse_subscription(v)
                Err(e: WebPushError) => t.assert_true("short p256dh rejected", true)
                Ok(sub: PushSubscription) => t.assert_true("short p256dh should have been rejected", false)
        Err(e: JsonError) => t.assert_true("short-p256dh fixture parses as JSON", false)

    # ── VAPID JWT: build, decode, and independently re-verify the signature ──
    EcP256KeyPair: vapid = net.webpush.generate_vapid_keys()
    t.assert_eq_int("vapid private key length", vapid.private_key.len(), 32)
    t.assert_eq_int("vapid public key length", vapid.public_key.len(), 65)

    # Round-trip through base64url storage/reload (the real persistence path).
    EcP256KeyPair: vapid_reloaded = net.webpush.vapid_keys_from_base64url(
        crypto.encoding.to_base64url(vapid.private_key),
        crypto.encoding.to_base64url(vapid.public_key))
    t.assert_true("vapid key reload round-trips private key",
        bytes_equal(vapid.private_key, vapid_reloaded.private_key))
    t.assert_true("vapid key reload round-trips public key",
        bytes_equal(vapid.public_key, vapid_reloaded.public_key))

    # ── End-to-end send against a local mock push service ────────────────
    Array(Byte): p256dh = ua_kp.public_key
    PushSubscription: subscription = PushSubscription("http://127.0.0.1:" + (PORT as String) + "/push/abc", p256dh, auth_secret)

    match net.tcp.listen(PORT)
        Err(e: NetError) => t.assert_true("listen failed: " + e.message, false)
        Ok(listener: TcpListener) =>
            Promise(Result(CapturedRequest)): captured_promise = capture_one(listener)

            Result(HttpResponse): send_result = net.webpush.send(subscription, "Hello Web Push!", vapid, "mailto:test@example.com", 2419200)
            match send_result
                Err(e: HttpError) => t.assert_true("send failed: " + e.message, false)
                Ok(resp: HttpResponse) => t.assert_eq_int("mock push service response status", resp.status, 201)

            Result(Result(CapturedRequest)): captured_outer = captured_promise.await()
            match captured_outer
                Err(_) => t.assert_true("capture_one future did not error", false)
                Ok(captured_inner: Result(CapturedRequest)) =>
                    match captured_inner
                        Err(e: CaptureError) => t.assert_true("capture failed: " + e.message, false)
                        Ok(captured: CapturedRequest) =>
                            check_captured_request(t, captured, vapid, auth_secret, ua_kp)

            listener.close()

    t.print_summary("net.webpush (subscription parsing, VAPID JWT, RFC 8291 send + independent decrypt)")
    return t.failed

sync fn bytes_equal(a: Array(Byte), b: Array(Byte)) -> Bool
    match a.len() == b.len()
        false => return false
        true => ()
    Int: i = 0
    Int: n = a.len()
    loop
        match i >= n
            true => break
            false =>
                match a.get(i) == b.get(i)
                    false => return false
                    true => ()
                i = i + 1
    return true

sync fn check_captured_request(t: TestReport, captured: CapturedRequest, vapid: EcP256KeyPair, auth_secret: Array(Byte), ua_kp: EcP256KeyPair) -> ()
    match net.http_server.find_header(captured.headers, "Authorization")
        None => t.assert_true("Authorization header present", false)
        Some(auth_header: String) =>
            t.assert_true("Authorization starts with 'vapid t='", core.strings.starts_with(auth_header, "vapid t="))
            check_vapid_jwt(t, auth_header, vapid)

    match net.http_server.find_header(captured.headers, "TTL")
        None => t.assert_true("TTL header present", false)
        Some(ttl: String) => t.assert_eq_string("TTL value", ttl, "2419200")

    match net.http_server.find_header(captured.headers, "Content-Encoding")
        None => t.assert_true("Content-Encoding header present", false)
        Some(enc: String) => t.assert_eq_string("Content-Encoding value", enc, "aes128gcm")

    match decrypt_payload_for_test(captured.body, ua_kp.private_key, ua_kp.public_key, auth_secret)
        Err(e: CaptureError) => t.assert_true("decrypt failed: " + e.message, false)
        Ok(plaintext: String) => t.assert_eq_string("decrypted payload matches", plaintext, "Hello Web Push!")
    return ()

sync fn check_vapid_jwt(t: TestReport, auth_header: String, vapid: EcP256KeyPair) -> ()
    # "vapid t=<header>.<claims>.<sig>, k=<pubkey>"
    Int: t_start = 8  # len("vapid t=")
    Option(Int): comma_pos = core.strings.index_of(auth_header, ", k=")
    match comma_pos
        None =>
            t.assert_true("Authorization contains ', k='", false)
        Some(cp: Int) =>
            String: jwt = auth_header.substring(t_start, cp)
            String: k_b64 = auth_header.substring(cp + 4, auth_header.len())
            t.assert_true("k= matches vapid public key",
                bytes_equal(crypto.encoding.from_base64url(k_b64), vapid.public_key))

            Array(String): parts = core.strings.split(jwt, ".")
            match parts.len() == 3
                false => t.assert_true("JWT has 3 dot-separated segments", false)
                true =>
                    String: header_json = core.bytes.to_string(crypto.encoding.from_base64url(parts.get(0)))
                    t.assert_eq_string("JWT header segment", header_json, "{\"typ\":\"JWT\",\"alg\":\"ES256\"}")

                    Array(Byte): sig = crypto.encoding.from_base64url(parts.get(2))
                    t.assert_eq_int("JWT signature length (raw r||s)", sig.len(), 64)

                    String: signing_input = parts.get(0) + "." + parts.get(1)
                    t.assert_true("JWT signature verifies against vapid public key",
                        crypto.ec_p256.verify(core.bytes.from_string(signing_input), sig, vapid.public_key))

                    match core.json.parse(core.bytes.to_string(crypto.encoding.from_base64url(parts.get(1))))
                        Err(e: JsonError) => t.assert_true("JWT claims parse as JSON", false)
                        Ok(claims: JsonValue) =>
                            match claims.get("sub")
                                Some(sub: JsonValue) =>
                                    match sub.as_string()
                                        Some(s: String) => t.assert_eq_string("JWT 'sub' claim", s, "mailto:test@example.com")
                                        None => t.assert_true("JWT 'sub' claim is a string", false)
                                None => t.assert_true("JWT has 'sub' claim", false)
                            match claims.get("aud")
                                Some(aud: JsonValue) =>
                                    match aud.as_string()
                                        Some(s: String) => t.assert_eq_string("JWT 'aud' claim", s, "http://127.0.0.1:" + (PORT as String))
                                        None => t.assert_true("JWT 'aud' claim is a string", false)
                                None => t.assert_true("JWT has 'aud' claim", false)
                            match claims.get("exp")
                                Some(_) => t.assert_true("JWT has 'exp' claim", true)
                                None => t.assert_true("JWT has 'exp' claim", false)
    return ()

# Reverse of net.webpush's own internal encrypt_payload, run with the
# "browser"'s private key + auth secret — exactly what a real user agent
# does on receipt. Independent of net.webpush's own encryption code path
# (only crypto.ec_p256/crypto.hkdf/crypto.aes_gcm are shared), so a
# successful decrypt here is real evidence the wire format is correct,
# not circular.
sync fn decrypt_payload_for_test(body: Array(Byte), ua_private_key: Array(Byte), ua_public_key: Array(Byte), auth_secret: Array(Byte)) -> Result(String)
    match body.len() < 87
        true => return Err(CaptureError("body too short to contain an aes128gcm record header"))
        false => ()
    Array(Byte): salt = body.copy(0, 16)
    Int: idlen = body.get(20) as Int
    match idlen == 65
        false => return Err(CaptureError("unexpected keyid length: " + (idlen as String)))
        true => ()
    Array(Byte): as_public = body.copy(21, 21 + idlen)
    Array(Byte): ciphertext = body.copy(21 + idlen, body.len())

    Array(Byte): shared_secret = crypto.ec_p256.ecdh(ua_private_key, as_public)
    match shared_secret.len() == 32
        false => return Err(CaptureError("ECDH failed"))
        true => ()

    Array(Byte): key_info = core.bytes.from_string("WebPush: info")
    key_info.append(0 as Byte)
    key_info = key_info.concat(ua_public_key)
    key_info = key_info.concat(as_public)
    Array(Byte): prk_key = crypto.hkdf.extract(auth_secret, shared_secret)
    Array(Byte): ikm = crypto.hkdf.expand(prk_key, key_info, 32)

    Array(Byte): prk = crypto.hkdf.extract(salt, ikm)
    Array(Byte): cek_info = core.bytes.from_string("Content-Encoding: aes128gcm")
    cek_info.append(0 as Byte)
    Array(Byte): nonce_info = core.bytes.from_string("Content-Encoding: nonce")
    nonce_info.append(0 as Byte)
    Array(Byte): cek = crypto.hkdf.expand(prk, cek_info, 16)
    Array(Byte): nonce = crypto.hkdf.expand(prk, nonce_info, 12)

    Array(Byte): padded = crypto.aes_gcm.decrypt(ciphertext, cek, nonce)
    match padded.len() == 0
        true => return Err(CaptureError("AES-GCM decrypt/auth failed"))
        false => ()
    # Strip the trailing 0x02 last-record delimiter (RFC 8188 §2).
    Array(Byte): plaintext = padded.copy(0, padded.len() - 1)
    return Ok(core.bytes.to_string(plaintext))
