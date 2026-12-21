# tools.deploy.oci — OCI container image assembly, written in Leonardo
# (Stage 7 of the native-OCI plan): pulls an existing base image (its
# config + every layer's actual bytes — no cross-registry blob-mount
# optimization in v1, correctness over cleverness), builds this
# package's own new layer (the compiled `leonardo` binary + app package
# zip, via core.tar), and rebases onto the base to produce a new config
# + manifest.
#
# Config/manifest output is plain string templating (using
# core.json.escape_string for the string leaves), not JsonValue tree
# construction — see docs/status.md's writeup on why a generic
# core.json builder was dropped: it would have reintroduced a real,
# previously-diagnosed use-after-free class in this compiler's interface
# constructor/detach mechanism. Only the OCI-*required* config fields
# (architecture/os/rootfs.diff_ids) are carried forward — `history`/
# `config` are optional and omitted, an explicit v1 scope cut, same
# spirit as the honest stub-vs-real notes already in this package
# (tools.deploy.signer's register_rekor/verify_rekor).
#
# Layers are uncompressed tar (media type
# `application/vnd.oci.image.layer.v1.tar`), not gzip — another explicit
# v1 scope cut (see core.tar's own module comment: this is a writer, no
# compression). This means, for OUR OWN new layer only, `diff_id` (the
# uncompressed-content digest) and the blob digest are the same value;
# base layers are typically gzip-compressed, so their `diff_id` and blob
# digest genuinely differ — which is exactly why this module reads the
# base config's own `rootfs.diff_ids` array rather than ever assuming a
# base layer's diff_id equals its blob digest.
module tools.deploy.oci

import tools.deploy.registry
import core.json
import core.tar
import core.bytes
import crypto.encoding
import crypto.hashing
import os.fs

type OciError(message: String)
public type BaseLayer(media_type: String, digest: String, size: Int, data: Array(Byte))
public type BaseImage(architecture: String, os_name: String, diff_ids: Array(String), layers: Array(BaseLayer))
public type LayerBuild(data: Array(Byte), digest: String)
public type RebasedImage(config_bytes: Array(Byte), manifest_bytes: Array(Byte))

fn json_string_or(v: JsonValue, key: String, fallback: String) -> String
    Option(JsonValue): field = v.get(key)
    return when
        field is Some(x: JsonValue) and x.as_string() is Some(s: String) => s
        _ => fallback

fn json_number_or(v: JsonValue, key: String, fallback: Int) -> Int
    Option(JsonValue): field = v.get(key)
    return when
        field is Some(x: JsonValue) and x.is_number() => (x.as_number() as Int)
        _ => fallback

fn json_string_array(v: JsonValue, key: String) -> Array(String)
    Array(String): out = []
    match v.get(key)
        None =>
            return out
        Some(arr: JsonValue) =>
            Int: n = arr.len()
            Int: i = 0
            loop
                match i >= n
                    true => break
                    false => ()
                match arr.at(i)
                    Some(item: JsonValue) =>
                        match item.as_string()
                            Some(s: String) => out.append(s)
                            None => ()
                    None => ()
                i = i + 1
            return out

fn is_linux_amd64(plat_entry: JsonValue) -> Bool
    match plat_entry.get("platform")
        None =>
            return false
        Some(p: JsonValue) =>
            String: os_val = json_string_or(p, "os", "")
            String: arch_val = json_string_or(p, "architecture", "")
            return os_val == "linux" and arch_val == "amd64"

# A manifest LIST/INDEX (the common case for a popular public image tag)
# descends to one concrete manifest — prefers a linux/amd64 entry
# (matching this compiler's only current native target), falls back to
# the first entry if none match.
fn pick_platform_digest(list: JsonValue) -> Option(String)
    Int: n = list.len()
    Int: i = 0
    Option(String): fallback = None
    loop
        match i >= n
            true => break
            false => ()
        match list.at(i)
            None => ()
            Some(elem: JsonValue) =>
                match elem.get("digest")
                    None => ()
                    Some(dgv: JsonValue) =>
                        match dgv.as_string()
                            None => ()
                            Some(d: String) =>
                                match fallback
                                    None =>
                                        fallback = Some(d)
                                    Some(x: String) => ()
                                match is_linux_amd64(elem)
                                    true => return Some(d)
                                    false => ()
        i = i + 1
    return fallback

