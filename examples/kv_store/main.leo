# examples/kv_store/main.leo — task #5 of the "10 real programs" list:
# a CRUD key-value REST API backed by S3 persistence.
#
# The S3 client (`s3.sigv4`/`s3.s3`) is a real fetched dependency, not
# in-tree code — this directory's own `leonardo.toml` declares it
# (`https://github.com/leonardo-lang-dev/packages`, `path = "s3"` — see
# docs/status.md's "Package manager: packages/postgres/packages/s3
# externalized to standalone repos"): pure Leonardo AWS Signature V4
# signing (`s3.sigv4`) plus a REST client over `net.http` (`s3.s3`),
# already validated against real AWS example vectors and a real running
# S3-compatible server before being externalized
# (`packages/s3/{sigv4,s3}_test.leo`, still in-tree as the source it was
# cut from). `runtime/demo_kv_store.sh` runs the real package-manager
# flow (docs/package-manager.md) to fetch it — see examples/etl_pipeline's
# own header for the identical pattern applied to `db.postgres` (same
# source repo, `path = "postgres"`).
#
# Backend: `moto_server` (`pip3 install moto[server]`, then `moto_server
# -p 5001`) — a real local AWS-API-compatible mock, the same "tiny/simple
# S3 object storage gateway" `packages/s3/README.md`'s own testing
# section already establishes as this package's test double (no real AWS
# account touched, ever). See runtime/demo_kv_store.sh.
#
# Every value is stored as one S3 object (bucket configurable, key =
# the KV key verbatim) — genuinely durable across process restarts,
# unlike an in-memory HashMap: `kill -9` the server, restart it, every
# previously-PUT key is still there (runtime/demo_kv_store.sh checks
# exactly this, mirroring examples/job_queue's own kill/resume proof for
# a different persistence mechanism).
#
# Run it (once `leonardo.lock` exists — see runtime/demo_kv_store.sh's
# fetch step):
#   moto_server -p 5001 &
#   leonardo-c run examples/kv_store/main.leo
#   curl -X PUT -d '{"value":"hello"}' http://127.0.0.1:8091/kv/greeting
#   curl http://127.0.0.1:8091/kv/greeting
#   curl http://127.0.0.1:8091/kv
#   curl -X DELETE http://127.0.0.1:8091/kv/greeting
module examples.kv_store.main

import net.tcp
import net.http_server
import net.rest
import core.json
import core.bytes
import io.console
import os.process
import s3.s3 as s3

const Int:    DEFAULT_PORT = 8091
const String: ROUTES_YAML  = "examples/kv_store/routes.yaml"

# Request/response DTOs — decoded/encoded via the compiler's declarative
# JSON codec (docs/status.md, "JSON codec") instead of hand-rolled
# JsonValue.get()/.as_string() extraction and string-concat JSON building.
type PutBody(value: String)
type ErrorResponse(error: String)
type PutResponse(key: String, stored: Bool)
type GetResponse(key: String, value: String)
type DeleteResponse(key: String, deleted: Bool)
type ListResponse(keys: Array(String))
type HealthResponse(status: String)

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int)       => return n
                Err(bad: String) => return fallback

fn env_str(name: String, fallback: String) -> String
    match os.process.env(name)
        None    => return fallback
        Some(v: String) => return v

fn s3_config() -> S3Config
    return S3Config(
        access_key: env_str("KV_S3_ACCESS_KEY", "testkey"),
        secret_key: env_str("KV_S3_SECRET_KEY", "testsecret"),
        session_token: "",
        region: env_str("KV_S3_REGION", "us-east-1"),
        endpoint: env_str("KV_S3_ENDPOINT", "http://127.0.0.1:5001")
    )

fn bucket_name() -> String
    return env_str("KV_S3_BUCKET", "leo-kv-store")

# ── Handlers ──────────────────────────────────────────────────────────

fn handle_put_key(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "key")
        None => return RestResponse(400, ErrorResponse("missing key").serialize_json())
        Some(key: String) =>
            match PutBody.deserialize_json(body)
                Err(e: JsonError) => return RestResponse(400, ErrorResponse("missing or invalid 'value' field").serialize_json())
                Ok(pb: PutBody) =>
                    Array(Byte): payload = core.bytes.from_string(pb.value)
                    match s3.put_object(s3_config(), bucket_name(), key, payload, "text/plain")
                        Err(e2: S3Error) =>
                            return RestResponse(502, ErrorResponse(e2.message).serialize_json())
                        Ok(u: ()) =>
                            return RestResponse(200, PutResponse(key, true).serialize_json())

