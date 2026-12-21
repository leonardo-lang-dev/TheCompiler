# net.rest — YAML-configured REST route matching + request/response
# bridging on top of net.http_server. Owns: parsing a route-declaration
# YAML file (core.yaml), matching an incoming request's (path, verb)
# against the declared routes with `{param}` path-template extraction,
# and building JSON HttpResponses.
#
# What this module deliberately does NOT own: dispatch. There is no
# `net.rest.serve(yaml, handlers)` taking a runtime map of handler
# lambdas — a HashMap(String, fn(...)->...) (or any container with a
# function-typed field anywhere in its transitive field graph) cannot
# safely cross a `future fn` call argument boundary in this compiler
# today (emit_deep_clone_ptr has no Fn case, compiler/src/codegen.rs).
# Since per-connection concurrency here comes from exactly that pattern
# (a `future fn handle_one(conn)` per accepted connection, same as
# net.http_server's own documented boilerplate-the-caller-writes shape —
# see that module's header comment), the application writes its own
# small dispatcher — a `match handler_key { "get_user" => ..., ... }`
# block — using the `handler_key: String` this module's match_route
# extracts from the matched route. See tests/sdk_rest_test.leo for the
# full reference shape.
module net.rest

import core.yaml
import core.json
import core.strings
import core.bytes
import os.fs
import net.http
import net.http_server
import core.regex

# `is_regex: false` (the only value every pre-existing call site passes)
# keeps this exactly the literal-segment/`{name}` route it always was —
# see `is_param_segment`/`segments_match` below, unchanged. `is_regex:
# true` treats `path_template` as a real core.regex pattern instead (named
# groups via `(?<name>...)`, that engine's own existing syntax), matched
# with a REQUIRED FULL MATCH (match_route below) rather than "contains a
# match somewhere" — see CompiledRoute/compile_route for why a `RestRoute`
# alone isn't enough to dispatch against efficiently.
public type RestRoute(path_template: String, verb: String, handler_key: String, is_regex: Bool)

# A `RestRoute` is just declarative data (and the one thing genuinely
# worth keeping YAML-serializable, hand-editable, and cheap to construct).
# Matching an `is_regex` route needs a COMPILED `core.regex.Regex`, and
# compiling a pattern is not free — doing it on every incoming request
# would make regex routes silently expensive as traffic grows. compile_route/
# compile_routes below do this exactly once per route; match_route/
# path_has_any_match consume the compiled form, never the raw one, so
# there is no code path left that could accidentally recompile per request.
public type CompiledRoute(route: RestRoute, compiled: Option(Regex))

public type PathParam(name: String, value: String)
type MatchedRoute(handler_key: String, path_params: Array(PathParam))
type RestConfigError(message: String)

# What a handler returns: an HTTP status code plus a JSON-formatted body
# string. Leonardo has no multi-return, so this is the (status, body)
# carrier decision #3's "verb + path params + body -> status + body"
# handler signature needs — see to_http_response below for the bridge
# back to net.http_server.HttpResponse.
public type RestResponse(status: Int, body: String)

# The standard `Err` payload for a REST `callable` fn (docs/rest-callable-
# design.md §7): `Err(RestError(404, "user not found"))` maps to that
# EXACT status plus `{"error": "user not found"}` (the same `ErrorBody`
# shape `bad_request`/`not_found_route`/etc. below already produce) — real
# per-error status control from day one, not gRPC's original v1
# concession of one fixed code for every `Err` (docs/grpc-callable-
# design.md's own note on that). `driver.rest_gateway` recognizes this
# type the same way the gRPC bridge recognizes a conforming error type
# (compiler/src/codegen.rs's `callable_known_err_type`): by field shape,
# not by import — see that module's own doc comment for how.
public type RestError(status: Int, message: String)

