# packages/s3/sigv4_test.leo — s3.sigv4 (AWS Signature Version 4) correctness.
#
# Three fixed request vectors were computed independently in Python
# (hashlib.sha256 + hmac, not sigv4.leo's own code — same cross-validation
# discipline as crypto.pbkdf2's/crypto.scram's own tests) using AWS's own
# published example credentials
# (AKIAIOSFODNN7EXAMPLE / wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY) and a
# fixed timestamp (2013-05-24T00:00:00Z), so the expected Authorization
# header is a deterministic, reproducible ground truth:
#   1. simple GET, empty body, no query params, no extra headers
#   2. PUT with a body and a Content-Type header (exercises payload hashing
#      and canonical-header sorting with a caller-supplied header mixed in)
#   3. GET with three query params supplied out of order (exercises
#      canonical-query-string sorting)
module tests.sigv4_test

import core.testing
import core.bytes
import s3.sigv4 as sigv4

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    SigV4Credentials: creds = SigV4Credentials(
        access_key: "AKIAIOSFODNN7EXAMPLE",
        secret_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        session_token: ""
    )

    # ── Vector 1: simple GET, empty body ─────────────────────────────────
    Array(SigV4Header): h1 = sigv4.sign(
        "GET",
        "examplebucket.s3.amazonaws.com",
        "/test.txt",
        [],
        [],
        [],
        creds,
        "us-east-1",
        "s3",
        "20130524T000000Z"
    )
    String: auth1 = header_value(h1, "Authorization")
    t.assert_eq_string(
        "vector 1: simple GET Authorization header",
        auth1,
        "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=df548e2ce037944d03f3e68682813b093763996d597cf890ca3d9037fd231eb4"
    )
    t.assert_eq_string(
        "vector 1: x-amz-content-sha256 is the empty-body hash",
        header_value(h1, "X-Amz-Content-Sha256"),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    )

    # ── Vector 2: PUT with body + Content-Type header ────────────────────
    Array(Byte): body2 = core.bytes.from_string("Hello, S3!")
    Array(SigV4Header): extra2 = [SigV4Header(name: "content-type", value: "text/plain")]
    Array(SigV4Header): h2 = sigv4.sign(
        "PUT",
        "examplebucket.s3.amazonaws.com",
        "/test%24file.text",
        [],
        extra2,
        body2,
        creds,
        "us-east-1",
        "s3",
        "20130524T000000Z"
    )
    t.assert_eq_string(
        "vector 2: PUT-with-body Authorization header",
        header_value(h2, "Authorization"),
        "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=9b57a5825926a93da38a990d11367348d3ff1cddc4850ea3286b7b50d78133a0"
    )
    t.assert_eq_string(
        "vector 2: x-amz-content-sha256 hashes the actual body",
        header_value(h2, "X-Amz-Content-Sha256"),
        "c9ad25d0e9aa0413bd60f3afd33a35844fca35c99ae4ebcf0f8cdc8df27372ab"
    )

    # ── Vector 3: GET with query params supplied out of order ───────────
    Array(QueryParam): q3 = [
        QueryParam(key: "prefix", value: "somePrefix"),
        QueryParam(key: "max-keys", value: "10"),
        QueryParam(key: "marker", value: "someMarker")
    ]
    Array(SigV4Header): h3 = sigv4.sign(
        "GET",
        "examplebucket.s3.amazonaws.com",
        "/",
        q3,
        [],
        [],
        creds,
        "us-east-1",
        "s3",
        "20130524T000000Z"
    )
    t.assert_eq_string(
        "vector 3: query-param sorting Authorization header",
        header_value(h3, "Authorization"),
        "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=a6417ed18a2f59318652b881296603940b9276482b811aa88649b13196ff8221"
    )
    t.assert_eq_string(
        "vector 3: canonical_query_string sorts by key",
        sigv4.canonical_query_string(q3),
        "marker=someMarker&max-keys=10&prefix=somePrefix"
    )

    # ── uri_encode: spot checks against RFC 3986 / SigV4 rules ──────────
    t.assert_eq_string("uri_encode: unreserved chars pass through", sigv4.uri_encode("abcXYZ019-_.~", false), "abcXYZ019-_.~")
    t.assert_eq_string("uri_encode: space becomes %20", sigv4.uri_encode("a b", false), "a%20b")
    t.assert_eq_string("uri_encode: '/' unescaped when encode_slash=false", sigv4.uri_encode("a/b", false), "a/b")
    t.assert_eq_string("uri_encode: '/' escaped when encode_slash=true", sigv4.uri_encode("a/b", true), "a%2Fb")
    t.assert_eq_string("uri_encode: '$' escaped with uppercase hex", sigv4.uri_encode("test$file.text", false), "test%24file.text")

    t.print_summary("s3.sigv4 (AWS SigV4 request signing)")
    return t.failed

fn header_value(headers: Array(SigV4Header), name: String) -> String
    Int: i = 0
    Int: n = headers.len()
    loop
        match i >= n
            true => break
            false => ()
        SigV4Header: h = headers.get(i)
        match h.name == name
            true => return h.value
            false => ()
        i = i + 1
    return ""
