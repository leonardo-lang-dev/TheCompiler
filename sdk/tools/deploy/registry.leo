# tools.deploy.registry — Docker Registry API v2 client, written in
# Leonardo on top of net.http (Stage 6 of the native-OCI plan). Replaces
# shelling out to `docker pull`/`docker push`/`crane` entirely: every
# operation here is a plain HTTPS request/response, which net.http
# already speaks.
#
# Auth: registries speak the standard bearer-token challenge
# (RFC-ish, originally Docker's): an unauthenticated request comes back
# 401 with a `Www-Authenticate: Bearer realm="...",service="...",
# scope="..."` header; the client re-requests that exact realm (+ HTTP
# Basic if real credentials are given) to get a short-lived token, then
# retries the original request with `Authorization: Bearer <token>`.
# `get_manifest`/`get_blob` do this automatically and anonymously — the
# common case for public registries/images, which require an anonymous
# token even for reads (Docker Hub, ghcr.io, quay.io, self-hosted
# `registry:2` all work this way). `push_blob`/`push_manifest` take an
# already-obtained token instead: pushing always needs real credentials
# and a push-scoped token, which only the caller (knowing the actual
# credentials) can obtain via `bearer_auth`.
module tools.deploy.registry

import net.http
import core.json
import core.strings
import core.bytes
import crypto.encoding
import crypto.hashing

type RegistryError(message: String)

# A fetched manifest's raw bytes alongside its parsed form — the raw
# bytes are what any later digest/signature computation must use (never
# re-serialize a manifest you didn't author), the parsed form is for
# reading fields like `layers`/`config`.
public type ManifestFetch(body: Array(Byte), value: JsonValue)

# Extracts `key="value"` out of a WWW-Authenticate challenge's
# comma-separated parameter list (e.g. `service="registry.docker.io"`).
fn parse_challenge_param(params: String, key: String) -> Option(String)
    String: needle = key + "=\""
    match core.strings.index_of(params, needle)
        None => return None
        Some(p: Int) =>
            Int: value_start = p + needle.len()
            String: rest = params.substring(value_start, params.len())
            match core.strings.index_of(rest, "\"")
                None => return None
                Some(q: Int) => return Some(rest.substring(0, q))

# Performs the bearer-token challenge/response dance: parses `realm`/
# `service`/`scope` out of `www_authenticate`, GETs the realm with those
# as query parameters (+ HTTP Basic if `user` is non-empty), and reads
# the `token` (or `access_token`, the field name real registries actually
# use varies) out of the JSON response.
public fn bearer_auth(www_authenticate: String, user: String, pass: String) -> Result(String)
    match core.strings.starts_with(www_authenticate, "Bearer ")
        false =>
            return Err(RegistryError("unsupported auth challenge: " + www_authenticate))
        true => ()
    String: params = www_authenticate.substring(7, www_authenticate.len())
    String: realm = parse_challenge_param(params, "realm") bail fn() => RegistryError("auth challenge missing realm: " + www_authenticate)
    String: url = realm
    Bool: has_query = false
    match parse_challenge_param(params, "service")
        Some(svc: String) =>
            url = url + "?service=" + svc
            has_query = true
        None => ()
    match parse_challenge_param(params, "scope")
        Some(scope: String) =>
            match has_query
                true =>
                    url = url + "&scope=" + scope
                false =>
                    url = url + "?scope=" + scope
            has_query = true
        None => ()
    String: headers = ""
    match user.len() > 0
        true =>
            String: basic = crypto.encoding.to_base64(core.bytes.from_string(user + ":" + pass))
            headers = "Authorization: Basic " + basic + "\r\n"
        false => ()
    Array(Byte): empty = []
    HttpResponse: resp = net.http.request("GET", url, headers, empty) bail fn(e: HttpError) => RegistryError("token request failed: " + e.message)
    match resp.status == 200
        false =>
            return Err(RegistryError("token endpoint returned status " + (resp.status as String)))
        true => ()
    JsonValue: v = core.json.parse(core.bytes.to_string(resp.body)) bail fn(e2: JsonError) => RegistryError("token response is not valid JSON: " + e2.message)
    return extract_token(v)