# Named status constants purely for readability at call sites (`Err(
# RestError(HTTP_NOT_FOUND, "..."))` reads better than a bare `404`) —
# every one of these is also already a literal this module itself uses
# internally (bad_request/not_found_route/method_not_allowed/
# internal_error below), so they can't drift out of sync with this
# module's own behavior.
public const Int: HTTP_OK = 200
public const Int: HTTP_CREATED = 201
public const Int: HTTP_BAD_REQUEST = 400
public const Int: HTTP_NOT_FOUND = 404
public const Int: HTTP_METHOD_NOT_ALLOWED = 405
public const Int: HTTP_INTERNAL_ERROR = 500
public const Int: HTTP_NOT_IMPLEMENTED = 501

# ── Loading the route table ─────────────────────────────────────────────────

fn is_known_verb(v: String) -> Bool
    match v
        "GET"    => return true
        "POST"   => return true
        "PUT"    => return true
        "DELETE" => return true
        "PATCH"  => return true
        _        => return false

# Extracts a required string field from a YAML mapping entry, naming the
# route's index in any error (routes are otherwise unnamed until a
# handler_key exists, so the index is the only identifying information
# available while still validating the entry that would supply one).
#
# Both unwraps go through named locals, never `return X bail ...`
# directly — that direct-return shape is what originally reproduced a
# real crash here (E036, added to the compiler specifically because of
# this function — see docs/status.md's "net/rest.leo's
# require_string_field" and CLAUDE.md's ownership section). The bind-
# then-return form below is the one `bail` idiom this codebase always
# uses and is what E036 now enforces at compile time.
fn require_string_field(route_entry: YamlValue, field: String, route_idx: Int) -> Result(String)
    YamlValue: v = route_entry.get(field) bail fn() => RestConfigError("route " + (route_idx as String) + ": missing '" + field + "'")
    String: s = v.as_string() bail fn() => RestConfigError("route " + (route_idx as String) + ": '" + field + "' must be a string")
    return Ok(s)

public fn parse_routes_yaml(path: String) -> Result(Array(RestRoute))
    match os.fs.exists(path)
        false =>
            return Err(RestConfigError("route file not found: " + path))
        true => ()
    File: f = os.fs.open_read(path) bail fn(e: IOError) => RestConfigError("cannot open route file: " + path)
    Array(Byte): raw = f.read_all()
    f.close()
    String: text = core.bytes.to_string(raw)
    YamlValue: doc = core.yaml.parse(text) bail fn(e: YamlError) => RestConfigError("YAML parse error at line " + (e.line as String) + ": " + e.message)
    YamlValue: routes_val = doc.get("routes") bail fn() => RestConfigError("route file missing top-level 'routes' key")
    match routes_val.is_sequence()
        false =>
            return Err(RestConfigError("'routes' must be a sequence"))
        true =>
            return build_route_table(routes_val)

fn build_route_table(routes_val: YamlValue) -> Result(Array(RestRoute))
    Array(RestRoute): out = []
    Int: n = routes_val.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        YamlValue: route_entry = routes_val.at(i) bail fn() => RestConfigError("route " + (i as String) + ": internal index error")
        match route_entry.is_mapping()
            false =>
                return Err(RestConfigError("route " + (i as String) + ": must be a mapping"))
            true =>
                String: path_template = require_string_field(route_entry, "path", i) bail
                String: verb = core.strings.to_upper(require_string_field(route_entry, "verb", i) bail)
                String: handler_key = require_string_field(route_entry, "handler", i) bail
                match is_known_verb(verb)
                    false =>
                        return Err(RestConfigError("route " + (i as String) + ": unsupported verb '" + verb + "'"))
                    true => ()
                match core.strings.starts_with(path_template, "/")
                    false =>
                        return Err(RestConfigError("route " + (i as String) + ": path must start with '/'"))
                    true => ()
                # Optional, additive key -- absent means false, same
                # literal-segment route every pre-existing YAML file
                # (examples/rest_routes.yaml included) already declares.
                Bool: is_regex = false
                match route_entry.get("is_regex")
                    Some(v: YamlValue) =>
                        is_regex = v.as_bool()
                    None => ()
                out.append(RestRoute(path_template, verb, handler_key, is_regex))
        i = i + 1
    return Ok(out)

# ── Path-template matching ──────────────────────────────────────────────────

