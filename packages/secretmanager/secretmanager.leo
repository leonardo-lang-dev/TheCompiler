# gcp.secretmanager.secretmanager — the actual REST client: secret CRUD +
# version lifecycle (add/access/get/list/enable/disable/destroy), on top
# of gcp.secretmanager.secret's wire marshaling and gcp.auth's bearer
# token, via net.http. Every request/response shape was
# pulled directly from Google's own official API Discovery document
# (https://secretmanager.googleapis.com/$discovery/rest?version=v1), not
# assumed — the same "verify, don't guess" habit that root-caused the
# net.http framing bug and the real-time Listen investigation elsewhere
# in this SDK.
#
# v1 scope (see README.md for the full list): secret create/get/list/
# delete, version add/access/get/list/enable/disable/destroy. No labels/
# tags/ttl/rotation/CMEK/IAM policy bindings/`patch` partial updates —
# the same "documented, deliberate gaps" discipline every other package
# here already follows, not oversights.
module gcp.secretmanager.secretmanager

import net.http
import core.json
import core.bytes
import core.strings
import gcp.secretmanager.secret as secret
import gcp.auth as auth

type SecretManagerClient(project_id: String, creds: Credentials, api_base: String)
type SecretManagerError(message: String, status: Int)
type SecretListResult(secrets: Array(Secret), next_page_token: String)
type SecretVersionListResult(versions: Array(SecretVersion), next_page_token: String)

# Real Secret Manager's own fixed REST host — same "explicit, never
# hardcoded past this one named constant" shape as
# gcp.firestore.firestore.PRODUCTION_API_BASE/s3.S3Config.endpoint.
# Secret Manager has no local emulator (unlike Firestore — `gcloud
# emulators` only offers `firestore`/`spanner`), so `api_base` has no
# "point at localhost" use today, but is still taken explicitly rather
# than hardcoded, for the same reason every other client in this SDK
# already does: a future project-scoped proxy/mock, or a differently
# versioned endpoint, needs no code change here.
public const String: PRODUCTION_API_BASE = "https://secretmanager.googleapis.com/v1"

public fn new_client(project_id: String, creds: Credentials, api_base: String) -> SecretManagerClient
    return SecretManagerClient(project_id, creds, api_base)

fn secrets_url(c: SecretManagerClient, trailing_path: String) -> String
    return c.api_base + "/projects/" + c.project_id + "/secrets" + trailing_path

fn auth_header(c: SecretManagerClient) -> Result(String)
    String: tok = c.creds.access_token() bail fn(e: AuthError) => SecretManagerError(message: "auth: " + e.message, status: 0)
    return Ok("Authorization: Bearer " + tok + "\r\n")

fn is_success(status: Int) -> Bool
    return status >= 200 and status < 300

# ── RFC 3986 percent-encoding for a single path/query SEGMENT — same
# primitive gcp.firestore.document.percent_encode_segment already is,
# duplicated rather than shared (no reusable percent-*encoder* exists
# anywhere in core/net, and coupling two independently-shippable GCP
# client packages together just to share one small helper is the wrong
# trade — same reasoning `gcp.firestore.document`'s own copy of this
# already documents, borrowed from `s3.sigv4`). A secret ID is restricted
# by Secret Manager itself to letters/digits/hyphen/underscore (never
# needs escaping), but a `pageToken` value is opaque server-issued data
# and a `version` alias/number is caller-supplied — both get this
# treatment for the same reason `document.leo`'s does. ─────────────────
fn percent_encode_segment(s: String) -> String
    String: out = ""
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = s.byte_at(i)
        match is_unreserved(b)
            true =>
                out = out + core.strings.char_at(s, i)
            false =>
                out = out + "%" + hex_upper_digit((b >> 4) & 15) + hex_upper_digit(b & 15)
        i = i + 1
    return out

