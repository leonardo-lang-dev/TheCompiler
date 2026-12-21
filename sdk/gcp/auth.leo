# gcp.auth — Credentials: obtaining the OAuth2 bearer token any Google
# Cloud REST API call needs.
#
# Extracted into the SDK proper rather than living inside a single
# `packages/gcp-*` package. History: `gcp.firestore.auth` and
# `gcp.secretmanager.auth` each carried an independent, hand-copied
# version of this exact logic — a deliberate choice at the time
# ("independently shippable packages," see both modules' own former
# header comments, still visible in git history) for two copies. A
# third GCP package (`gcp.pubsub`) needing the identical logic crossed
# the threshold where duplication stopped paying for itself: three
# copies of the same JWT-bearer flow is a bug waiting to be fixed twice
# and missed the third time, not independent shippability. Same
# category of move as `crypto.rsa` itself living in `sdk/crypto/`
# instead of being duplicated per package that needs RS256 — this is
# SDK-tier shared infrastructure now, available to every package with
# zero dependency declaration (SDK modules always are; see
# `docs/package-manager.md` — that mechanism is for external git deps
# between independent repos, not for sibling packages in this one).
#
# Three supported modes:
#
#   - static_token(t):    caller already has a token from anywhere
#                          (`gcloud auth print-access-token`, a sidecar,
#                          whatever) — works everywhere, no expiry
#                          tracking (the caller owns refreshing it).
#   - metadata_server():  fetches one from the GCE/GKE metadata server —
#                          zero configuration, but ONLY resolves when this
#                          process is actually running on GCP compute
#                          (GCE/GKE/Cloud Run) AND that compute resource's
#                          attached service account was granted a scope
#                          covering the API being called (`cloud-platform`
#                          covers all of them; a narrower scope is a real,
#                          unremarkable configuration that gets a token
#                          successfully here but a 403 from the API itself
#                          — an ordinary Result, not something this module
#                          can detect ahead of time, since the metadata
#                          server has no API to ask "what scopes will you
#                          actually hand out"). `metadata.google.internal`
#                          is not a public DNS name; off GCP, access_token()
#                          simply returns Err on the very first call.
#   - service_account_key(json_key):
#                          the classic service-account-JSON-key flow —
#                          works anywhere (no GCP compute needed), signs a
#                          self-issued JWT with the key's own RSA private
#                          key (RS256) and exchanges it for a bearer token
#                          via Google's OAuth2 JWT-bearer grant (RFC 7523).
#                          See crypto.rsa's own header comment for why RSA
#                          is an FFI wrapper around OpenSSL rather than a
#                          pure-Leonardo reimplementation.
#
# Interface, not `type`: needs behavior (cached-token expiry check +
# refresh), which a `type`'s scalar fields alone can't carry. Every method
# here — public and private — is `sync` deliberately: this object's state
# (a bearer token, a cache expiry) must never be distributed to another
# node by the scheduler, and `sync` is this SDK's existing idiom for "same
# node, same thread, no write-back ambiguity".
module gcp.auth

import net.http
import core.json
import core.bytes
import os.time
import crypto.rsa
import crypto.encoding

const Int: AUTH_MODE_STATIC = 0
const Int: AUTH_MODE_METADATA_SERVER = 1
const Int: AUTH_MODE_SERVICE_ACCOUNT_KEY = 2

const String: METADATA_TOKEN_URL = "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token"

# Google's own documented default OAuth2 token endpoint — every real
# service-account JSON key's own "token_uri" field already carries this
# exact value, but a caller-supplied key that omits it (a hand-built test
# fixture, say) still gets a working default rather than an Err.
const String: DEFAULT_TOKEN_URI = "https://oauth2.googleapis.com/token"

const String: CLOUD_PLATFORM_SCOPE = "https://www.googleapis.com/auth/cloud-platform"

