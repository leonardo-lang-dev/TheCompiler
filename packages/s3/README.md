# s3 — AWS S3 REST client for Leonardo

Pure Leonardo, built on `net.http` + `core.xml`. Two modules:

- **`sigv4.leo`** (`s3.sigv4`) — AWS Signature Version 4 request signing:
  canonical request construction, RFC 3986 percent-encoding (SigV4's own
  uppercase-hex-digit, selectively-escaped-`/` flavor), the
  HMAC-SHA256 signing-key derivation chain, and the `Authorization` header.
  Pure request-signing math, no socket I/O — mirrors `db.postgres.message`'s
  own "wire framing, no transport" split.
- **`s3.leo`** (`s3.s3`) — the actual client: `put_object`/`get_object`/
  `delete_object`/`head_object`/`list_objects_v2`, `create_bucket`/
  `delete_bucket`/`list_buckets`.

## Usage

```leonardo
import s3.s3 as s3

S3Config: cfg = S3Config(
    access_key: "AKIA...",
    secret_key: "...",
    session_token: "",      # empty for long-term IAM credentials
    region: "us-east-1",
    endpoint: "https://s3.us-east-1.amazonaws.com"
)

match s3.put_object(cfg, "my-bucket", "path/to/key.txt", body_bytes, "text/plain")
    Ok(u: ()) => ()
    Err(e: S3Error) => print("upload failed: " + e.message)
```

## Scope (v1)

- **Path-style addressing only** (`endpoint/bucket/key`), never
  virtual-hosted-style (`bucket.endpoint/key`). Works against real AWS
  (still supported, if deprecated for brand-new buckets outside
  us-east-1) and against any local test double with no working
  virtual-hosted-style DNS (moto, MinIO).
- **Header-based `Authorization` signing only.** Presigned URLs are a
  different, query-string SigV4 signing variant — not implemented.
- **No multipart upload.** `put_object` sends the whole body in one PUT;
  objects too large for that need multipart, not implemented here.
- **Signed payload only.** `x-amz-content-sha256` is always the real
  SHA-256 hex digest of the body — never the streaming
  `UNSIGNED-PAYLOAD`/`STREAMING-AWS4-HMAC-SHA256-PAYLOAD` sentinels
  multipart/chunked uploads use.

These are the same category of documented, deliberate v1 gaps as
`db.postgres.postgres.leo`'s own `sslmode=disable`-only note — not
oversights.

## Testing

`sigv4_test.leo` is hermetic — three request vectors (simple GET,
PUT-with-body, GET-with-out-of-order-query-params) computed independently
in Python (`hashlib`/`hmac`, not this module's own code) against AWS's
own published example credentials, plus `uri_encode` spot checks.

`s3_client_test.leo` is a real end-to-end integration test — no mocking,
run against a genuinely running S3-compatible server
(`moto_server`, `pip3 install moto[server]`), never real AWS credentials.
See `runtime/demo_s3_smoke.sh`, which starts `moto_server` if it isn't
already running, builds, and runs the full test:

```
runtime/demo_s3_smoke.sh
```