fn is_unreserved(b: Int) -> Bool
    return (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 45 or b == 95 or b == 46 or b == 126

sync fn hex_upper_digit(nibble: Int) -> String
    Int: v = when
        nibble < 10 => 48 + nibble
        _ => 55 + nibble
    Byte: vb = v as Byte
    return vb as String

# Secret Manager's own error body shape is identical to Firestore's:
# {"error":{"code":N,"message":"...","status":"..."}}. Falls back to a
# bare "HTTP <status>" message if the body isn't that shape.
fn error_from_response(resp: HttpResponse) -> SecretManagerError
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return SecretManagerError(message: "HTTP " + (resp.status as String), status: resp.status)
        Ok(j: JsonValue) =>
            match j.get("error")
                None => return SecretManagerError(message: "HTTP " + (resp.status as String), status: resp.status)
                Some(errv: JsonValue) =>
                    String: msg = "HTTP " + (resp.status as String)
                    match errv.get("message")
                        None => ()
                        Some(mv: JsonValue) =>
                            match mv.as_string()
                                Some(s: String) =>
                                    msg = s
                                None => ()
                    return SecretManagerError(message: msg, status: resp.status)

fn decode_secret_response(resp: HttpResponse) -> Result(Secret)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(SecretManagerError(message: "malformed secret JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) => return Ok(secret.decode_secret(j))

fn decode_secret_version_response(resp: HttpResponse) -> Result(SecretVersion)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(SecretManagerError(message: "malformed secret version JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) => return Ok(secret.decode_secret_version(j))

# ── create_secret ────────────────────────────────────────────────────────

public fn create_secret(c: SecretManagerClient, secret_id: String) -> Result(Secret)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "?secretId=" + percent_encode_segment(secret_id))
    Array(Byte): body = core.bytes.from_string(secret.encode_create_secret_body())
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_secret_response(resp)

# ── get_secret ────────────────────────────────────────────────────────────

public fn get_secret(c: SecretManagerClient, secret_id: String) -> Result(Secret)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_secret_response(resp)

# ── list_secrets ──────────────────────────────────────────────────────────

public fn list_secrets(c: SecretManagerClient, page_size: Int, page_token: String) -> Result(SecretListResult)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "")
    Array(String): qparts = []
    match page_size > 0
        true =>
            qparts.append("pageSize=" + (page_size as String))
        false => ()
    match page_token.len() > 0
        true =>
            qparts.append("pageToken=" + percent_encode_segment(page_token))
        false => ()
    match qparts.len() > 0
        true =>
            url = url + "?" + core.strings.join(qparts, "&")
        false => ()
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_list_response(resp)

fn decode_list_response(resp: HttpResponse) -> Result(SecretListResult)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(SecretManagerError(message: "malformed list response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            Array(Secret): secrets = []
            match j.get("secrets")
                None => ()
                Some(arr: JsonValue) =>
                    Int: i = 0
                    Int: n = arr.len()
                    loop
                        match i >= n
                            true => break
                            false => ()
                        match arr.at(i)
                            None => ()
                            Some(sv: JsonValue) =>
                                secrets.append(secret.decode_secret(sv))
                        i = i + 1
            String: next_token = ""
            match j.get("nextPageToken")
                None => ()
                Some(v: JsonValue) =>
                    match v.as_string()
                        Some(s: String) =>
                            next_token = s
                        None => ()
            return Ok(SecretListResult(secrets: secrets, next_page_token: next_token))

# ── delete_secret ─────────────────────────────────────────────────────────
#
# Deletes the Secret AND every one of its SecretVersions — there is no
# separate "delete just the metadata, keep the versions" operation in the
# real API.
public fn delete_secret(c: SecretManagerClient, secret_id: String) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id))
    Array(Byte): empty = []
    match net.http.request("DELETE", url, hdr, empty)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

# ── add_secret_version ───────────────────────────────────────────────────

public fn add_secret_version(c: SecretManagerClient, secret_id: String, payload: Array(Byte)) -> Result(SecretVersion)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id) + ":addVersion")
    Array(Byte): body = core.bytes.from_string(secret.encode_add_version_body(payload))
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_secret_version_response(resp)

# ── access_secret_version ────────────────────────────────────────────────
#
# `version`: a decimal version number as a string (e.g. "1"), or the
# literal alias `"latest"` — both are genuine, documented Secret Manager
# version identifiers, not a convenience this module invents; no special
# handling needed here either way, the REST path segment is identical.
# Returns the raw payload bytes directly (not a `SecretVersion` — this is
# the one call whose whole point is the PAYLOAD, not metadata about a
# version, mirroring the real API's own `AccessSecretVersionResponse`
# shape, which is `{name, payload}` with the metadata trimmed to just the
# resource name).
public fn access_secret_version(c: SecretManagerClient, secret_id: String, version: String) -> Result(Array(Byte))
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id) + "/versions/" + percent_encode_segment(version) + ":access")
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_access_response(resp)

