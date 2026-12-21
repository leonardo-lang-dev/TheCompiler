# sdk_rest_test.leo — end-to-end coverage for net.rest: a real YAML route
# file, a real accept-loop + future fn per connection (same boilerplate
# shape tests/sdk_http_server_test.leo already established for
# net.http_server directly), and real HTTP requests via net.http as the
# client. The dispatcher below (`dispatch`) is the reference example for
# the "application writes a small match-on-handler_key block" pattern
# net.rest's own header comment documents — and doubles as real end-to-end
# coverage for the string-literal match codegen fix (compiler/src/
# codegen.rs's gen_str_match) in its actual intended use case, not just
# the compiler's own unit tests.
module tests.sdk_rest_test

import net.tcp
import net.http
import net.http_server
import net.rest
import net.rest_client
import core.json
import core.bytes
import core.strings
import os.fs
import core.testing

const Int: PORT = 59148
const String: FIXTURE_PATH = "/tmp/leo_rest_e2e_test_routes.yaml"

fn write_fixture() -> ()
    String: text = "routes:\n  - path: /users/{id}\n    verb: GET\n    handler: get_user\n  - path: /users\n    verb: POST\n    handler: create_user\n  - path: /health\n    verb: GET\n    handler: health\n"
    match os.fs.open_write(FIXTURE_PATH)
        Err(e: IOError) => ()
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(text))
            f.close()
    return ()

# ── App-owned handlers (plain fns — net.rest never calls these directly,
# `dispatch` below does) ─────────────────────────────────────────────────

fn handle_get_user(params: Array(PathParam), body: JsonValue) -> RestResponse
    match net.rest.path_param(params, "id")
        Some(id: String) =>
            return RestResponse(200, "{\"id\":\"" + id + "\",\"name\":\"leonardo\"}")
        None =>
            return RestResponse(500, "{\"error\":\"missing id param\"}")

fn handle_create_user(params: Array(PathParam), body: JsonValue) -> RestResponse
    match body.get("name")
        Some(nameval: JsonValue) =>
            match nameval.as_string()
                Some(name: String) =>
                    return RestResponse(201, "{\"created\":true,\"name\":\"" + core.json.escape_string(name) + "\"}")
                None =>
                    return RestResponse(400, "{\"error\":\"'name' must be a string\"}")
        None =>
            return RestResponse(400, "{\"error\":\"missing 'name' field\"}")

fn handle_health(params: Array(PathParam), body: JsonValue) -> RestResponse
    return RestResponse(200, "{\"status\":\"ok\"}")

# ── App-owned dispatcher — sequential match-on-string-literal, the
# pattern net.rest's own header comment documents (gen_str_match, the
# compiler fix from this same pass). ─────────────────────────────────────
fn dispatch(handler_key: String, params: Array(PathParam), body: JsonValue) -> RestResponse
    match handler_key
        "get_user"    => return handle_get_user(params, body)
        "create_user" => return handle_create_user(params, body)
        "health"      => return handle_health(params, body)
        _             => return RestResponse(500, "{\"error\":\"no handler for '" + handler_key + "'\"}")

# ── App-owned connection handling (future fn per connection, routes
# threaded through as a plain argument — all-String fields, safe to
# deep-clone across the future fn boundary, per net.rest's own header
# comment on why it doesn't provide this loop itself). ──────────────────

future fn handle_one(conn: TcpConnection, routes: Array(CompiledRoute)) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            String: decoded_path = net.http_server.percent_decode(req.path)
            match net.rest.match_route(routes, decoded_path, req.method)
                Some(m: MatchedRoute) =>
                    match net.rest.parse_body(req)
                        Ok(body: JsonValue) =>
                            RestResponse: resp = dispatch(m.handler_key, m.path_params, body)
                            net.http_server.write_response(conn, net.rest.to_http_response(resp))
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

future fn accept_loop(listener: TcpListener, n: Int, routes: Array(CompiledRoute)) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn, routes)
            Err(_) => ()
        i = i + 1
    return ()

