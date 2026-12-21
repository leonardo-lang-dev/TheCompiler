# tools.deploy.updater — rolling update with Symbol/Type Table
# compatibility verification (tooling spec's updater.leo; deployment
# spec's "Rolling Update" section).
#
# `verifica_compatibilita` needs to read and compare two packages'
# manifests (Symbol Table / Type Table / module list) — manifest
# introspection is compiler-side today (`compiler/src/package.rs`'s
# `read_manifest`, Rust-only), with no FFI exposing it to a running
# Leonardo program. `rolling_update`/`rollback` additionally need real
# K8s rollout control (kubectl/K8s API calls) — same subprocess/network
# gap as tools.deploy.builder/signer. All three stay stubs until a
# manifest-introspection primitive and a K8s client exist.
module tools.deploy.updater

type UpdateError(message: String)

sync fn verifica_compatibilita(v1: String, v2: String) -> Result(Bool)
    return Err(UpdateError("verifica_compatibilita: needs a manifest-introspection primitive (Symbol/Type Table read) not yet exposed to Leonardo code"))

public fn rolling_update(package: String, cluster_name: String) -> Result(Bool)
    Bool: compatible = verifica_compatibilita(package, cluster_name) bail
    match compatible
        false => return Err(UpdateError("Symbol Table incompatibile"))
        true => return Err(UpdateError("rolling_update: needs a K8s rollout client not yet implemented"))

public fn rollback(cluster_name: String, version: String) -> Result(Bool)
    return Err(UpdateError("rollback: needs a K8s rollout client not yet implemented"))