# `{"alg":"RS256","typ":"JWT"}`, base64url, fixed — precomputed once, the
# same "constant JWT header" convention net.webpush.leo's own
# JWT_HEADER_B64 already establishes for its ES256 VAPID JWT.
const String: JWT_HEADER_B64 = "eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9"

# A self-issued JWT-bearer assertion is valid for at most 1 hour (Google's
# own documented limit) — this module always requests the max.
const Int: JWT_LIFETIME_S = 3600

# Refresh this many ms before the token's own reported expiry, so a
# request that starts just before expiry doesn't race a token that goes
# stale mid-flight.
const Int: EARLY_REFRESH_MARGIN_MS = 30000

type AuthError(message: String)

# Wire-shape DTOs for the compiler's declarative JSON codec (docs/
# status.md, "JSON codec") — decoded/encoded via .deserialize_json_string()/
# .serialize_json() below instead of hand-rolled JsonValue.get()/
# .as_string() extraction. `Option` fields mean "genuinely absent is a
# valid decode" (never a business-rule error by itself); each caller
# still enforces its own required-field/default rules explicitly.
type TokenResponseFields(access_token: Option(String), expires_in: Option(Int))
type ServiceAccountKeyFields(client_email: String, private_key: String, token_uri: Option(String))

public interface Credentials
    Int: mode
    String: static_tok
    String: cached_token
    Int: expires_at_ms
    String: sa_client_email
    String: sa_private_key_pem
    String: sa_token_uri

    public sync fn access_token() -> Result(String)
        match mode == AUTH_MODE_STATIC
            true => return Ok(static_tok)
            false => ()
        match cached_token.len() > 0 and os.time.now_millis() < expires_at_ms
            true => return Ok(cached_token)
            false => ()
        match mode == AUTH_MODE_SERVICE_ACCOUNT_KEY
            true =>
                String: fresh = fetch_service_account_token() bail fn(e: AuthError) => e
                cached_token = fresh
                return Ok(fresh)
            false => ()
        String: fresh = fetch_metadata_token() bail fn(e: AuthError) => e
        cached_token = fresh
        return Ok(fresh)

    sync fn fetch_metadata_token() -> Result(String)
        Array(Byte): empty = []
        match net.http.request("GET", METADATA_TOKEN_URL, "Metadata-Flavor: Google\r\n", empty)
            Err(e: HttpError) => return Err(AuthError(message: "metadata server unreachable (this auth mode only works when running on GCP compute — GCE/GKE/Cloud Run): " + e.message))
            Ok(resp: HttpResponse) =>
                match resp.status == 200
                    false => return Err(AuthError(message: "metadata server returned HTTP status " + (resp.status as String)))
                    true => return parse_token_response(resp.body)

    # Google's own documented JWT-bearer grant (RFC 7523 §2.1): a
    # self-signed JWT, asserting this service account's own identity, is
    # exchanged directly for an access token — no separate "authorization"
    # round trip the way a normal 3-legged OAuth2 flow needs, since the
    # service account is authenticating as itself, not on behalf of a
    # separate end user.
    sync fn fetch_service_account_token() -> Result(String)
        String: jwt = build_service_account_jwt()
        String: form_body = "grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=" + jwt
        Array(Byte): body = core.bytes.from_string(form_body)
        String: hdr = "Content-Type: application/x-www-form-urlencoded\r\n"
        match net.http.request("POST", sa_token_uri, hdr, body)
            Err(e: HttpError) => return Err(AuthError(message: "service-account token exchange failed (POST " + sa_token_uri + "): " + e.message))
            Ok(resp: HttpResponse) =>
                match resp.status == 200
                    false => return Err(AuthError(message: "token endpoint returned HTTP status " + (resp.status as String)))
                    true => return parse_token_response(resp.body)

    # base64url(header) + "." + base64url(claims) + "." + base64url(RS256
    # signature) — the exact JWS compact-serialization shape RFC 7523
    # requires. `iat`/`exp` span the maximum Google allows (1 hour);
    # there is no `sub` claim (that's for domain-wide-delegation
    # impersonation, out of scope here — `iss` alone is this service
    # account's own identity).
    sync fn build_service_account_jwt() -> String
        Int: now_s = os.time.now_millis() / 1000
        Int: exp_s = now_s + JWT_LIFETIME_S
        String: claims = "{\"iss\":\"" + core.json.escape_string(sa_client_email) + "\",\"scope\":\"" + CLOUD_PLATFORM_SCOPE + "\",\"aud\":\"" + core.json.escape_string(sa_token_uri) + "\",\"iat\":" + (now_s as String) + ",\"exp\":" + (exp_s as String) + "}"
        String: claims_b64 = crypto.encoding.to_base64url(core.bytes.from_string(claims))
        String: signing_input = JWT_HEADER_B64 + "." + claims_b64
        Array(Byte): sig = crypto.rsa.sign(core.bytes.from_string(signing_input), core.bytes.from_string(sa_private_key_pem))
        String: sig_b64 = crypto.encoding.to_base64url(sig)
        return signing_input + "." + sig_b64

    # Shared by both the metadata-server AND service-account-key paths —
    # Google's token endpoint returns the identical
    # `{"access_token":...,"expires_in":...}` shape either way. Both
    # fields are `Option` here (not required by the JSON codec itself):
    # `access_token` is checked as a required BUSINESS rule below (an
    # empty-string default has the same "missing" meaning `.get()`
    # returning `None` used to), `expires_in` genuinely defaults to 3600
    # when absent.
    sync fn parse_token_response(body: Array(Byte)) -> Result(String)
        match TokenResponseFields.deserialize_json_string(core.bytes.to_string(body))
            Err(e: JsonError) => return Err(AuthError(message: "malformed token endpoint response: " + e.message))
            Ok(f: TokenResponseFields) =>
                String: tok = f.access_token otherwise ""
                match tok.len() == 0
                    true => return Err(AuthError(message: "token endpoint response missing 'access_token'"))
                    false => ()
                Int: expires_in_s = f.expires_in otherwise 3600
                expires_at_ms = os.time.now_millis() + (expires_in_s * 1000) - EARLY_REFRESH_MARGIN_MS
                return Ok(tok)

