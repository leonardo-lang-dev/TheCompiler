# sdk_signer_referrers_test.leo — tools.deploy.signer.find_referrer_digest:
# pure, network-free scan over an OCI 1.1 `/referrers` response shape
# (`{"manifests":[{...,"artifactType":...},...]}`). This is the piece of
# Stage 10's referrers-first signature lookup that doesn't need a live
# registry to exercise directly.
module tests.sdk_signer_referrers_test

import core.testing
import core.json
import tools.deploy.signer

const String: SIG_TYPE = "application/vnd.leonardo.signature.v1"

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    String: m1 = "{\"mediaType\":\"application/vnd.oci.image.manifest.v1+json\",\"digest\":\"sha256:aaaa\",\"size\":10,\"artifactType\":\"application/vnd.other.thing\"}"
    String: m2 = "{\"mediaType\":\"application/vnd.oci.image.manifest.v1+json\",\"digest\":\"sha256:bbbb\",\"size\":20,\"artifactType\":\"" + SIG_TYPE + "\"}"
    String: m3 = "{\"mediaType\":\"application/vnd.oci.image.manifest.v1+json\",\"digest\":\"sha256:cccc\",\"size\":30,\"artifactType\":\"" + SIG_TYPE + "\"}"
    String: multi = "{\"schemaVersion\":2,\"manifests\":[" + m1 + "," + m2 + "," + m3 + "]}"

    match core.json.parse(multi)
        Ok(idx: JsonValue) =>
            match tools.deploy.signer.find_referrer_digest(idx, SIG_TYPE)
                Some(d: String) =>
                    t.assert_eq_string("picks the first matching artifactType, skipping an unrelated one", d, "sha256:bbbb")
                None =>
                    t.assert_true("expected a match, got None", false)
        Err(e: JsonError) =>
            t.assert_true("fixture JSON failed to parse: " + e.message, false)

    match core.json.parse(multi)
        Ok(idx2: JsonValue) =>
            match tools.deploy.signer.find_referrer_digest(idx2, "application/vnd.nonexistent")
                None =>
                    t.assert_true("no match for an artifactType nobody has", true)
                Some(d2: String) =>
                    t.assert_true("expected None, got Some(" + d2 + ")", false)
        Err(e2: JsonError) =>
            t.assert_true("fixture JSON failed to parse: " + e2.message, false)

    String: empty_list = "{\"schemaVersion\":2,\"manifests\":[]}"
    match core.json.parse(empty_list)
        Ok(idx3: JsonValue) =>
            match tools.deploy.signer.find_referrer_digest(idx3, SIG_TYPE)
                None =>
                    t.assert_true("empty referrers list yields None", true)
                Some(d3: String) =>
                    t.assert_true("expected None on empty list, got Some(" + d3 + ")", false)
        Err(e3: JsonError) =>
            t.assert_true("fixture JSON failed to parse: " + e3.message, false)

    String: no_manifests_key = "{\"schemaVersion\":2}"
    match core.json.parse(no_manifests_key)
        Ok(idx4: JsonValue) =>
            match tools.deploy.signer.find_referrer_digest(idx4, SIG_TYPE)
                None =>
                    t.assert_true("missing 'manifests' key yields None rather than crashing", true)
                Some(d4: String) =>
                    t.assert_true("expected None, got Some(" + d4 + ")", false)
        Err(e4: JsonError) =>
            t.assert_true("fixture JSON failed to parse: " + e4.message, false)

    String: m4 = "{\"mediaType\":\"application/vnd.oci.image.manifest.v1+json\",\"digest\":\"sha256:dddd\",\"size\":40}"
    String: untyped = "{\"schemaVersion\":2,\"manifests\":[" + m4 + "]}"
    match core.json.parse(untyped)
        Ok(idx5: JsonValue) =>
            match tools.deploy.signer.find_referrer_digest(idx5, SIG_TYPE)
                Some(d5: String) =>
                    t.assert_eq_string("an entry with no artifactType at all is treated as a permissive match", d5, "sha256:dddd")
                None =>
                    t.assert_true("expected the untyped entry to match permissively", false)
        Err(e5: JsonError) =>
            t.assert_true("fixture JSON failed to parse: " + e5.message, false)

    t.print_summary("tools.deploy.signer referrers scan (Stage 10 follow-up)")
    return t.failed