fn decode_access_response(resp: HttpResponse) -> Result(Array(Byte))
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(SecretManagerError(message: "malformed access response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            match secret.decode_access_payload(j)
                Err(e: SecretError) => return Err(SecretManagerError(message: e.message, status: resp.status))
                Ok(data: Array(Byte)) => return Ok(data)

# ── get_secret_version ───────────────────────────────────────────────────
#
# Metadata only (name/state/createTime) — never the payload; that's
# `access_secret_version`'s own job, matching the real API's own split
# between `versions.get` (metadata) and `versions.access` (payload).
public fn get_secret_version(c: SecretManagerClient, secret_id: String, version: String) -> Result(SecretVersion)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id) + "/versions/" + percent_encode_segment(version))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_secret_version_response(resp)

# ── list_secret_versions ─────────────────────────────────────────────────

public fn list_secret_versions(c: SecretManagerClient, secret_id: String, page_size: Int, page_token: String) -> Result(SecretVersionListResult)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id) + "/versions")
    Array(String): qparts = []
    match page_size > 0
        true =>
            qparts.append("pageSize=" + (page_size as String))
        false => ()
    match page_token.len() > 0
        true =>
            qparts.append("pageToken=" + percent_encode_segment(page_token))
        false => ()
    match qparts.len() > 0
        true =>
            url = url + "?" + core.strings.join(qparts, "&")
        false => ()
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_version_list_response(resp)

fn decode_version_list_response(resp: HttpResponse) -> Result(SecretVersionListResult)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(SecretManagerError(message: "malformed version list response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            Array(SecretVersion): versions = []
            match j.get("versions")
                None => ()
                Some(arr: JsonValue) =>
                    Int: i = 0
                    Int: n = arr.len()
                    loop
                        match i >= n
                            true => break
                            false => ()
                        match arr.at(i)
                            None => ()
                            Some(vv: JsonValue) =>
                                versions.append(secret.decode_secret_version(vv))
                        i = i + 1
            String: next_token = ""
            match j.get("nextPageToken")
                None => ()
                Some(v: JsonValue) =>
                    match v.as_string()
                        Some(s: String) =>
                            next_token = s
                        None => ()
            return Ok(SecretVersionListResult(versions: versions, next_page_token: next_token))

# ── version lifecycle: enable / disable / destroy ────────────────────────
#
# All three are POST actions with an EMPTY JSON request body (`{}` —
# Secret Manager's own `Enable`/`Disable`/`DestroySecretVersionRequest`
# messages carry no fields at all in v1, just the resource path), so
# they share one helper differing only in which REST verb suffix they
# hit. `destroy` is IRREVERSIBLE (the payload is gone for good — the
# version's own metadata still exists, in DESTROYED state, but
# `access_secret_version` on it is a permanent `Err` from then on);
# `enable`/`disable` toggle a version between ENABLED/DISABLED and are
# fully reversible either direction.
public fn enable_secret_version(c: SecretManagerClient, secret_id: String, version: String) -> Result(SecretVersion)
    return version_action(c, secret_id, version, "enable")

public fn disable_secret_version(c: SecretManagerClient, secret_id: String, version: String) -> Result(SecretVersion)
    return version_action(c, secret_id, version, "disable")

public fn destroy_secret_version(c: SecretManagerClient, secret_id: String, version: String) -> Result(SecretVersion)
    return version_action(c, secret_id, version, "destroy")

fn version_action(c: SecretManagerClient, secret_id: String, version: String, verb: String) -> Result(SecretVersion)
    String: hdr = auth_header(c) bail fn(e: SecretManagerError) => e
    String: url = secrets_url(c, "/" + percent_encode_segment(secret_id) + "/versions/" + percent_encode_segment(version) + ":" + verb)
    Array(Byte): body = core.bytes.from_string("{}")
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(SecretManagerError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_secret_version_response(resp)