# Public so net.rest_client's build_path can recognize the same `{name}`
# shape when constructing a URL from a route template — client and
# server must agree on what counts as a param segment, so this is the
# one place that decides it.
public fn is_param_segment(seg: String) -> Bool
    Int: n = seg.len()
    return n >= 2 and seg.byte_at(0) == 123 and seg.byte_at(n - 1) == 125

# Zips a route's template segments against a request path's segments —
# same core.strings.split(p, "/") approach net.http_server.is_safe_relative_
# path already uses for path-segment splitting. Segment COUNTS must match
# exactly: no trailing-slash normalization, no wildcard/catch-all segment.
# `{name}` template segments bind that request segment's value; anything
# else must match byte-for-byte. Path param values are bound from
# whatever `path` string the caller passes in verbatim — callers should
# percent_decode the request path (net.http_server.percent_decode)
# BEFORE calling this, the same order serve_static already requires for
# its own traversal guard, or a param value containing a percent-escape
# comes through undecoded.
fn segments_match(template_segs: Array(String), path_segs: Array(String)) -> Option(Array(PathParam))
    match template_segs.len() != path_segs.len()
        true => return None
        false => ()
    Array(PathParam): params = []
    Int: n = template_segs.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: t = template_segs.get(i)
        String: p = path_segs.get(i)
        match is_param_segment(t)
            true =>
                params.append(PathParam(t.substring(1, t.len() - 1), p))
            false =>
                match t == p
                    false => return None
                    true => ()
        i = i + 1
    return Some(params)

# Compiles a route's regex pattern (if any) exactly once — the caller
# (driver.rest_gateway's own init, or any hand-written net.rest-based
# server) is expected to call this once per route, at startup, and keep
# the result; match_route/path_has_any_match below never recompile.
public fn compile_route(route: RestRoute) -> Result(CompiledRoute)
    match route.is_regex
        false => return Ok(CompiledRoute(route, None))
        true =>
            Regex: re = core.regex.compile(route.path_template) bail fn(e: RegexError) => RestConfigError("route '" + route.path_template + "': " + e.describe())
            return Ok(CompiledRoute(route, Some(re)))

public fn compile_routes(routes: Array(RestRoute)) -> Result(Array(CompiledRoute))
    Array(CompiledRoute): out = []
    Int: n = routes.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        CompiledRoute: c = compile_route(routes.get(i)) bail
        out.append(c)
        i = i + 1
    return Ok(out)

# A regex route requires a FULL match — the whole path, not merely a
# substring somewhere in it — otherwise "/users/{id}"-equivalent regex
# routes like "/users/([0-9]+)" would also match "/users/42/extra" (the
# pattern matches the "/users/42" prefix) the same way a literal-segment
# route never would (segments_match already requires exact segment
# counts). Path params come from NAMED groups only — an unnamed `(...)`
# group contributes nothing to PathParam (there's no name to key it by),
# same as it would carry no meaning to a caller reading path_param(name).
fn regex_match_params(re: Regex, path: String) -> Option(Array(PathParam))
    match re.find(path)
        None => return None
        Some(m: Match) =>
            match m.match_start() == 0 and m.end() == path.len()
                false => return None
                true =>
                    Array(PathParam): params = []
                    Array(String): names = re.list_group_names()
                    Int: n = names.len()
                    Int: i = 0
                    loop
                        match i >= n
                            true => break
                            false => ()
                        String: name = names.get(i)
                        match name == ""
                            true => ()
                            false =>
                                match m.group(i)
                                    Some(v: String) => params.append(PathParam(name, v))
                                    None => ()
                        i = i + 1
                    return Some(params)

public fn match_route(routes: Array(CompiledRoute), path: String, verb: String) -> Option(MatchedRoute)
    Array(String): path_segs = core.strings.split(path, "/")
    Int: n = routes.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        CompiledRoute: c = routes.get(i)
        match c.route.verb == verb
            true =>
                match c.compiled
                    Some(re: Regex) =>
                        match regex_match_params(re, path)
                            Some(params: Array(PathParam)) =>
                                return Some(MatchedRoute(c.route.handler_key, params))
                            None => ()
                    None =>
                        Array(String): template_segs = core.strings.split(c.route.path_template, "/")
                        match segments_match(template_segs, path_segs)
                            Some(params: Array(PathParam)) =>
                                return Some(MatchedRoute(c.route.handler_key, params))
                            None => ()
            false => ()
        i = i + 1
    return None

