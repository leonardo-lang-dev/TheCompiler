# driver.loader — the generic bootstrap glue every driver package bundles
# alongside its own `driver.globalmemory` implementation, force-bundled by
# `leonardo-c build --driver` the same way `sdk/driver/contract.leo` is
# force-bundled into app packages that declare a `global` var (see
# compiler/src/main.rs's `force_bundle_sdk_module`).
#
# Its one job: compose the JSON config envelope `runner.c` hands it (five
# flat strings — the calling convention `cluster.bootstrap.configure`
# already uses at this exact C/Leonardo boundary — plus the raw "driver"
# JSON text) and call this driver's own `init()` with the parsed result.
# This is the one piece of the driver boundary that can't go through
# `leo_task_invoke` the way `get`/`set`/`add`/`on_wire_message` do: `init`
# takes a `core.json.JsonValue`, declared in a different module than the
# driver, so wire-thunk generation silently excludes it (only same-module
# `Named` types are wire-thunk-eligible — see docs/driver-model.md's
# implementation plan, Stage C's Q3).
#
# Because THIS module is compiled into the same package as
# `driver.globalmemory` (by construction — `leonardo-c build --driver`
# bundles both), `import driver.globalmemory` below is an ordinary,
# statically-known same-package reference. The "driver identity is a
# runtime choice" problem that forces `leo_task_invoke` for the other four
# functions doesn't apply here, since this glue only ever runs inside
# whichever driver package already got selected — `runner.c` just needs
# one fixed, well-known symbol name ("driver.loader.bootstrap") to dlsym
# and call directly, exactly like it already does for
# `cluster.bootstrap.configure`.
#
# `bootstrap` itself is `sync`, not the default modifier — same "uniform,
# easy-to-audit contract" convention as `cluster.bootstrap.configure`
# (which this function is directly analogous to) and the rest of this
# sweep (see cluster.state.leo's header for the incident). Reached only
# via runner.c's direct dlsym of the fixed symbol name above, never
# through ordinary default-modifier call dispatch.
module driver.loader

import core.json
import io.console
import os.process
import driver.globalmemory

# Resolved at runtime via the Symbol Table (scheduler.c's own
# resolve_global_driver_fn, the same mechanism net.tcp.leo's local
# leo_network_driver_* externs already use) — never a static `import
# driver.network`, since that module is explicitly optional. A driver
# package that doesn't bundle a driver.network.leo (or one without
# configure_cluster) gets a silent not-found no-op — bootstrap() below now
# logs which outcome actually happened (see its own comment): before this,
# the bool return was discarded entirely, so there was NO observable signal
# anywhere (not in this module, not in driver.network.init() — a no-op by
# design, not in runner.c) confirming whether the network driver actually
# loaded — indistinguishable, from the printed startup log alone, from it
# not being bundled at all. Found via a user report against the
# distribution package: `driver.network.so` WAS correctly bundled inside
# `default-driver/runtime-drivers.zip` (confirmed directly via `unzip -l`),
# but nothing in the startup output ever said so.
extern sync
    fn leo_network_driver_configure_cluster(node_id: String, ca_path: String, cert_path: String, key_path: String) -> Bool

# Fixed-shape half of the envelope, built via the compiler's declarative
# JSON codec (docs/status.md, "JSON codec"); `driver_config_json` stays a
# raw text splice below — its schema is whatever this driver package's own
# `driver.globalmemory.init` expects, unknown to this generic glue module.
type ClusterConfig(node_id: String, cluster_name: String, ca_path: String, cert_path: String, key_path: String)

public sync fn bootstrap(node_id: String, cluster_name: String, ca_path: String, cert_path: String, key_path: String, driver_config_json: String) -> ()
    String: cluster_json = ClusterConfig(node_id, cluster_name, ca_path, cert_path, key_path).serialize_json()
    String: envelope = "{\"cluster\":" + cluster_json + ",\"driver\":" + driver_config_json + "}"
    match core.json.parse(envelope)
        Err(e: JsonError) =>
            # Every field above is escape_string'd and driver_config_json is
            # either "{}" (no --global-driver-config this phase, see
            # docs/driver-model.md) or a file whoever built the deployment
            # is responsible for shipping as valid JSON — a parse failure
            # here means the composition itself is broken, not a normal
            # runtime condition a caller can recover from. bootstrap() runs
            # directly from runner.c, before any Leonardo `try` frame
            # exists to catch a `raise`, so this reports and exits rather
            # than raising into nothing.
            io.console.eprintln("driver.loader.bootstrap: invalid config JSON: " + e.message)
            os.process.exit(1)
        Ok(config: JsonValue) =>
            driver.globalmemory.init(config)
            # `true` = this driver package bundles a `driver.network` with a
            # public `configure_cluster` and it ran successfully; `false` =
            # not found (a normal, expected outcome for a driver package
            # that doesn't opt in — net.tcp.leo falls back to the direct FFI
            # path in that case) OR present-but-misconfigured (wrong
            # signature / not public). Logged either way so "did the network
            # driver actually load" is visible in the startup output instead
            # of only inferable by reading source or unzipping the package.
            match leo_network_driver_configure_cluster(node_id, ca_path, cert_path, key_path)
                true  => io.console.println("driver.loader.bootstrap: driver.network loaded and configured")
                false => io.console.println("driver.loader.bootstrap: no driver.network in this driver package (cluster-wide port propagation disabled; net.tcp falls back to direct sockets)")
    return ()