fn extract_token(v: JsonValue) -> Result(String)
    Option(JsonValue): tok = v.get("token")
    Option(JsonValue): tok2 = v.get("access_token")
    return when
        tok is Some(t: JsonValue) and t.as_string() is Some(s: String) => Ok(s)
        tok is Some(t2: JsonValue) => Err(RegistryError("'token' field is not a string"))
        tok2 is Some(t3: JsonValue) and t3.as_string() is Some(s2: String) => Ok(s2)
        tok2 is Some(t4: JsonValue) => Err(RegistryError("'access_token' field is not a string"))
        _ => Err(RegistryError("token response missing both 'token' and 'access_token'"))

fn bearer_header(token: String) -> String
    match token.len() > 0
        true  => return "Authorization: Bearer " + token + "\r\n"
        false => return ""

# GETs a manifest by tag or digest. Tries anonymously first; on a 401,
# obtains a token via the server's own challenge (no credentials — the
# common "anonymous read token" case) and retries exactly once.
public fn get_manifest(registry: String, repo: String, reference: String) -> Result(ManifestFetch)
    return get_manifest_try(registry, repo, reference, "", true)

fn get_manifest_try(registry: String, repo: String, reference: String, token: String, allow_retry: Bool) -> Result(ManifestFetch)
    String: url = "https://" + registry + "/v2/" + repo + "/manifests/" + reference
    String: headers = "Accept: application/vnd.oci.image.manifest.v1+json\r\nAccept: application/vnd.docker.distribution.manifest.v2+json\r\n" + bearer_header(token)
    Array(Byte): empty = []
    HttpResponse: resp = net.http.request("GET", url, headers, empty) bail fn(e: HttpError) => RegistryError("manifest GET failed: " + e.message)
    match resp.status == 401 and allow_retry
        true =>
            return retry_manifest_after_challenge(registry, repo, reference, resp)
        false => ()
    match resp.status == 200
        false =>
            return Err(RegistryError("manifest GET returned status " + (resp.status as String)))
        true => ()
    JsonValue: v = core.json.parse(core.bytes.to_string(resp.body)) bail fn(e2: JsonError) => RegistryError("manifest is not valid JSON: " + e2.message)
    return Ok(ManifestFetch(resp.body, v))

fn retry_manifest_after_challenge(registry: String, repo: String, reference: String, resp: HttpResponse) -> Result(ManifestFetch)
    match net.http.find_header(resp, "Www-Authenticate")
        None =>
            return Err(RegistryError("401 response had no Www-Authenticate header"))
        Some(challenge: String) =>
            String: tok = bearer_auth(challenge, "", "") bail
            return get_manifest_try(registry, repo, reference, tok, false)

# GETs the OCI 1.1 referrers list for `digest` — every manifest that
# declares `subject: {digest: ...}` pointing at it (e.g. this pipeline's
# own signature artifacts, see tools.deploy.signer). `artifact_type`
# narrows the query registry-side via `?artifactType=`; pass "" to fetch
# every referrer regardless of type. Not every registry implements this
# endpoint yet (it's OCI 1.1, mid-2023+) — a non-200 here (404 for an
# unknown route, or a 400 from a registry that doesn't understand the
# `artifactType` query param) is a normal "not supported by this
# registry" outcome for the caller to fall back on, not a hard failure.
public fn get_referrers(registry: String, repo: String, digest: String, artifact_type: String) -> Result(JsonValue)
    return get_referrers_try(registry, repo, digest, artifact_type, "", true)

