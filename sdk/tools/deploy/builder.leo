# tools.deploy.builder — container image build/push, written in
# Leonardo on top of tools.deploy.oci + tools.deploy.registry (Stage 8 of
# the native-OCI plan). No `docker`, no Dockerfile, no daemon, no
# subprocess of any kind — the entire pipeline is native FFI/HTTPS calls.
#
# This replaces the previous subprocess-based version entirely
# (`os.process` calls to the `docker` CLI) — the user explicitly rejected
# that direction ("i dont really like making subcall i would prefer to
# extend our ffi and implement properly in leo"). `generate_dockerfile`
# is gone too: there's no `docker build` left to feed a Dockerfile to.
#
# `build_container` pulls the base image (network — needed to get a real
# base's config/layers to rebase onto; there's no local image cache in
# this design, so unlike `docker build` this step always talks to a
# registry) and assembles this package's own new layer + rebased config/
# manifest, entirely in memory. `push_container` then pushes every base
# layer (a target repo may not already have them — no cross-registry
# blob-mount optimization in v1, see tools.deploy.oci's own header
# comment), the new layer, the config, and finally the manifest.
#
# Not exercised against a live push in this environment — no registry
# credentials are available here — so push_container is code-reviewed
# against the exact real-registry protocol behavior already confirmed
# directly in this session (tests/registry_client_smoke.leo,
# tests/oci_pull_smoke.leo: real auth token dance, chunked responses,
# blob redirects, all against registry-1.docker.io), not live-tested
# end-to-end. Honest stub-vs-real note, same spirit as this module's own
# prior version and tools.deploy.signer's register_rekor/verify_rekor.
module tools.deploy.builder

import tools.deploy.oci
import tools.deploy.registry

public type DeployError(message: String)
type BuiltImage(base: BaseImage, new_layer: LayerBuild, rebased: RebasedImage)

# Pulls `base_repo:base_tag` from `registry_host`, builds this package's
# own layer from the compiled `leonardo` binary + app package zip, and
# rebases onto the base — entirely in memory, nothing written to disk
# but what the caller already had.
public fn build_container(binary_path: String, package_path: String, registry_host: String, base_repo: String, base_tag: String) -> Result(BuiltImage)
    BaseImage: base = tools.deploy.oci.pull_base(registry_host, base_repo, base_tag) bail fn(e: OciError) => DeployError("build_container: " + e.message)
    LayerBuild: new_layer = tools.deploy.oci.build_layer(binary_path, package_path) bail fn(e2: OciError) => DeployError("build_container: " + e2.message)
    RebasedImage: rebased = tools.deploy.oci.rebase(base, new_layer.digest, new_layer.data.len())
    return Ok(BuiltImage(base, new_layer, rebased))

fn push_base_layers(layers: Array(BaseLayer), registry_host: String, repo: String, token: String, i: Int) -> Result(Bool)
    match i >= layers.len()
        true =>
            return Ok(true)
        false =>
            BaseLayer: l = layers.get(i)
            String: d = tools.deploy.registry.push_blob(registry_host, repo, l.data, token) bail fn(e: RegistryError) => DeployError("push_container: base layer push failed: " + e.message)
            return push_base_layers(layers, registry_host, repo, token, i + 1)

# Pushes every blob a `built` image needs (base layers, this package's
# own new layer, the config) then the manifest, returning the registry's
# own authoritative manifest digest. `token` must already be scoped for
# push against `repo` (obtained via `tools.deploy.registry.bearer_auth`
# with real credentials) — pushing always needs real credentials, unlike
# the anonymous-read path `build_container`'s pull side uses.
public fn push_container(built: BuiltImage, registry_host: String, repo: String, tag: String, token: String) -> Result(String)
    Bool: v = push_base_layers(built.base.layers, registry_host, repo, token, 0) bail
    String: d2 = tools.deploy.registry.push_blob(registry_host, repo, built.new_layer.data, token) bail fn(e2: RegistryError) => DeployError("push_container: layer push failed: " + e2.message)
    String: d3 = tools.deploy.registry.push_blob(registry_host, repo, built.rebased.config_bytes, token) bail fn(e3: RegistryError) => DeployError("push_container: config push failed: " + e3.message)
    String: digest = tools.deploy.registry.push_manifest(registry_host, repo, tag, built.rebased.manifest_bytes, "application/vnd.oci.image.manifest.v1+json", token) bail fn(e4: RegistryError) => DeployError("push_container: manifest push failed: " + e4.message)
    return Ok(digest)
