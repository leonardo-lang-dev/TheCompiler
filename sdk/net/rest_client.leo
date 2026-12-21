# net.rest_client — REST client, two flavors:
#
# 1. Generic JSON-over-HTTP convenience layer (`call`/`get_json`/
#    `post_json`/`put_json`/`patch_json`/`delete_json`/
#    `parse_json_response`) — thin wrappers over net.http, for calling
#    ANY REST API, not tied to a particular route YAML.
# 2. A client derived from a service's own route YAML (`find_route`/
#    `build_path`/`call_route`) — no runtime reflection/codegen exists in
#    Leonardo, so "derived" means: the SAME parsed RestRoute table
#    (net.rest.parse_routes_yaml, the identical YAML file the service
#    itself loads) is the single source of truth for both sides. A
#    developer writes a thin, named wrapper per endpoint over
#    `call_route`, informed by that shared table — closing the drift risk
#    a hand-typed client URL string would have against the service's own
#    declared path template.
module net.rest_client

import net.http
import net.rest
import core.json
import core.bytes
import core.strings

# ── Generic JSON-over-HTTP convenience layer ────────────────────────────────

public fn call(verb: String, url: String, body_json: String) -> Result(HttpResponse)
    Array(Byte): body_bytes = core.bytes.from_string(body_json)
    String: headers = ""
    match body_bytes.len() > 0
        true =>
            headers = "Content-Type: application/json\r\n"
        false => ()
    return net.http.request(verb, url, headers, body_bytes)

public fn get_json(url: String) -> Result(HttpResponse)
    Array(Byte): empty = []
    return net.http.request("GET", url, "", empty)

public fn post_json(url: String, body_json: String) -> Result(HttpResponse)
    return call("POST", url, body_json)

public fn put_json(url: String, body_json: String) -> Result(HttpResponse)
    return call("PUT", url, body_json)

public fn patch_json(url: String, body_json: String) -> Result(HttpResponse)
    return call("PATCH", url, body_json)

public fn delete_json(url: String) -> Result(HttpResponse)
    Array(Byte): empty = []
    return net.http.request("DELETE", url, "", empty)

public fn parse_json_response(resp: HttpResponse) -> Result(JsonValue)
    match resp.body.len() == 0
        true => return core.json.parse("null")
        false => return core.json.parse(core.bytes.to_string(resp.body))

# ── YAML-derived client ──────────────────────────────────────────────────────

type PathBuildError(message: String)

public fn find_route(routes: Array(RestRoute), handler_key: String) -> Option(RestRoute)
    Int: i = 0
    Int: n = routes.len()
    loop
        match i >= n
            true => break
            false => ()
        match routes.get(i).handler_key == handler_key
            true => return Some(routes.get(i))
            false => ()
        i = i + 1
    return None

# Fills a route's `{param}` segments from `path_values`, IN ORDER (the
# order `{param}` segments appear in the template, left to right) — not
# by name, since the caller already knows which endpoint it's calling and
# in what order its own params make sense to pass. Literal segments pass
# through unchanged. Errs if the value count doesn't exactly match the
# template's placeholder count, in either direction.
public fn build_path(route: RestRoute, path_values: Array(String)) -> Result(String)
    Array(String): segs = core.strings.split(route.path_template, "/")
    String: out = ""
    Int: value_idx = 0
    Int: n = segs.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: seg = segs.get(i)
        match i > 0
            true =>
                out = out + "/"
            false => ()
        match net.rest.is_param_segment(seg)
            true =>
                match value_idx >= path_values.len()
                    true => return Err(PathBuildError("not enough path values for template '" + route.path_template + "'"))
                    false => ()
                out = out + path_values.get(value_idx)
                value_idx = value_idx + 1
            false =>
                out = out + seg
        i = i + 1
    match value_idx != path_values.len()
        true => return Err(PathBuildError("too many path values for template '" + route.path_template + "'"))
        false => ()
    return Ok(out)

public fn call_route(base_url: String, route: RestRoute, path_values: Array(String), body_json: String) -> Result(HttpResponse)
    String: path = build_path(route, path_values) bail fn(e: PathBuildError) => HttpError(e.message)
    return call(route.verb, base_url + path, body_json)
