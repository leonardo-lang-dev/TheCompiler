# tools.deploy.signer — native image signing, written in Leonardo on top
# of crypto.signing (Ed25519) + tools.deploy.registry (Stage 10 of the
# native-OCI plan). No `cosign`, no subprocess of any kind.
#
# Signs the *raw bytes* of a pushed image manifest — never a
# re-serialization, same "sign exactly the bytes on the wire" discipline
# already used for package signing (compiler/src/signing.rs). The
# signature is attached the standard OCI 1.1 way: a small artifact
# manifest whose `subject` field points at the signed image manifest,
# with one blob (the raw 64-byte signature) — the same mechanism
# cosign/notation use under OCI 1.1, without adopting cosign's on-wire
# format or its ECDSA-P256 keyed scheme (this uses the same raw-bytes
# Ed25519 convention as `compiler/src/signing.rs`'s package signing,
# deliberate symmetry, not cosign-compatible).
#
# The artifact manifest carries `artifactType` alongside `subject` —
# on a registry that implements the OCI 1.1 referrers API, PUTting a
# manifest with `subject` set auto-registers it under
# `/v2/<repo>/referrers/<digest>` with no separate call needed, and
# `artifactType` is what lets that endpoint (and `docker manifest`/
# `oras discover`/registry UIs) filter to just this pipeline's
# signatures. `verify_image` looks there first, so a signature made by
# this pipeline shows up as "attached" the same way cosign/notation
# signatures do. It also pushes under a predictable fallback tag
# (`sha256-<hex>.sig`) and `verify_image` falls back to that tag if the
# referrers lookup comes back empty or unsupported — not every registry
# implements OCI 1.1 referrers yet, and the fallback tag needs no new
# registry capability at all to look up.
#
# Not exercised against a live push/verify round trip in this
# environment — no registry credentials are available here — so this is
# code-reviewed against the exact real-registry protocol behavior
# already confirmed directly in this session (tests/registry_client_smoke.leo,
# tests/oci_pull_smoke.leo), not live-tested end-to-end. Honest stub-vs-
# real note, same spirit as this module's own prior version.
#
# register_rekor/verify_rekor are gone: no cosign/Rekor interop is in
# scope for this design (it never was, even in the subprocess-based
# version this replaces).
module tools.deploy.signer

import crypto.signing
import crypto.encoding
import crypto.hashing
import tools.deploy.builder
import tools.deploy.registry
import core.json
import core.bytes

const String: SIG_CONFIG_MEDIA_TYPE = "application/vnd.leonardo.signature.config.v1+json"
const String: SIG_LAYER_MEDIA_TYPE = "application/vnd.leonardo.signature.v1"
const String: SIG_MANIFEST_MEDIA_TYPE = "application/vnd.oci.image.manifest.v1+json"
const String: SIG_CONFIG_BYTES = "{}"

# The manifest-level `artifactType` (distinct from the layer's own
# media type above) — this is the value the OCI 1.1 referrers API
# filters on via `?artifactType=`, and what `find_referrer_digest` below
# matches against when scanning a referrers list.
const String: SIG_ARTIFACT_TYPE = "application/vnd.leonardo.signature.v1"

fn sig_tag(digest: String) -> String
    # digest looks like "sha256:<hex>" — the tag form replaces the colon
    # with a dash, since tags can't contain ':'.
    Int: colon = 6
    String: hex = digest.substring(colon, digest.len())
    return "sha256-" + hex + ".sig"

fn build_artifact_manifest(config_digest: String, config_size: Int, sig_digest: String, sig_size: Int, subject_digest: String, subject_size: Int) -> String
    String: out = "{\"schemaVersion\":2,"
    out = out + "\"mediaType\":\"" + SIG_MANIFEST_MEDIA_TYPE + "\","
    out = out + "\"artifactType\":\"" + SIG_ARTIFACT_TYPE + "\","
    out = out + "\"config\":{\"mediaType\":\"" + SIG_CONFIG_MEDIA_TYPE + "\",\"digest\":\"" + config_digest + "\",\"size\":" + (config_size as String) + "},"
    out = out + "\"layers\":[{\"mediaType\":\"" + SIG_LAYER_MEDIA_TYPE + "\",\"digest\":\"" + sig_digest + "\",\"size\":" + (sig_size as String) + "}],"
    out = out + "\"subject\":{\"mediaType\":\"" + SIG_MANIFEST_MEDIA_TYPE + "\",\"digest\":\"" + subject_digest + "\",\"size\":" + (subject_size as String) + "}"
    out = out + "}"
    return out

