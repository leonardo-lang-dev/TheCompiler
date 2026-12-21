# sdk_rest_routing_test.leo — coverage for net.rest's route table
# (parse_routes_yaml, match_route, path_has_any_match, path_param),
# request body parsing, and response helpers. Real end-to-end network
# service+client coverage lives in tests/sdk_rest_test.leo — this file is
# pure in-memory + one temp-file fixture, no sockets.
module tests.sdk_rest_routing_test

import net.rest
import net.http
import core.json
import core.bytes
import os.fs
import core.testing

const String: FIXTURE_PATH = "/tmp/leo_rest_routing_test_routes.yaml"

fn write_fixture(text: String) -> ()
    match os.fs.open_write(FIXTURE_PATH)
        Err(e: IOError) => ()
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(text))
            f.close()
    return ()

# Compiles a raw route table once, recording a failure and falling back
# to an empty table rather than aborting the whole test run — `run()`
# returns Int here, not Result, so there's no `bail` to reach for; this
# keeps every existing assertion below at its own original nesting level
# instead of wrapping the whole rest of the function one level deeper.
fn compile_or_empty(t: TestReport, raw: Array(RestRoute)) -> Array(CompiledRoute)
    match net.rest.compile_routes(raw)
        Ok(compiled: Array(CompiledRoute)) => return compiled
        Err(e: RestConfigError) =>
            t.assert_true("routes compile: " + e.message, false)
            return []

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── parse_routes_yaml: happy path ────────────────────────────────────
    write_fixture("routes:\n  - path: /users/{id}\n    verb: GET\n    handler: get_user\n  - path: /users\n    verb: POST\n    handler: create_user\n  - path: /health\n    verb: GET\n    handler: health\n")
    match net.rest.parse_routes_yaml(FIXTURE_PATH)
        Ok(raw_routes: Array(RestRoute)) =>
            t.assert_eq_int("route count", raw_routes.len(), 3)
            Array(CompiledRoute): routes = compile_or_empty(t, raw_routes)

            # ── match_route: path param extraction ───────────────────────
            match net.rest.match_route(routes, "/users/42", "GET")
                Some(m: MatchedRoute) =>
                    t.assert_eq_string("matched handler_key", m.handler_key, "get_user")
                    match net.rest.path_param(m.path_params, "id")
                        Some(v: String) => t.assert_eq_string("path param id", v, "42")
                        None => t.assert_true("path param id present", false)
                None => t.assert_true("GET /users/42 matches", false)

            # ── match_route: plain literal path, no params ────────────────
            match net.rest.match_route(routes, "/users", "POST")
                Some(m: MatchedRoute) =>
                    t.assert_eq_string("POST /users handler_key", m.handler_key, "create_user")
                    t.assert_eq_int("POST /users has no path params", m.path_params.len(), 0)
                None => t.assert_true("POST /users matches", false)

            # ── match_route: wrong verb on a real path -> no match ────────
            match net.rest.match_route(routes, "/users/42", "DELETE")
                Some(m: MatchedRoute) => t.assert_true("DELETE /users/42 should not match (verb not declared)", false)
                None => t.assert_true("DELETE /users/42 correctly unmatched", true)

            # ── path_has_any_match: 404 vs 405 distinction ────────────────
            t.assert_true("path_has_any_match true for /users/42 (any verb)", net.rest.path_has_any_match(routes, "/users/42"))
            t.assert_false("path_has_any_match false for /nonexistent", net.rest.path_has_any_match(routes, "/nonexistent"))

            # ── match_route: differing segment count never matches ───────
            match net.rest.match_route(routes, "/users/42/extra", "GET")
                Some(m: MatchedRoute) => t.assert_true("/users/42/extra should not match /users/{id}", false)
                None => t.assert_true("/users/42/extra correctly unmatched (segment count)", true)

            # ── match_route: unmatched path ───────────────────────────────
            match net.rest.match_route(routes, "/nonexistent", "GET")
                Some(m: MatchedRoute) => t.assert_true("/nonexistent should not match", false)
                None => t.assert_true("/nonexistent correctly unmatched", true)

        Err(e: RestConfigError) => t.assert_true("route fixture parses: " + e.message, false)

    # ── compile_route: regex routes ───────────────────────────────────────
    match net.rest.compile_route(RestRoute("/items/(?<id>[0-9]+)", "GET", "get_item", true))
        Err(e: RestConfigError) => t.assert_true("valid regex route compiles: " + e.message, false)
        Ok(regex_route: CompiledRoute) =>
            match net.rest.compile_route(RestRoute("/items", "POST", "create_item", false))
                Err(e: RestConfigError) => t.assert_true("literal route compiles: " + e.message, false)
                Ok(literal_route: CompiledRoute) =>
                    Array(CompiledRoute): mixed = [regex_route, literal_route]

                    # Named-group path param extraction.
                    match net.rest.match_route(mixed, "/items/42", "GET")
                        Some(m: MatchedRoute) =>
                            t.assert_eq_string("regex route matched handler_key", m.handler_key, "get_item")
                            match net.rest.path_param(m.path_params, "id")
                                Some(v: String) => t.assert_eq_string("regex route path param id", v, "42")
                                None => t.assert_true("regex route path param id present", false)
                        None => t.assert_true("GET /items/42 matches regex route", false)

                    # Full-match requirement: trailing content after what the
                    # pattern itself matches must reject the match, not
                    # silently accept a partial/prefix match.
                    match net.rest.match_route(mixed, "/items/42/extra", "GET")
                        Some(m: MatchedRoute) => t.assert_true("/items/42/extra should not match (partial match rejected)", false)
                        None => t.assert_true("/items/42/extra correctly unmatched (full-match required)", true)

                    # A path the regex's character class genuinely rejects
                    # (non-digit id) — not merely a length mismatch.
                    match net.rest.match_route(mixed, "/items/abc", "GET")
                        Some(m: MatchedRoute) => t.assert_true("/items/abc should not match [0-9]+ id", false)
                        None => t.assert_true("/items/abc correctly unmatched (character class)", true)

                    # A literal route in the SAME table still matches normally
                    # alongside a regex route — the two dispatch paths coexist.
                    match net.rest.match_route(mixed, "/items", "POST")
                        Some(m: MatchedRoute) => t.assert_eq_string("literal route alongside regex route", m.handler_key, "create_item")
                        None => t.assert_true("POST /items matches literal route", false)

                    t.assert_true("path_has_any_match true for /items/42 (regex route)", net.rest.path_has_any_match(mixed, "/items/42"))
                    t.assert_false("path_has_any_match false for /items/abc (regex rejects)", net.rest.path_has_any_match(mixed, "/items/abc"))

    # ── compile_route: malformed pattern raises (Err), not a silent skip ──
    match net.rest.compile_route(RestRoute("/bad/(?<unterminated", "GET", "h", true))
        Ok(c: CompiledRoute) => t.assert_true("malformed regex route is rejected, not silently accepted", false)
        Err(e: RestConfigError) => t.assert_true("malformed regex route rejected: " + e.message, true)

    # Exact-duplicate (path, verb, is_regex) triple detection is
    # `driver.rest_gateway`'s own responsibility at route-registration time
    # (docs/rest-callable-design.md — "at driver init"), not `net.rest.
    # compile_routes`'s: this module only compiles each route's pattern
    # once, it doesn't police the table for conflicts. Covered by that
    # driver's own tests (task #246), not here.

    # ── parse_routes_yaml: config errors ─────────────────────────────────
    write_fixture("routes:\n  - path: /x\n    verb: TRACE\n    handler: h\n")
    match net.rest.parse_routes_yaml(FIXTURE_PATH)
        Ok(routes: Array(RestRoute)) => t.assert_true("unsupported verb is rejected", false)
        Err(e: RestConfigError) => t.assert_true("unsupported verb rejected: " + e.message, true)

    write_fixture("routes:\n  - verb: GET\n    handler: h\n")
    match net.rest.parse_routes_yaml(FIXTURE_PATH)
        Ok(routes: Array(RestRoute)) => t.assert_true("missing path field is rejected", false)
        Err(e: RestConfigError) => t.assert_true("missing path field rejected: " + e.message, true)

    write_fixture("routes:\n  - path: no-leading-slash\n    verb: GET\n    handler: h\n")
    match net.rest.parse_routes_yaml(FIXTURE_PATH)
        Ok(routes: Array(RestRoute)) => t.assert_true("path without leading slash is rejected", false)
        Err(e: RestConfigError) => t.assert_true("path without leading slash rejected: " + e.message, true)

    write_fixture("not_routes: []\n")
    match net.rest.parse_routes_yaml(FIXTURE_PATH)
        Ok(routes: Array(RestRoute)) => t.assert_true("missing top-level 'routes' key is rejected", false)
        Err(e: RestConfigError) => t.assert_true("missing 'routes' key rejected: " + e.message, true)

    match net.rest.parse_routes_yaml("/tmp/leo_rest_routing_test_does_not_exist.yaml")
        Ok(routes: Array(RestRoute)) => t.assert_true("missing file is rejected", false)
        Err(e: RestConfigError) => t.assert_true("missing file rejected: " + e.message, true)

    os.fs.delete(FIXTURE_PATH)

    # ── Response helpers ──────────────────────────────────────────────────
    HttpResponse: ok_resp = net.rest.ok_json("{\"a\":1}")
    t.assert_eq_int("ok_json status", ok_resp.status, 200)

    HttpResponse: st = net.rest.status_json(201, "{\"created\":true}")
    t.assert_eq_int("status_json status", st.status, 201)

    HttpResponse: bad = net.rest.bad_request("bad \"quoted\" input")
    t.assert_eq_int("bad_request status", bad.status, 400)
    t.assert_true("bad_request body is escaped JSON", core.bytes.to_string(bad.body) == "{\"error\":\"bad \\\"quoted\\\" input\"}")

    HttpResponse: nf = net.rest.not_found_route()
    t.assert_eq_int("not_found_route status", nf.status, 404)

    HttpResponse: mna = net.rest.method_not_allowed()
    t.assert_eq_int("method_not_allowed status", mna.status, 405)

    HttpResponse: ie = net.rest.internal_error("boom")
    t.assert_eq_int("internal_error status", ie.status, 500)

    RestResponse: rr = RestResponse(201, "{\"ok\":true}")
    HttpResponse: converted = net.rest.to_http_response(rr)
    t.assert_eq_int("to_http_response status", converted.status, 201)
    t.assert_true("to_http_response body", core.bytes.to_string(converted.body) == "{\"ok\":true}")

    # ── core.json.stringify: round-trips parse -> stringify -> parse ─────
    match core.json.parse("{\"name\":\"leonardo\",\"count\":3,\"tags\":[\"a\",\"b\"],\"active\":true,\"note\":null}")
        Ok(doc: JsonValue) =>
            String: encoded = core.json.stringify(doc)
            match core.json.parse(encoded)
                Ok(doc2: JsonValue) =>
                    match doc2.get("name")
                        Some(v: JsonValue) =>
                            match v.as_string()
                                Some(s: String) => t.assert_eq_string("stringify round-trip name", s, "leonardo")
                                None => t.assert_true("stringify round-trip name is a string", false)
                        None => t.assert_true("stringify round-trip name present", false)
                    match doc2.get("tags")
                        Some(tags: JsonValue) => t.assert_eq_int("stringify round-trip tags length", tags.len(), 2)
                        None => t.assert_true("stringify round-trip tags present", false)
                Err(e: JsonError) => t.assert_true("stringify output re-parses: " + e.message, false)
        Err(e: JsonError) => t.assert_true("stringify fixture parses: " + e.message, false)

    match core.json.parse("null")
        Ok(nullval: JsonValue) => t.assert_eq_string("stringify scalar null", core.json.stringify(nullval), "null")
        Err(e: JsonError) => t.assert_true("null literal parses", false)

    t.print_summary("net.rest (route table, matching, response helpers, core.json.stringify)")
    return t.failed
