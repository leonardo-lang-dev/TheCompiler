# examples/webpush_demo.leo — a tiny application server that pushes a
# notification to a browser via net.webpush (RFC 8030/8291/8292).
#
# Real Web Push needs three pieces working together, demonstrated here:
#   1. VAPID identity keys, generated once and persisted (regenerating
#      them every run would make every push service treat this server
#      as a brand-new, unrecognized sender each time).
#   2. A subscription endpoint: the browser calls
#      `pushManager.subscribe(...)`, then POSTs the resulting
#      PushSubscription JSON here so the server can remember it.
#   3. A send path: whenever this server has something to tell that
#      browser, it calls net.webpush.send with the stored subscription.
#
# This demo keeps (2) and (3) in one process for clarity — a real
# deployment would persist subscriptions in a database and call send()
# from whatever background job actually has news to deliver.
#
# Run it:
#   leonardo-c run examples/webpush_demo.leo
#   curl -X POST -d '{"endpoint":"https://push.example.com/abc","keys":{"p256dh":"<b64url 65 bytes>","auth":"<b64url 16 bytes>"}}' \
#        http://127.0.0.1:8081/subscribe
#   curl -X POST -d 'Hello from Leonardo!' http://127.0.0.1:8081/notify
#
# (A real browser subscription's p256dh/auth values come from
# PushSubscription.toJSON().keys — this demo has no browser to talk to,
# so /notify against a fake endpoint will fail at the HTTP POST step,
# which is expected; the VAPID JWT and RFC 8291 encryption steps before
# that both still run for real, which is what tests/sdk_webpush_test.leo
# verifies end-to-end against a mock server.)
module examples.webpush_demo

import net.tcp
import net.http
import net.http_server
import net.webpush
import crypto.ec_p256
import crypto.encoding
import core.json
import core.bytes
import os.fs
import os.process
import io.console

const Int: DEFAULT_PORT = 8081
const String: VAPID_KEY_FILE = "examples/.webpush_vapid_keys.json"
const String: VAPID_SUBJECT = "mailto:ops@example.com"

# Decoded/encoded via the compiler's declarative JSON codec (docs/
# status.md, "JSON codec") instead of hand-rolled JsonValue.get()/
# .as_string() extraction and string-concat JSON building.
type VapidKeyFile(private_key: String, public_key: String)

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int) => return n
                Err(bad: String) => return fallback

# ── VAPID key persistence — generate once, reuse forever ────────────────

fn load_or_create_vapid_keys() -> EcP256KeyPair
    match os.fs.exists(VAPID_KEY_FILE)
        true =>
            match os.fs.open_read(VAPID_KEY_FILE)
                Err(e: IOError) =>
                    io.console.eprintln("failed to open " + VAPID_KEY_FILE + ", generating fresh keys")
                    return generate_and_save_vapid_keys()
                Ok(f: File) =>
                    Array(Byte): raw = f.read_all()
                    f.close()
                    match VapidKeyFile.deserialize_json_string(core.bytes.to_string(raw))
                        Err(e: JsonError) => return generate_and_save_vapid_keys()
                        Ok(doc: VapidKeyFile) =>
                            return net.webpush.vapid_keys_from_base64url(doc.private_key, doc.public_key)
        false => return generate_and_save_vapid_keys()

fn generate_and_save_vapid_keys() -> EcP256KeyPair
    EcP256KeyPair: kp = net.webpush.generate_vapid_keys()
    String: doc = VapidKeyFile(crypto.encoding.to_base64url(kp.private_key), crypto.encoding.to_base64url(kp.public_key)).serialize_json()
    match os.fs.open_write(VAPID_KEY_FILE)
        Err(e: IOError) =>
            io.console.eprintln("could not persist VAPID keys to " + VAPID_KEY_FILE + " (will regenerate next run)")
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(doc))
            f.close()
    return kp

# ── In-memory subscription store — one slot, demo-only ───────────────────
#
# Module-level `static` variables must be link-time literal-initialized
# (Int/Float/Bool/String only, no `None`/constructor calls) — so the
# single stored subscription is kept as three flat, literal-typed
# statics instead of one `static Option(PushSubscription)`, and
# rebuilt into a PushSubscription value on demand.

static Bool: has_subscription = false
static String: stored_endpoint = ""
static String: stored_p256dh_b64 = ""
static String: stored_auth_b64 = ""

fn handle_subscribe(body: JsonValue) -> HttpResponse
    match net.webpush.parse_subscription(body)
        Err(e: WebPushError) =>
            return net.http_server.text_response(400, "bad subscription: " + e.message)
        Ok(sub: PushSubscription) =>
            stored_endpoint = sub.endpoint
            stored_p256dh_b64 = crypto.encoding.to_base64url(sub.p256dh)
            stored_auth_b64 = crypto.encoding.to_base64url(sub.auth)
            has_subscription = true
            return net.http_server.text_response(200, "subscribed")

fn handle_notify(message: String, vapid: EcP256KeyPair) -> HttpResponse
    match has_subscription
        false =>
            return net.http_server.text_response(409, "no subscription on file yet — POST /subscribe first")
        true =>
            PushSubscription: sub = PushSubscription(stored_endpoint, crypto.encoding.from_base64url(stored_p256dh_b64), crypto.encoding.from_base64url(stored_auth_b64))
            match net.webpush.send(sub, message, vapid, VAPID_SUBJECT, 2419200)
                Ok(resp: HttpResponse) =>
                    return net.http_server.text_response(200, "push service responded " + (resp.status as String))
                Err(e: HttpError) =>
                    return net.http_server.text_response(502, "push send failed: " + e.message)

fn route(req: HttpRequest, vapid: EcP256KeyPair) -> HttpResponse
    match req.method == "POST" and req.path == "/subscribe"
        true =>
            match core.json.parse(core.bytes.to_string(req.body))
                Err(e: JsonError) => return net.http_server.text_response(400, "invalid JSON: " + e.message)
                Ok(body: JsonValue) => return handle_subscribe(body)
        false =>
            match req.method == "POST" and req.path == "/notify"
                true => return handle_notify(core.bytes.to_string(req.body), vapid)
                false => return net.http_server.not_found()

future fn handle_one(conn: TcpConnection, vapid: EcP256KeyPair) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req, vapid))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn accept_loop(listener: TcpListener, vapid: EcP256KeyPair) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn, vapid)
            Err(_) => ()
    return ()

public fn run() -> Int
    Int: port = env_int("PORT", DEFAULT_PORT)
    EcP256KeyPair: vapid = load_or_create_vapid_keys()
    io.console.println("VAPID public key (register this with your push service / browser): " + crypto.encoding.to_base64url(vapid.public_key))

    match net.tcp.listen(port)
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("Web Push demo listening on 0.0.0.0:" + (port as String))
            Promise(()): server = accept_loop(listener, vapid)
            Result(()): server_result = server.await()
            return 0