# Signs `reference`'s current manifest (fetched fresh — never a cached or
# re-serialized copy) with `private_key`, and pushes the signature as an
# OCI 1.1 artifact under a predictable tag. `push_token` must already be
# scoped for push against `repo` (see tools.deploy.registry.bearer_auth).
public fn sign_image(registry_host: String, repo: String, reference: String, private_key: Array(Byte), push_token: String) -> Result(String)
    match tools.deploy.registry.get_manifest(registry_host, repo, reference)
        Err(e: RegistryError) =>
            return Err(DeployError("sign_image: " + e.message))
        Ok(mf: ManifestFetch) =>
            Array(Byte): sig = crypto.signing.sign(mf.body, private_key)
            String: subject_digest = "sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(mf.body))
            Array(Byte): config_bytes = core.bytes.from_string(SIG_CONFIG_BYTES)

            match tools.deploy.registry.push_blob(registry_host, repo, sig, push_token)
                Err(e2: RegistryError) =>
                    return Err(DeployError("sign_image: signature blob push failed: " + e2.message))
                Ok(sig_digest: String) =>
                    match tools.deploy.registry.push_blob(registry_host, repo, config_bytes, push_token)
                        Err(e3: RegistryError) =>
                            return Err(DeployError("sign_image: config blob push failed: " + e3.message))
                        Ok(config_digest: String) =>
                            String: artifact_text = build_artifact_manifest(config_digest, config_bytes.len(), sig_digest, sig.len(), subject_digest, mf.body.len())
                            Array(Byte): artifact_bytes = core.bytes.from_string(artifact_text)
                            match tools.deploy.registry.push_manifest(registry_host, repo, sig_tag(subject_digest), artifact_bytes, SIG_MANIFEST_MEDIA_TYPE, push_token)
                                Err(e4: RegistryError) =>
                                    return Err(DeployError("sign_image: artifact manifest push failed: " + e4.message))
                                Ok(artifact_digest: String) =>
                                    return Ok(artifact_digest)

# Scans a referrers-list JSON index (`{"manifests":[{...,"artifactType":
# ...},...]}`, the OCI 1.1 `/referrers` response shape) for the first
# entry whose `artifactType` matches, returning its digest. An entry
# with no `artifactType` field at all is treated as a match too — older/
# minimal referrers implementations may omit it, and this pipeline only
# ever queries its own repo's referrers list, so the risk of a genuinely
# unrelated untyped entry shadowing a real signature is low next to the
# risk of silently missing a valid one. Public (not just an internal
# helper) since it's a generic, network-free index scan — also what
# tests/sdk_signer_referrers_test.leo exercises directly, without a live
# registry.
public fn find_referrer_digest(index: JsonValue, artifact_type: String) -> Option(String)
    match index.get("manifests")
        None =>
            return None
        Some(list: JsonValue) =>
            return find_referrer_digest_at(list, artifact_type, 0)

fn find_referrer_digest_at(list: JsonValue, artifact_type: String, i: Int) -> Option(String)
    match list.at(i)
        None =>
            return None
        Some(item: JsonValue) =>
            match matches_artifact_type(item, artifact_type)
                false =>
                    return find_referrer_digest_at(list, artifact_type, i + 1)
                true =>
                    match item.get("digest")
                        None =>
                            return find_referrer_digest_at(list, artifact_type, i + 1)
                        Some(dgv: JsonValue) =>
                            match dgv.as_string()
                                None =>
                                    return find_referrer_digest_at(list, artifact_type, i + 1)
                                Some(d: String) =>
                                    return Some(d)

