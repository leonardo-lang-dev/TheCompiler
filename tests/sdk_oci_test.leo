# sdk_oci_test.leo — tools.deploy.oci: build_layer (fully local, no
# network) and rebase's config/manifest JSON generation (constructed
# in-process, no network — pull_base's own network path is covered
# separately by tests/oci_pull_smoke.leo, which documents exactly why
# its own real-registry run can't complete end-to-end in this sandbox).
module tests.sdk_oci_test

import core.testing
import tools.deploy.oci
import core.json
import core.bytes
import core.strings
import os.fs

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── build_layer: real files, no network ──────────────────────────────
    # The "binary" is this test's own source: any file will do, and a
    # small fixed one keeps the run short. It used to be the debug
    # compiler, which had grown to 183 MB: tarring and hashing it took
    # 5.5 s natively and over the valgrind sweep's 120 s cap.
    match tools.deploy.oci.build_layer("tests/sdk_oci_test.leo", "runtime/sdk-lib/sdk.zip")
        Err(e: OciError) =>
            t.assert_true("build_layer succeeds (" + e.message + ")", false)
        Ok(lb: LayerBuild) =>
            t.assert_true("layer bytes non-empty", lb.data.len() > 0)
            t.assert_true("layer bytes are a multiple of 512 (valid tar)", lb.data.len() % 512 == 0)
            t.assert_true("digest has the sha256: prefix", core.strings.starts_with(lb.digest, "sha256:"))
            t.assert_eq_int("digest is sha256: + 64 hex chars", lb.digest.len(), 71)

            # Dump to disk so the companion shell check can extract it
            # with the system `tar` binary (mirrors sdk_tar_test.leo's
            # own external cross-check for core.tar itself).
            match os.fs.open_write("/tmp/leo_oci_layer_check.tar")
                Ok(f: File) =>
                    f.write_bytes(lb.data)
                    f.close()
                Err(e2: IOError) => ()

    # ── rebase: JSON generation, no network — construct a BaseImage by
    # hand (as if pull_base had already fetched it) and verify the
    # generated config/manifest round-trip through core.json.parse with
    # the right shape and values ─────────────────────────────────────────
    Array(String): diff_ids = []
    diff_ids.append("sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    diff_ids.append("sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    Array(Byte): no_bytes = []
    Array(BaseLayer): layers = []
    layers.append(BaseLayer("application/vnd.oci.image.layer.v1.tar+gzip", "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", 1000, no_bytes))
    layers.append(BaseLayer("application/vnd.oci.image.layer.v1.tar+gzip", "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", 2000, no_bytes))
    BaseImage: base = BaseImage("amd64", "linux", diff_ids, layers)

    String: new_layer_digest = "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    RebasedImage: rebased = tools.deploy.oci.rebase(base, new_layer_digest, 3000)

    t.assert_true("config_bytes non-empty", rebased.config_bytes.len() > 0)
    t.assert_true("manifest_bytes non-empty", rebased.manifest_bytes.len() > 0)

    match core.json.parse(core.bytes.to_string(rebased.config_bytes))
        Err(e3: JsonError) =>
            t.assert_true("rebased config is valid JSON (" + e3.message + ")", false)
        Ok(cfg: JsonValue) =>
            match cfg.get("architecture")
                Some(arch: JsonValue) =>
                    match arch.as_string()
                        Some(a: String) => t.assert_eq_string("config architecture", a, "amd64")
                        None => t.assert_true("architecture is a string", false)
                None => t.assert_true("config has architecture", false)
            match cfg.get("os")
                Some(osv: JsonValue) =>
                    match osv.as_string()
                        Some(o: String) => t.assert_eq_string("config os", o, "linux")
                        None => t.assert_true("os is a string", false)
                None => t.assert_true("config has os", false)
            match cfg.get("rootfs")
                None =>
                    t.assert_true("config has rootfs", false)
                Some(rootfs: JsonValue) =>
                    match rootfs.get("diff_ids")
                        None =>
                            t.assert_true("rootfs has diff_ids", false)
                        Some(dids: JsonValue) =>
                            # base's 2 diff_ids + our new layer's own = 3
                            t.assert_eq_int("diff_ids has base diff_ids + new layer", dids.len(), 3)
                            match dids.at(2)
                                Some(last: JsonValue) =>
                                    match last.as_string()
                                        Some(ld: String) => t.assert_eq_string("last diff_id is the new layer's digest", ld, new_layer_digest)
                                        None => t.assert_true("last diff_id is a string", false)
                                None => t.assert_true("diff_ids has a 3rd entry", false)

    match core.json.parse(core.bytes.to_string(rebased.manifest_bytes))
        Err(e4: JsonError) =>
            t.assert_true("rebased manifest is valid JSON (" + e4.message + ")", false)
        Ok(mf: JsonValue) =>
            match mf.get("layers")
                None =>
                    t.assert_true("manifest has layers", false)
                Some(mlayers: JsonValue) =>
                    # base's 2 layers + our new layer = 3
                    t.assert_eq_int("manifest layers has base layers + new layer", mlayers.len(), 3)
                    match mlayers.at(2)
                        Some(newl: JsonValue) =>
                            match newl.get("digest")
                                Some(ndv: JsonValue) =>
                                    match ndv.as_string()
                                        Some(nd: String) => t.assert_eq_string("last manifest layer digest is the new layer", nd, new_layer_digest)
                                        None => t.assert_true("new layer digest is a string", false)
                                None => t.assert_true("new layer entry has a digest", false)
                        None => t.assert_true("manifest layers has a 3rd entry", false)
            match mf.get("config")
                None =>
                    t.assert_true("manifest has a config entry", false)
                Some(config_ref: JsonValue) =>
                    match config_ref.get("digest")
                        Some(x: JsonValue) => t.assert_true("manifest config entry has a digest", true)
                        None => t.assert_true("manifest config entry has a digest", false)

    t.print_summary("tools.deploy.oci (build_layer + rebase)")
    return t.failed