public fn static_token(token: String) -> Credentials
    return Credentials(mode: AUTH_MODE_STATIC, static_tok: token, cached_token: "", expires_at_ms: 0, sa_client_email: "", sa_private_key_pem: "", sa_token_uri: "")

public fn metadata_server() -> Credentials
    return Credentials(mode: AUTH_MODE_METADATA_SERVER, static_tok: "", cached_token: "", expires_at_ms: 0, sa_client_email: "", sa_private_key_pem: "", sa_token_uri: "")

# Parses a service-account JSON key file's own contents (the exact bytes
# Google's console/`gcloud iam service-accounts keys create` hands you)
# and returns Credentials that sign+exchange a fresh JWT-bearer assertion
# whenever access_token() is called with no valid cached token. Only
# "client_email"/"private_key" are required; "token_uri" falls back to
# Google's own documented default if the key file omits it. Every other
# field in the file (`project_id`, `private_key_id`, `client_id`, `type`)
# is metadata this module has no use for.
public fn service_account_key(json_key: String) -> Result(Credentials)
    match ServiceAccountKeyFields.deserialize_json_string(json_key)
        Err(e: JsonError) => return Err(AuthError(message: "malformed service-account JSON key: " + e.message))
        Ok(f: ServiceAccountKeyFields) =>
            String: token_uri = f.token_uri otherwise DEFAULT_TOKEN_URI
            return Ok(Credentials(mode: AUTH_MODE_SERVICE_ACCOUNT_KEY, static_tok: "", cached_token: "", expires_at_ms: 0, sa_client_email: f.client_email, sa_private_key_pem: f.private_key, sa_token_uri: token_uri))