fn get_referrers_try(registry: String, repo: String, digest: String, artifact_type: String, token: String, allow_retry: Bool) -> Result(JsonValue)
    String: url = "https://" + registry + "/v2/" + repo + "/referrers/" + digest
    match artifact_type.len() > 0
        true =>
            url = url + "?artifactType=" + artifact_type
        false => ()
    String: headers = "Accept: application/vnd.oci.image.index.v1+json\r\n" + bearer_header(token)
    Array(Byte): empty = []
    HttpResponse: resp = net.http.request("GET", url, headers, empty) bail fn(e: HttpError) => RegistryError("referrers GET failed: " + e.message)
    match resp.status == 401 and allow_retry
        true =>
            String: challenge = net.http.find_header(resp, "Www-Authenticate") bail fn() => RegistryError("401 response had no Www-Authenticate header")
            String: tok = bearer_auth(challenge, "", "") bail
            return get_referrers_try(registry, repo, digest, artifact_type, tok, false)
        false => ()
    match resp.status == 200
        false =>
            return Err(RegistryError("referrers GET returned status " + (resp.status as String)))
        true => ()
    JsonValue: v = core.json.parse(core.bytes.to_string(resp.body)) bail fn(e3: JsonError) => RegistryError("referrers response is not valid JSON: " + e3.message)
    return Ok(v)

# GETs a blob by digest, verifying the response's own SHA-256 matches
# `digest` before returning it — never trust a registry's bytes silently.
public fn get_blob(registry: String, repo: String, digest: String) -> Result(Array(Byte))
    return get_blob_try(registry, repo, digest, "", true)

fn is_redirect_status(status: Int) -> Bool
    return status == 301 or status == 302 or status == 303 or status == 307 or status == 308

# Blob storage is commonly offloaded to object storage (S3/CDN) behind a
# redirect — the registry itself answers `307` with a `Location` pointing
# at a pre-signed URL, e.g. real behavior observed against Docker Hub's
# `registry-1.docker.io` in this session. The pre-signed URL carries its
# own auth (a signature in the query string) and rejects an
# `Authorization: Bearer` header on top of it, so redirect targets are
# always fetched with no auth headers at all.
fn follow_blob_redirect(registry: String, resp: HttpResponse, digest: String, depth: Int) -> Result(Array(Byte))
    match depth <= 0
        true =>
            return Err(RegistryError("too many redirects fetching blob " + digest))
        false => ()
    String: location = net.http.find_header(resp, "Location") bail fn() => RegistryError("redirect response had no Location header")
    String: target = resolve_location(registry, location)
    Array(Byte): empty = []
    HttpResponse: resp2 = net.http.request("GET", target, "", empty) bail fn(e: HttpError) => RegistryError("blob redirect GET failed: " + e.message)
    match is_redirect_status(resp2.status)
        true =>
            return follow_blob_redirect(registry, resp2, digest, depth - 1)
        false =>
            return finish_blob_get(resp2, digest)

fn finish_blob_get(resp: HttpResponse, digest: String) -> Result(Array(Byte))
    String: actual = "sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(resp.body))
    return when
        resp.status != 200 => Err(RegistryError("blob GET returned status " + (resp.status as String)))
        actual != digest => Err(RegistryError("blob digest mismatch: expected " + digest + ", got " + actual))
        _ => Ok(resp.body)

fn get_blob_try(registry: String, repo: String, digest: String, token: String, allow_retry: Bool) -> Result(Array(Byte))
    String: url = "https://" + registry + "/v2/" + repo + "/blobs/" + digest
    Array(Byte): empty = []
    HttpResponse: resp = net.http.request("GET", url, bearer_header(token), empty) bail fn(e: HttpError) => RegistryError("blob GET failed: " + e.message)
    match resp.status == 401 and allow_retry
        true =>
            String: challenge = net.http.find_header(resp, "Www-Authenticate") bail fn() => RegistryError("401 response had no Www-Authenticate header")
            String: tok = bearer_auth(challenge, "", "") bail
            return get_blob_try(registry, repo, digest, tok, false)
        false => ()
    match is_redirect_status(resp.status)
        true =>
            return follow_blob_redirect(registry, resp, digest, 5)
        false =>
            return finish_blob_get(resp, digest)

