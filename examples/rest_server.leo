# examples/rest_server.leo — a REST API defined by examples/rest_routes.yaml,
# served over net.http_server.
#
# Deliberately single-node here (a plain `future fn` accept loop, same
# shape tests/sdk_http_server_test.leo/tests/sdk_rest_test.leo already
# use) rather than examples/webserver.leo's cluster-wide `.serve()` +
# Stream(Int) + Arc B propagation ceremony — net.rest itself has no
# cluster-specific integration (routing/dispatch are plain synchronous
# functions), and `.serve()` is an orthogonal net.tcp capability any
# handler, REST included, could opt into exactly the way webserver.leo
# already demonstrates. Kept out here to keep this example's focus on
# net.rest's own value: a YAML route file plus a small, explicit,
# compiler-checked dispatcher, not a second cluster-propagation demo.
#
# Run it:
#   leonardo-c run examples/rest_server.leo
#   curl http://127.0.0.1:8080/users/42
#   curl -X POST -d '{"name":"Ada"}' http://127.0.0.1:8080/users
#   curl http://127.0.0.1:8080/health
#   curl -i http://127.0.0.1:8080/nonexistent   # 404
#   curl -i -X DELETE http://127.0.0.1:8080/users/42   # 405 (path is real, verb isn't)
module examples.rest_server

import net.tcp
import net.http_server
import net.rest
import core.json
import io.console
import os.process

const Int: DEFAULT_PORT = 8080
const String: ROUTES_YAML = "examples/rest_routes.yaml"

# Request/response DTOs — decoded/encoded via the compiler's declarative
# JSON codec (docs/status.md, "JSON codec") instead of hand-rolled
# JsonValue.get()/.as_string() extraction and string-concat JSON building.
type UserResponse(id: String, name: String)
type CreateUserBody(name: String)
type CreatedResponse(created: Bool, name: String)
type ErrorResponse(error: String)
type HealthResponse(status: String)

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int) => return n
                Err(bad: String) => return fallback

# ── Handlers — plain functions, nothing REST-specific about their own
# shape; net.rest never calls these directly, `dispatch` below does. ────

fn handle_get_user(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "id")
        Some(id: String) =>
            return RestResponse(200, UserResponse(id, "leonardo").serialize_json())
        None =>
            return RestResponse(500, ErrorResponse("missing id param").serialize_json())

fn handle_create_user(params: Array(PathParam), body: JsonValue) -> RestResponse
    match CreateUserBody.deserialize_json(body)
        Ok(req: CreateUserBody) =>
            return RestResponse(201, CreatedResponse(true, req.name).serialize_json())
        Err(e: JsonError) =>
            return RestResponse(400, ErrorResponse("missing or invalid 'name' field").serialize_json())

fn handle_health(params: Array(PathParam), body: JsonValue) -> RestResponse
    return RestResponse(200, HealthResponse("ok").serialize_json())

# ── Dispatcher — the small, explicit, compiler-checked block net.rest's
# own header comment documents as the pattern to write: a match on the
# handler_key net.rest.match_route extracts from the YAML-declared
# routes. ─────────────────────────────────────────────────────────────
fn dispatch(handler_key: String, params: Array(PathParam), body: JsonValue) -> RestResponse
    match handler_key
        "get_user"    => return handle_get_user(params, body)
        "create_user" => return handle_create_user(params, body)
        "health"      => return handle_health(params, body)
        _             => return RestResponse(500, ErrorResponse("no handler for '" + handler_key + "'").serialize_json())

future fn handle_one(conn: TcpConnection, routes: Array(CompiledRoute)) -> ()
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
                        true =>
                            net.http_server.write_response(conn, net.rest.method_not_allowed())
                        false =>
                            net.http_server.write_response(conn, net.rest.not_found_route())
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn accept_loop(listener: TcpListener, routes: Array(CompiledRoute)) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn, routes)
            Err(_) => ()
    return ()

public fn run() -> Int
    Int: port = env_int("PORT", DEFAULT_PORT)

    match net.rest.parse_routes_yaml(ROUTES_YAML)
        Err(e: RestConfigError) =>
            io.console.eprintln("failed to load " + ROUTES_YAML + ": " + e.message)
            return 1
        Ok(raw_routes: Array(RestRoute)) =>
            match net.rest.compile_routes(raw_routes)
                Err(e: RestConfigError) =>
                    io.console.eprintln("failed to compile routes from " + ROUTES_YAML + ": " + e.message)
                    return 1
                Ok(routes: Array(CompiledRoute)) =>
                    match net.tcp.listen(port)
                        Err(e: NetError) =>
                            io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
                            return 1
                        Ok(listener) =>
                            io.console.println("REST API listening on 0.0.0.0:" + (port as String) + " (" + (routes.len() as String) + " routes from " + ROUTES_YAML + ")")
                            Promise(()): server = accept_loop(listener, routes)
                            Result(()): server_result = server.await()
                            return 0
