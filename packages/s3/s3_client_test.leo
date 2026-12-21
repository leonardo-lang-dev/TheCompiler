# packages/s3/s3_client_test.leo — s3.client real end-to-end integration
# test, run against a genuinely running S3-compatible server (moto_server,
# a Python-based local AWS mock — see runtime/demo_s3_smoke.sh), never
# mocked and never real AWS credentials. Mirrors
# packages/postgres/pg_client_test.leo's own "real local server, real
# wire round trip" discipline.
#
# Path-style addressing against http://127.0.0.1:5001 with dummy
# credentials (moto doesn't validate them against a real AWS account —
# it only re-derives the same SigV4 signature from the request it
# actually received and compares, so a correct client still has to sign
# correctly for these calls to succeed).
module tests.s3_client_test

import core.testing
import core.bytes
import s3.s3 as s3

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    S3Config: cfg = S3Config(
        access_key: "testkey",
        secret_key: "testsecret",
        session_token: "",
        region: "us-east-1",
        endpoint: "http://127.0.0.1:5001"
    )
    String: bucket = "leo-s3-client-test"

    # ── create_bucket ─────────────────────────────────────────────────────
    match s3.create_bucket(cfg, bucket)
        Err(e: S3Error) => t.assert_true("create_bucket succeeds (" + e.message + ")", false)
        Ok(u: ()) => t.assert_true("create_bucket succeeds", true)

    # ── list_buckets: the newly created bucket appears ──────────────────
    match s3.list_buckets(cfg)
        Err(e: S3Error) => t.assert_true("list_buckets succeeds (" + e.message + ")", false)
        Ok(buckets: Array(S3BucketSummary)) =>
            Bool: found = false
            Int: i = 0
            Int: n = buckets.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match buckets.get(i).name == bucket
                    true =>
                        found = true
                    false => ()
                i = i + 1
            t.assert_true("list_buckets includes the newly created bucket", found)

    # ── put_object ────────────────────────────────────────────────────────
    Array(Byte): body1 = core.bytes.from_string("Hello from Leonardo!")
    match s3.put_object(cfg, bucket, "hello.txt", body1, "text/plain")
        Err(e: S3Error) => t.assert_true("put_object hello.txt succeeds (" + e.message + ")", false)
        Ok(u: ()) => t.assert_true("put_object hello.txt succeeds", true)

    Array(Byte): body2 = core.bytes.from_string("nested content")
    match s3.put_object(cfg, bucket, "dir/nested.txt", body2, "")
        Err(e: S3Error) => t.assert_true("put_object dir/nested.txt succeeds (" + e.message + ")", false)
        Ok(u: ()) => t.assert_true("put_object dir/nested.txt succeeds", true)

    # ── get_object: round-trips the exact bytes ──────────────────────────
    match s3.get_object(cfg, bucket, "hello.txt")
        Err(e: S3Error) => t.assert_true("get_object hello.txt succeeds (" + e.message + ")", false)
        Ok(got: Array(Byte)) =>
            t.assert_eq_string("get_object hello.txt round-trips body", core.bytes.to_string(got), "Hello from Leonardo!")

    # ── head_object: metadata without a body ─────────────────────────────
    match s3.head_object(cfg, bucket, "hello.txt")
        Err(e: S3Error) => t.assert_true("head_object hello.txt succeeds (" + e.message + ")", false)
        Ok(meta: S3ObjectMeta) =>
            t.assert_eq_int("head_object content_length matches body size", meta.content_length, body1.len())
            t.assert_true("head_object etag is non-empty", meta.etag.len() > 0)

    # ── list_objects_v2 ───────────────────────────────────────────────────
    match s3.list_objects_v2(cfg, bucket, "")
        Err(e: S3Error) => t.assert_true("list_objects_v2 succeeds (" + e.message + ")", false)
        Ok(objs: Array(S3ObjectSummary)) =>
            t.assert_eq_int("list_objects_v2 sees both uploaded objects", objs.len(), 2)

    match s3.list_objects_v2(cfg, bucket, "dir/")
        Err(e: S3Error) => t.assert_true("list_objects_v2 with prefix succeeds (" + e.message + ")", false)
        Ok(objs: Array(S3ObjectSummary)) =>
            t.assert_eq_int("list_objects_v2 with prefix 'dir/' sees one object", objs.len(), 1)
            match objs.len() == 1
                true => t.assert_eq_string("prefixed listing key", objs.get(0).key, "dir/nested.txt")
                false => ()

    # ── get_object on a missing key: real NotFound error path ───────────
    match s3.get_object(cfg, bucket, "does-not-exist.txt")
        Err(e: S3Error) =>
            t.assert_true("get_object on missing key returns an error", true)
            t.assert_eq_int("get_object on missing key returns 404", e.status, 404)
        Ok(got: Array(Byte)) => t.assert_true("get_object on missing key returns an error", false)

    # ── delete_object ─────────────────────────────────────────────────────
    match s3.delete_object(cfg, bucket, "hello.txt")
        Err(e: S3Error) => t.assert_true("delete_object hello.txt succeeds (" + e.message + ")", false)
        Ok(u: ()) => t.assert_true("delete_object hello.txt succeeds", true)

    match s3.get_object(cfg, bucket, "hello.txt")
        Err(e: S3Error) => t.assert_true("get_object after delete returns an error", true)
        Ok(got: Array(Byte)) => t.assert_true("get_object after delete returns an error", false)

    match s3.delete_object(cfg, bucket, "dir/nested.txt")
        Err(e: S3Error) => t.assert_true("delete_object dir/nested.txt succeeds (" + e.message + ")", false)
        Ok(u: ()) => t.assert_true("delete_object dir/nested.txt succeeds", true)

    # ── delete_bucket: only works once the bucket is empty ──────────────
    match s3.delete_bucket(cfg, bucket)
        Err(e: S3Error) => t.assert_true("delete_bucket succeeds (" + e.message + ")", false)
        Ok(u: ()) => t.assert_true("delete_bucket succeeds", true)

    t.print_summary("s3.client (real moto_server integration)")
    return t.failed