fn resolve_manifest(registry_host: String, repo: String, mf: ManifestFetch) -> Result(ManifestFetch)
    match mf.value.get("manifests")
        None =>
            return Ok(mf)
        Some(list: JsonValue) =>
            match pick_platform_digest(list)
                None =>
                    return Err(OciError("pull_base: manifest list has no entries"))
                Some(child_digest: String) =>
                    match tools.deploy.registry.get_manifest(registry_host, repo, child_digest)
                        Err(e: RegistryError) =>
                            return Err(OciError("pull_base: child manifest fetch failed: " + e.message))
                        Ok(child: ManifestFetch) =>
                            return Ok(child)

fn fetch_one_layer(registry_host: String, repo: String, layers_json: JsonValue, i: Int) -> Result(BaseLayer)
    match layers_json.at(i)
        None =>
            return Err(OciError("pull_base: layer index out of range"))
        Some(elem: JsonValue) =>
            String: media_type = json_string_or(elem, "mediaType", "application/vnd.oci.image.layer.v1.tar+gzip")
            match elem.get("digest")
                None =>
                    return Err(OciError("pull_base: layer missing digest"))
                Some(dgv: JsonValue) =>
                    match dgv.as_string()
                        None =>
                            return Err(OciError("pull_base: layer digest is not a string"))
                        Some(digest: String) =>
                            Int: size = json_number_or(elem, "size", 0)
                            match tools.deploy.registry.get_blob(registry_host, repo, digest)
                                Err(e: RegistryError) =>
                                    return Err(OciError("pull_base: layer blob fetch failed: " + e.message))
                                Ok(data: Array(Byte)) =>
                                    return Ok(BaseLayer(media_type, digest, size, data))

fn fetch_layers(registry_host: String, repo: String, manifest_value: JsonValue, config_json: JsonValue) -> Result(BaseImage)
    match manifest_value.get("layers")
        None =>
            return Err(OciError("pull_base: manifest missing layers"))
        Some(layers_json: JsonValue) =>
            Array(BaseLayer): layers = []
            Int: n = layers_json.len()
            Int: i = 0
            loop
                match i >= n
                    true => break
                    false => ()
                BaseLayer: bl = fetch_one_layer(registry_host, repo, layers_json, i) bail
                layers.append(bl)
                i = i + 1
            String: arch = json_string_or(config_json, "architecture", "amd64")
            String: os_name = json_string_or(config_json, "os", "linux")
            Array(String): diff_ids = []
            match config_json.get("rootfs")
                Some(rootfs: JsonValue) =>
                    diff_ids = json_string_array(rootfs, "diff_ids")
                None => ()
            return Ok(BaseImage(arch, os_name, diff_ids, layers))

# Pulls a base image's manifest, config, and every layer's actual bytes.
public fn pull_base(registry_host: String, repo: String, tag: String) -> Result(BaseImage)
    match tools.deploy.registry.get_manifest(registry_host, repo, tag)
        Err(e: RegistryError) =>
            return Err(OciError("pull_base: manifest fetch failed: " + e.message))
        Ok(mf: ManifestFetch) =>
            match resolve_manifest(registry_host, repo, mf)
                Err(e2: OciError) =>
                    return Err(e2)
                Ok(resolved: ManifestFetch) =>
                    match resolved.value.get("config")
                        None =>
                            return Err(OciError("pull_base: manifest missing config"))
                        Some(config_ref: JsonValue) =>
                            match config_ref.get("digest")
                                None =>
                                    return Err(OciError("pull_base: config missing digest"))
                                Some(cdv: JsonValue) =>
                                    match cdv.as_string()
                                        None =>
                                            return Err(OciError("pull_base: config digest is not a string"))
                                        Some(config_digest: String) =>
                                            match tools.deploy.registry.get_blob(registry_host, repo, config_digest)
                                                Err(e3: RegistryError) =>
                                                    return Err(OciError("pull_base: config blob fetch failed: " + e3.message))
                                                Ok(config_bytes: Array(Byte)) =>
                                                    match core.json.parse(core.bytes.to_string(config_bytes))
                                                        Err(e4: JsonError) =>
                                                            return Err(OciError("pull_base: config is not valid JSON: " + e4.message))
                                                        Ok(config_json: JsonValue) =>
                                                            return fetch_layers(registry_host, repo, resolved.value, config_json)

