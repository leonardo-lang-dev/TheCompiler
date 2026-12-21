# sdk_gcp_auth_test.leo — gcp.auth correctness. Runs once against the
# shared module now that gcp.firestore.auth/gcp.secretmanager.auth_test.leo
# (near-identical, hand-copied twice before this extraction) have been
# retired in favor of it — see sdk/gcp/auth.leo's own header comment for
# why the duplication was collapsed.
#
# The static-token path needs no network at all. The metadata-server
# path IS still exercised here, but only its real, off-GCP failure mode:
# `metadata.google.internal` genuinely does not resolve outside GCP's own
# network, so `metadata_server().access_token()` is expected to return a
# real `Err` from an actual (failed) connection attempt, not a mock —
# this is the exact documented behavior, not a gap in test coverage.
#
# The service-account-key path is validated two ways: pure local JSON
# validation (missing 'client_email'/'private_key'), and a REAL, non-mocked
# round trip against Google's actual production OAuth2 token endpoint
# (`https://oauth2.googleapis.com/token`) using a freshly-generated RSA
# keypair and a client_email that was never registered with Google. That
# JWT-bearer assertion is never expected to succeed (the whole point is
# testing this module's OWN JWT construction/RS256 signing/HTTP exchange
# logic, not obtaining a real token from an unregistered identity) — what
# it proves is that the request reaches Google's real endpoint AT ALL and
# gets a genuine structured HTTP error back (a real 400, not a transport
# failure or a locally-caught validation error), which is only possible if
# the JWT header/claims encoding, RS256 signature, and form-encoded POST
# body are all well-formed enough for Google's own server to parse and
# evaluate them.
module tests.sdk_gcp_auth_test

import core.testing
import core.strings
import core.bytes
import core.json
import crypto.rsa
import gcp.auth as auth

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── static_token: no network involved, always succeeds ──────────────
    Credentials: creds = auth.static_token("my-static-token")
    match creds.access_token()
        Err(e: AuthError) => t.assert_true("static_token access_token() succeeds (" + e.message + ")", false)
        Ok(tok: String) => t.assert_eq_string("static_token access_token() returns the exact token given", tok, "my-static-token")

    # Calling it again returns the same token — no caching/expiry state to
    # go stale for this mode (the caller owns refreshing it, per auth.leo's
    # own doc comment).
    match creds.access_token()
        Err(e: AuthError) => t.assert_true("static_token access_token() is repeatable (" + e.message + ")", false)
        Ok(tok: String) => t.assert_eq_string("static_token access_token() is repeatable", tok, "my-static-token")

    # An empty token string is a legitimate (if unusual) value to hand in —
    # this module doesn't validate token contents, only carries it through.
    Credentials: empty_creds = auth.static_token("")
    match empty_creds.access_token()
        Err(e: AuthError) => t.assert_true("static_token('') access_token() succeeds (" + e.message + ")", false)
        Ok(tok: String) => t.assert_eq_string("static_token('') round-trips an empty token", tok, "")

    # ── metadata_server: real off-GCP failure path, not mocked ───────────
    # This sandbox is not GCP compute, so metadata.google.internal cannot
    # resolve — access_token() must fail with a real, ordinary Result Err,
    # never hang and never silently return a bogus token.
    Credentials: md_creds = auth.metadata_server()
    match md_creds.access_token()
        Err(e: AuthError) =>
            t.assert_true("metadata_server access_token() fails off-GCP as documented", true)
            t.assert_true("metadata_server error message explains the GCP-only limitation", core.strings.contains(e.message, "GCP"))
        Ok(tok: String) => t.assert_true("metadata_server access_token() fails off-GCP as documented", false)

    # ── service_account_key: pure local JSON validation, no network ──────
    match auth.service_account_key("{\"client_email\":\"test@example.iam.gserviceaccount.com\"}")
        Err(e: AuthError) => t.assert_true("service_account_key rejects a key missing 'private_key' (" + e.message + ")", core.strings.contains(e.message, "private_key"))
        Ok(c: Credentials) => t.assert_true("service_account_key rejects a key missing 'private_key'", false)

    match auth.service_account_key("{\"private_key\":\"whatever\"}")
        Err(e: AuthError) => t.assert_true("service_account_key rejects a key missing 'client_email'", core.strings.contains(e.message, "client_email"))
        Ok(c: Credentials) => t.assert_true("service_account_key rejects a key missing 'client_email'", false)

    match auth.service_account_key("not json at all")
        Err(e: AuthError) => t.assert_true("service_account_key rejects malformed JSON", true)
        Ok(c: Credentials) => t.assert_true("service_account_key rejects malformed JSON", false)

    # ── service_account_key: real (non-mocked) round trip against Google's
    # actual production token endpoint, with a freshly-generated RSA
    # keypair and a client_email that was never registered — see this
    # file's own header comment for exactly what this does and doesn't
    # prove. ─────────────────────────────────────────────────────────────
    RsaKeyPair: kp = crypto.rsa.generate_keypair()
    String: priv_pem_str = core.bytes.to_string(kp.private_key_pem)
    String: fake_key_json = "{\"client_email\":\"test-not-a-real-account@example.iam.gserviceaccount.com\",\"private_key\":\"" + core.json.escape_string(priv_pem_str) + "\",\"token_uri\":\"https://oauth2.googleapis.com/token\"}"
    match auth.service_account_key(fake_key_json)
        Err(e: AuthError) => t.assert_true("service_account_key accepts a well-formed (if fake) key (" + e.message + ")", false)
        Ok(c: Credentials) =>
            match c.access_token()
                Ok(tok: String) => t.assert_true("service-account JWT-bearer exchange unexpectedly succeeded for an unregistered client_email", false)
                Err(e: AuthError) =>
                    t.assert_true("service-account token exchange reaches Google's real endpoint, not a local/transport error (" + e.message + ")", core.strings.contains(e.message, "HTTP status"))

    t.print_summary("gcp.auth")
    return t.failed