# HEAD existence check, per the registry API's own convention.
public fn blob_exists(registry: String, repo: String, digest: String, token: String) -> Bool
    String: url = "https://" + registry + "/v2/" + repo + "/blobs/" + digest
    Array(Byte): empty = []
    match net.http.request("HEAD", url, bearer_header(token), empty)
        Err(e: HttpError) => return false
        Ok(resp: HttpResponse) => return resp.status == 200

fn resolve_location(registry: String, location: String) -> String
    match core.strings.starts_with(location, "http://") or core.strings.starts_with(location, "https://")
        true  => return location
        false => return "https://" + registry + location

# Pushes `data` as a blob, skipping the upload entirely if it's already
# present (content-addressed — same bytes, same digest, nothing to do).
# `token` must already be scoped for push (obtained via `bearer_auth`
# with real credentials) — unlike the read side, this never attempts an
# anonymous retry, since a push 401 means real credentials are actually
# required. Monolithic upload (one POST to start + one PUT with the full
# body) rather than chunked PATCH — simplest correct path, every
# registry supports it as an alternative to chunked upload.
public fn push_blob(registry: String, repo: String, data: Array(Byte), token: String) -> Result(String)
    String: digest = "sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(data))
    match blob_exists(registry, repo, digest, token)
        true =>
            return Ok(digest)
        false =>
            String: start_url = "https://" + registry + "/v2/" + repo + "/blobs/uploads/"
            String: auth_header = bearer_header(token)
            Array(Byte): empty = []
            HttpResponse: resp = net.http.request("POST", start_url, auth_header, empty) bail fn(e: HttpError) => RegistryError("upload start failed: " + e.message)
            match resp.status == 202
                false =>
                    return Err(RegistryError("upload start returned status " + (resp.status as String)))
                true => ()
            String: location = net.http.find_header(resp, "Location") bail fn() => RegistryError("upload start missing Location header")
            return finish_blob_upload(registry, location, digest, auth_header, data)

fn finish_blob_upload(registry: String, location: String, digest: String, auth_header: String, data: Array(Byte)) -> Result(String)
    String: base_url = resolve_location(registry, location)
    String: sep = "?"
    match core.strings.contains(base_url, "?")
        true  =>
            sep = "&"
        false => ()
    String: put_url = base_url + sep + "digest=" + digest
    HttpResponse: resp = net.http.request("PUT", put_url, auth_header, data) bail fn(e: HttpError) => RegistryError("blob upload finalize failed: " + e.message)
    return when
        resp.status == 201 or resp.status == 202 => Ok(digest)
        _ => Err(RegistryError("blob upload finalize returned status " + (resp.status as String)))

# Pushes a manifest (or any OCI/Docker manifest-shaped document — image
# manifest, or a small artifact manifest for a signature). Returns the
# `Docker-Content-Digest` response header — the registry's own
# authoritative digest of what was actually stored — falling back to a
# locally-computed digest if a given registry doesn't send that header.
public fn push_manifest(registry: String, repo: String, reference: String, manifest_bytes: Array(Byte), media_type: String, token: String) -> Result(String)
    String: url = "https://" + registry + "/v2/" + repo + "/manifests/" + reference
    String: headers = "Content-Type: " + media_type + "\r\n" + bearer_header(token)
    HttpResponse: resp = net.http.request("PUT", url, headers, manifest_bytes) bail fn(e: HttpError) => RegistryError("manifest PUT failed: " + e.message)
    match resp.status == 201
        false =>
            return Err(RegistryError("manifest PUT returned status " + (resp.status as String)))
        true => ()
    return Ok(net.http.find_header(resp, "Docker-Content-Digest") otherwise ("sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(manifest_bytes))))