# Path matched SOME route (any verb) but not this exact (path, verb)
# pair — lets a caller distinguish 404 (nothing recognizes this path at
# all) from 405 (the path is real, this verb isn't declared for it),
# RFC 7231 §6.5.5's own distinction.
public fn path_has_any_match(routes: Array(CompiledRoute), path: String) -> Bool
    Array(String): path_segs = core.strings.split(path, "/")
    Int: n = routes.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        CompiledRoute: c = routes.get(i)
        match c.compiled
            Some(re: Regex) =>
                match regex_match_params(re, path)
                    Some(params: Array(PathParam)) => return true
                    None => ()
            None =>
                Array(String): template_segs = core.strings.split(c.route.path_template, "/")
                match segments_match(template_segs, path_segs)
                    Some(params: Array(PathParam)) => return true
                    None => ()
        i = i + 1
    return false

public fn path_param(params: Array(PathParam), key: String) -> Option(String)
    Int: i = 0
    Int: n = params.len()
    loop
        match i >= n
            true => break
            false => ()
        match params.get(i).name == key
            true => return Some(params.get(i).value)
            false => ()
        i = i + 1
    return None

# ── Request body parsing ────────────────────────────────────────────────────

public fn parse_body(req: HttpRequest) -> Result(JsonValue)
    match req.body.len() == 0
        true => return core.json.parse("null")
        false => return core.json.parse(core.bytes.to_string(req.body))

# ── Response building ───────────────────────────────────────────────────────
# `body_json` is a JSON-formatted string the caller assembles by hand — a
# `type`'s own `.serialize_json()` (the compiler's declarative JSON codec,
# docs/status.md) for a caller with a fixed response shape, or
# core.json.stringify for building a JsonValue tree's String form without
# hand-rolling every field. This module's own fixed `{"error":"..."}"`
# shape below uses the same codec, via a tiny local ErrorBody type.

type ErrorBody(error: String)

public fn ok_json(body_json: String) -> HttpResponse
    return net.http_server.json_response(200, body_json)

public fn status_json(status: Int, body_json: String) -> HttpResponse
    return net.http_server.json_response(status, body_json)

public fn bad_request(message: String) -> HttpResponse
    return net.http_server.json_response(400, ErrorBody(message).serialize_json())

public fn not_found_route() -> HttpResponse
    return net.http_server.json_response(404, ErrorBody("not found").serialize_json())

public fn method_not_allowed() -> HttpResponse
    return net.http_server.json_response(405, ErrorBody("method not allowed").serialize_json())

public fn internal_error(message: String) -> HttpResponse
    return net.http_server.json_response(500, ErrorBody(message).serialize_json())

public fn to_http_response(r: RestResponse) -> HttpResponse
    return net.http_server.json_response(r.status, r.body)

# Mirrors to_http_response above, for the RestError side of a callable
# fn's Result — reuses the same ErrorBody JSON shape every other error
# helper in this file already produces, so a client sees one consistent
# `{"error": "..."}` shape regardless of which path produced the 4xx/5xx.
public fn rest_error_to_http_response(e: RestError) -> HttpResponse
    return net.http_server.json_response(e.status, ErrorBody(e.message).serialize_json())

# General-purpose sibling of bad_request/not_found_route/method_not_
# allowed/internal_error above, for a caller (driver.rest_gateway) that
# only learns the status at RUNTIME rather than having one of those
# fixed statuses baked in at the call site — `ErrorBody` stays private to
# this module (ordinary field-privacy hygiene), so a cross-module caller
# needs this instead of constructing `ErrorBody` itself.
public fn error_response(status: Int, message: String) -> HttpResponse
    return net.http_server.json_response(status, ErrorBody(message).serialize_json())