# Builds this package's own new layer: a tar of the compiled `leonardo`
# binary (mode 0755) and the app package zip (mode 0644), placed at
# `/usr/local/bin/leonardo` and `/app/app.zip` respectively — mirrors the
# paths the old Dockerfile-based builder used to COPY to.
public fn build_layer(binary_path: String, package_path: String) -> Result(LayerBuild)
    match os.fs.open_read(binary_path)
        Err(e: IOError) =>
            return Err(OciError("build_layer: cannot open '" + binary_path + "'"))
        Ok(bf: File) =>
            Array(Byte): binary_data = bf.read_all()
            bf.close()
            match os.fs.open_read(package_path)
                Err(e2: IOError) =>
                    return Err(OciError("build_layer: cannot open '" + package_path + "'"))
                Ok(pf: File) =>
                    Array(Byte): package_data = pf.read_all()
                    pf.close()
                    Array(TarEntry): entries = []
                    entries.append(TarEntry("usr/local/bin/leonardo", 493, binary_data.len(), binary_data))
                    entries.append(TarEntry("app/app.zip", 420, package_data.len(), package_data))
                    Array(Byte): layer_bytes = core.tar.write(entries)
                    String: digest = "sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(layer_bytes))
                    return Ok(LayerBuild(layer_bytes, digest))

fn build_config_json(base: BaseImage, new_layer_digest: String) -> String
    String: out = "{"
    out = out + "\"architecture\":\"" + core.json.escape_string(base.architecture) + "\","
    out = out + "\"os\":\"" + core.json.escape_string(base.os_name) + "\","
    out = out + "\"rootfs\":{\"type\":\"layers\",\"diff_ids\":["
    Int: i = 0
    loop
        match i >= base.diff_ids.len()
            true => break
            false =>
                match i > 0
                    true =>
                        out = out + ","
                    false => ()
                out = out + "\"" + core.json.escape_string(base.diff_ids.get(i)) + "\""
                i = i + 1
    match base.diff_ids.len() > 0
        true =>
            out = out + ","
        false => ()
    out = out + "\"" + core.json.escape_string(new_layer_digest) + "\"]}"
    out = out + "}"
    return out

fn build_manifest_json(base: BaseImage, config_digest: String, config_size: Int, new_layer_digest: String, new_layer_size: Int) -> String
    String: out = "{\"schemaVersion\":2,"
    out = out + "\"mediaType\":\"application/vnd.oci.image.manifest.v1+json\","
    out = out + "\"config\":{\"mediaType\":\"application/vnd.oci.image.config.v1+json\",\"digest\":\"" + config_digest + "\",\"size\":" + (config_size as String) + "},"
    out = out + "\"layers\":["
    Int: i = 0
    loop
        match i >= base.layers.len()
            true => break
            false =>
                match i > 0
                    true =>
                        out = out + ","
                    false => ()
                BaseLayer: l = base.layers.get(i)
                out = out + "{\"mediaType\":\"" + core.json.escape_string(l.media_type) + "\",\"digest\":\"" + core.json.escape_string(l.digest) + "\",\"size\":" + (l.size as String) + "}"
                i = i + 1
    match base.layers.len() > 0
        true =>
            out = out + ","
        false => ()
    out = out + "{\"mediaType\":\"application/vnd.oci.image.layer.v1.tar\",\"digest\":\"" + new_layer_digest + "\",\"size\":" + (new_layer_size as String) + "}"
    out = out + "]}"
    return out

# Builds the new config blob and manifest, rebasing `base`'s layer list
# with our own new layer added on top. Never fails: every possible
# malformed-input case was already rejected during pull_base/build_layer.
public fn rebase(base: BaseImage, new_layer_digest: String, new_layer_size: Int) -> RebasedImage
    String: config_text = build_config_json(base, new_layer_digest)
    Array(Byte): config_bytes = core.bytes.from_string(config_text)
    String: config_digest = "sha256:" + crypto.encoding.to_hex(crypto.hashing.sha256(config_bytes))
    String: manifest_text = build_manifest_json(base, config_digest, config_bytes.len(), new_layer_digest, new_layer_size)
    Array(Byte): manifest_bytes = core.bytes.from_string(manifest_text)
    return RebasedImage(config_bytes, manifest_bytes)