fn matches_artifact_type(item: JsonValue, artifact_type: String) -> Bool
    match item.get("artifactType")
        None =>
            return true
        Some(atv: JsonValue) =>
            match atv.as_string()
                None =>
                    return true
                Some(s: String) =>
                    return s == artifact_type

# Locates the signature artifact for `subject_digest`: tries the OCI 1.1
# referrers API first (so a registry/UI that understands `/referrers`
# sees the signature as attached to the image, the same way cosign/
# notation signatures show up), and falls back to the predictable
# `sig_tag` lookup on anything short of a clean referrers hit — no
# referrers support, no matching entry, or a fetch failure on the
# referenced digest all fall back the same way, since a registry that's
# flaky on `/referrers` should not make an otherwise-valid signature
# unverifiable.
fn find_signature_manifest(registry_host: String, repo: String, subject_digest: String) -> Option(ManifestFetch)
    match tools.deploy.registry.get_referrers(registry_host, repo, subject_digest, SIG_ARTIFACT_TYPE)
        Err(e: RegistryError) =>
            return find_signature_manifest_by_tag(registry_host, repo, subject_digest)
        Ok(index: JsonValue) =>
            match find_referrer_digest(index, SIG_ARTIFACT_TYPE)
                None =>
                    return find_signature_manifest_by_tag(registry_host, repo, subject_digest)
                Some(digest: String) =>
                    match tools.deploy.registry.get_manifest(registry_host, repo, digest)
                        Err(e2: RegistryError) =>
                            return find_signature_manifest_by_tag(registry_host, repo, subject_digest)
                        Ok(artifact: ManifestFetch) =>
                            return Some(artifact)

fn find_signature_manifest_by_tag(registry_host: String, repo: String, subject_digest: String) -> Option(ManifestFetch)
    match tools.deploy.registry.get_manifest(registry_host, repo, sig_tag(subject_digest))
        Err(e: RegistryError) =>
            return None
        Ok(artifact: ManifestFetch) =>
            return Some(artifact)

# Verifies `reference`'s CURRENT manifest against its signature artifact.
# Fetches the image manifest fresh (so a changed image gets a changed
# digest, hence a different/missing artifact lookup, hence a failed
# lookup or a signature that no longer matches — this is what makes the
# check tamper-resistant, not the artifact's own claimed `subject` field,
# which is never trusted for anything but sizing).
public fn verify_image(registry_host: String, repo: String, reference: String, public_key: Array(Byte)) -> Result(Bool)
    match tools.deploy.registry.get_manifest(registry_host, repo, reference)
        Err(e: RegistryError) =>
            return Err(DeployError("verify_image: " + e.message))
        Ok(mf: ManifestFetch) =>
            String: subject_digest = "sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(mf.body))
            match find_signature_manifest(registry_host, repo, subject_digest)
                None =>
                    # No signature artifact for this exact content, via
                    # either the referrers API or the fallback tag — a
                    # missing signature is an expected outcome the caller
                    # handles, not a spawn/transport error.
                    return Ok(false)
                Some(artifact: ManifestFetch) =>
                    match artifact.value.get("layers")
                        None =>
                            return Ok(false)
                        Some(layers_json: JsonValue) =>
                            match layers_json.at(0)
                                None =>
                                    return Ok(false)
                                Some(layer0: JsonValue) =>
                                    match layer0.get("digest")
                                        None =>
                                            return Ok(false)
                                        Some(dgv: JsonValue) =>
                                            match dgv.as_string()
                                                None =>
                                                    return Ok(false)
                                                Some(sig_digest: String) =>
                                                    match tools.deploy.registry.get_blob(registry_host, repo, sig_digest)
                                                        Err(e3: RegistryError) =>
                                                            return Err(DeployError("verify_image: signature blob fetch failed: " + e3.message))
                                                        Ok(sig: Array(Byte)) =>
                                                            return Ok(crypto.signing.verify(mf.body, sig, public_key))