fn handle_get_key(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "key")
        None => return RestResponse(400, ErrorResponse("missing key").serialize_json())
        Some(key: String) =>
            match s3.get_object(s3_config(), bucket_name(), key)
                Err(e: S3Error) =>
                    match e.status == 404
                        true  => return RestResponse(404, ErrorResponse("no such key").serialize_json())
                        false => return RestResponse(502, ErrorResponse(e.message).serialize_json())
                Ok(data: Array(Byte)) =>
                    String: value = core.bytes.to_string(data)
                    return RestResponse(200, GetResponse(key, value).serialize_json())

fn handle_delete_key(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "key")
        None => return RestResponse(400, ErrorResponse("missing key").serialize_json())
        Some(key: String) =>
            match s3.delete_object(s3_config(), bucket_name(), key)
                Err(e: S3Error) =>
                    return RestResponse(502, ErrorResponse(e.message).serialize_json())
                Ok(u: ()) =>
                    return RestResponse(200, DeleteResponse(key, true).serialize_json())

fn handle_list_keys(params: Array(PathParam), body: JsonValue) -> RestResponse
    match s3.list_objects_v2(s3_config(), bucket_name(), "")
        Err(e: S3Error) =>
            return RestResponse(502, ErrorResponse(e.message).serialize_json())
        Ok(objs: Array(S3ObjectSummary)) =>
            Array(String): keys = []
            Int: i = 0
            loop
                match i >= objs.len()
                    true => break
                    false => ()
                keys.append(objs.get(i).key)
                i = i + 1
            return RestResponse(200, ListResponse(keys).serialize_json())

fn handle_health(params: Array(PathParam), body: JsonValue) -> RestResponse
    return RestResponse(200, HealthResponse("ok").serialize_json())

fn dispatch(handler_key: String, params: Array(PathParam), body: JsonValue) -> RestResponse
    match handler_key
        "put_key"    => return handle_put_key(params, body)
        "get_key"    => return handle_get_key(params, body)
        "delete_key" => return handle_delete_key(params, body)
        "list_keys"  => return handle_list_keys(params, body)
        "health"     => return handle_health(params, body)
        _            => return RestResponse(500, ErrorResponse("no handler for '" + handler_key + "'").serialize_json())

future fn handle_one(conn: TcpConnection, routes: Array(RestRoute)) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            String: decoded_path = net.http_server.percent_decode(req.path)
            match net.rest.match_route(routes, decoded_path, req.method)
                Some(m: MatchedRoute) =>
                    match net.rest.parse_body(req)
                        Ok(body: JsonValue) =>
                            net.http_server.write_response(conn, net.rest.to_http_response(dispatch(m.handler_key, m.path_params, body)))
                        Err(e: JsonError) =>
                            net.http_server.write_response(conn, net.rest.bad_request(e.message))
                None =>
                    match net.rest.path_has_any_match(routes, decoded_path)
                        true  => net.http_server.write_response(conn, net.rest.method_not_allowed())
                        false => net.http_server.write_response(conn, net.rest.not_found_route())
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn accept_loop(listener: TcpListener, routes: Array(RestRoute)) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn, routes)
            Err(_) => ()
    return ()

public fn run() -> Int
    Int: port = env_int("PORT", DEFAULT_PORT)

    # Idempotent-ish: if the bucket already exists (a prior run, or a
    # pre-provisioned real AWS bucket), moto/AWS both reject the
    # create with a real S3 error whose status this demo doesn't treat
    # as fatal — persistence across restarts is the whole point (see
    # runtime/demo_kv_store.sh's kill/resume suite).
    match s3.create_bucket(s3_config(), bucket_name())
        Ok(u: ())            => io.console.println("bucket '" + bucket_name() + "' created")
        Err(e: S3Error) => io.console.println("bucket '" + bucket_name() + "' create skipped: " + e.message)

    match net.rest.parse_routes_yaml(ROUTES_YAML)
        Err(e: RestConfigError) =>
            io.console.eprintln("failed to load " + ROUTES_YAML + ": " + e.message)
            return 1
        Ok(routes: Array(RestRoute)) =>
            match net.tcp.listen(port)
                Err(e: NetError) =>
                    io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
                    return 1
                Ok(listener) =>
                    io.console.println("kv_store listening on 0.0.0.0:" + (port as String) + " (S3 endpoint: " + env_str("KV_S3_ENDPOINT", "http://127.0.0.1:5001") + ", bucket: " + bucket_name() + ")")
                    Promise(()): server = accept_loop(listener, routes)
                    Result(()): server_result = server.await()
                    return 0