future fn fetch(verb: String, url: String, body: String) -> Result(HttpResponse)
    return net.rest_client.call(verb, url, body)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    write_fixture()
    match net.rest.parse_routes_yaml(FIXTURE_PATH)
        Err(e: RestConfigError) =>
            t.assert_true("route fixture parses: " + e.message, false)
        Ok(raw_routes: Array(RestRoute)) =>
            match net.rest.compile_routes(raw_routes)
                Err(e: RestConfigError) =>
                    t.assert_true("routes compile: " + e.message, false)
                Ok(routes: Array(CompiledRoute)) =>
                    match net.tcp.listen(PORT)
                        Err(e: NetError) =>
                            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
                        Ok(listener) =>
                            Promise(()): server = accept_loop(listener, 6, routes)
                            String: base = "http://127.0.0.1:" + (PORT as String)

                            # GET /users/{id} — path param extraction end to end.
                            Result(Result(HttpResponse)): r1 = fetch("GET", base + "/users/42", "").await()
                            match r1
                                Ok(inner: Result(HttpResponse)) =>
                                    match inner
                                        Ok(resp: HttpResponse) =>
                                            t.assert_eq_int("GET /users/42 status", resp.status, 200)
                                            match core.json.parse(core.bytes.to_string(resp.body))
                                                Ok(doc: JsonValue) =>
                                                    match doc.get("id")
                                                        Some(idval: JsonValue) =>
                                                            match idval.as_string()
                                                                Some(s: String) => t.assert_eq_string("GET /users/42 id", s, "42")
                                                                None => t.assert_true("GET /users/42 id is a string", false)
                                                        None => t.assert_true("GET /users/42 id present", false)
                                                Err(e: JsonError) => t.assert_true("GET /users/42 body is JSON: " + e.message, false)
                                        Err(e: HttpError) => t.assert_true("GET /users/42 http-level error: " + e.message, false)
                                Err(_) => t.assert_true("GET /users/42 future did not error", false)

                            # POST /users — request body -> handler -> response body round trip.
                            Result(Result(HttpResponse)): r2 = fetch("POST", base + "/users", "{\"name\":\"Ada\"}").await()
                            match r2
                                Ok(inner: Result(HttpResponse)) =>
                                    match inner
                                        Ok(resp: HttpResponse) =>
                                            t.assert_eq_int("POST /users status", resp.status, 201)
                                            t.assert_true("POST /users body reflects name", core.strings.contains(core.bytes.to_string(resp.body), "Ada"))
                                        Err(e: HttpError) => t.assert_true("POST /users http-level error: " + e.message, false)
                                Err(_) => t.assert_true("POST /users future did not error", false)

                            # GET /health — plain literal route, no path params.
                            Result(Result(HttpResponse)): r3 = fetch("GET", base + "/health", "").await()
                            match r3
                                Ok(inner: Result(HttpResponse)) =>
                                    match inner
                                        Ok(resp: HttpResponse) =>
                                            t.assert_eq_int("GET /health status", resp.status, 200)
                                            t.assert_true("GET /health body", core.strings.contains(core.bytes.to_string(resp.body), "\"ok\""))
                                        Err(e: HttpError) => t.assert_true("GET /health http-level error: " + e.message, false)
                                Err(_) => t.assert_true("GET /health future did not error", false)

                            # GET /nonexistent — no route recognizes this path at all -> 404.
                            Result(Result(HttpResponse)): r4 = fetch("GET", base + "/nonexistent", "").await()
                            match r4
                                Ok(inner: Result(HttpResponse)) =>
                                    match inner
                                        Ok(resp: HttpResponse) => t.assert_eq_int("GET /nonexistent status", resp.status, 404)
                                        Err(e: HttpError) => t.assert_true("GET /nonexistent http-level error: " + e.message, false)
                                Err(_) => t.assert_true("GET /nonexistent future did not error", false)

                            # DELETE /users/42 — path is real, verb isn't declared for it -> 405.
                            Result(Result(HttpResponse)): r5 = fetch("DELETE", base + "/users/42", "").await()
                            match r5
                                Ok(inner: Result(HttpResponse)) =>
                                    match inner
                                        Ok(resp: HttpResponse) => t.assert_eq_int("DELETE /users/42 status (405, not 404)", resp.status, 405)
                                        Err(e: HttpError) => t.assert_true("DELETE /users/42 http-level error: " + e.message, false)
                                Err(_) => t.assert_true("DELETE /users/42 future did not error", false)

                            # POST /users with malformed JSON body -> 400.
                            Result(Result(HttpResponse)): r6 = fetch("POST", base + "/users", "not json at all").await()
                            match r6
                                Ok(inner: Result(HttpResponse)) =>
                                    match inner
                                        Ok(resp: HttpResponse) => t.assert_eq_int("POST /users malformed body status", resp.status, 400)
                                        Err(e: HttpError) => t.assert_true("POST /users malformed body http-level error: " + e.message, false)
                                Err(_) => t.assert_true("POST /users malformed body future did not error", false)

                            Result(()): server_result = server.await()
                            listener.close()

    os.fs.delete(FIXTURE_PATH)
    t.print_summary("net.rest end-to-end (real YAML route file, real sockets, future fn concurrency)")
    return t.failed
