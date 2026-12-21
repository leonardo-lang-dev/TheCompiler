# tools.deploy.cli — the Leonardo-side half of `leonardo-c deploy
# <action> [subaction] [--flags]`. Compiled+run on the fly by
# `leonardo-c` (see main.rs's `cmd_deploy`) through the same `leonardo`
# runtime loader `leonardo-c run`/`leonardo-c cluster` already use — same
# pattern as sdk/cluster/admin_cli.leo, and for the identical reason:
# config travels via env vars (`LEONARDO_DEPLOY_ACTION`,
# `LEONARDO_DEPLOY_SUBACTION`, `LEONARDO_DEPLOY_ARG`, plus one
# `LEONARDO_DEPLOY_<FLAG>` per `--flag=value` the Rust side saw), not a
# dedicated FFI configure() call — a one-shot CLI invocation has no
# "configure once, run forever" lifecycle need.
#
# Excluded from sdk-lib/sdk.zip (see runtime/Makefile's SDK_LEO_SRCS) —
# same reason admin_cli.leo/driver/loader.leo/cluster/bootstrap.leo are:
# this is a one-shot ephemeral entry-point module, not a library module
# other packages import.
#
# Most branches below call into stubs (tools.deploy.builder/signer/
# updater, tools.model.downloader's fetch_model_bytes, tools.network.mtls)
# that return Err(...) until their real backends (subprocess execution,
# a K8s client, an X.509 CA primitive) exist — see each module's own
# header comment. The dispatch shape itself is real and complete.
module tools.deploy.cli

import io.console
import os.process
import os.fs
import tools.deploy.oci
import tools.deploy.builder
import tools.deploy.signer
import tools.deploy.cluster
import tools.deploy.health
import tools.deploy.updater
import tools.model.downloader
import tools.model.registry

fn env_or(name: String, fallback: String) -> String
    return os.process.env(name) otherwise fallback

fn flag(name: String) -> String
    return env_or("LEONARDO_DEPLOY_" + name, "")

fn ok_exit(message: String) -> Int
    io.console.println(message)
    return 0

fn err_exit(message: String) -> Int
    io.console.eprintln("error: " + message)
    return 1

# Local-only dry run: pulls the base image and assembles this package's
# own layer + rebased config/manifest in memory, without pushing
# anything — useful to confirm an image builds before actually pushing
# it (which re-does this same work — see do_push's own comment on why
# there's no cross-invocation image cache to push from instead).
fn do_build() -> Int
    match tools.deploy.builder.build_container(flag("BINARY"), flag("ARG"), flag("BASE_REGISTRY"), flag("BASE_REPO"), flag("BASE_TAG"))
        Ok(built: BuiltImage) =>
            BaseImage: base_img = built.base
            Array(BaseLayer): base_layers = base_img.layers
            LayerBuild: new_layer = built.new_layer
            return ok_exit("built ok (base layers=" + (base_layers.len() as String) + ", new layer digest=" + new_layer.digest + ")")
        Err(e: DeployError) =>
            return err_exit(e.message)

fn do_sign() -> Int
    match os.fs.open_read(flag("KEY"))
        Err(e: IOError) =>
            return err_exit("cannot open key file '" + flag("KEY") + "'")
        Ok(f: File) =>
            Array(Byte): key_bytes = f.read_all()
            f.close()
            match tools.deploy.signer.sign_image(flag("REGISTRY"), flag("REPO"), flag("ARG"), key_bytes, flag("TOKEN"))
                Ok(digest: String) => return ok_exit(digest)
                Err(e2: DeployError) => return err_exit(e2.message)

# Builds (pulls base + assembles the new layer, same as do_build) and
# pushes in one invocation — there's no local image cache between
# separate `leonardo-c deploy build`/`deploy push` invocations to push
# an already-built image out of (each CLI invocation is its own process,
# per this module's own header comment), so push always rebuilds first.
fn do_push() -> Int
    match tools.deploy.builder.build_container(flag("BINARY"), flag("ARG"), flag("BASE_REGISTRY"), flag("BASE_REPO"), flag("BASE_TAG"))
        Err(e: DeployError) =>
            return err_exit(e.message)
        Ok(built: BuiltImage) =>
            match tools.deploy.builder.push_container(built, flag("REGISTRY"), flag("REPO"), flag("TAG"), flag("TOKEN"))
                Ok(digest: String) => return ok_exit(digest)
                Err(e2: DeployError) => return err_exit(e2.message)

fn do_cluster() -> Int
    String: sub = flag("SUBACTION")
    match sub == "init"
        true =>
            match tools.deploy.cluster.init_cluster(flag("NAME"), flag("SEED"))
                Ok(s: String) => return ok_exit(s)
                Err(e: DeployError) => return err_exit(e.message)
        false =>
            match sub == "status"
                true =>
                    match tools.deploy.cluster.cluster_status(flag("CLUSTER"))
                        Ok(s: String) => return ok_exit(s)
                        Err(e: DeployError) => return err_exit(e.message)
                false =>
                    match sub == "join"
                        true => return err_exit("cluster join: not yet implemented")
                        false =>
                            match sub == "leave"
                                true =>
                                    match tools.deploy.cluster.remove_node(flag("NODE"))
                                        Ok(v: Bool) => return ok_exit("removed")
                                        Err(e: DeployError) => return err_exit(e.message)
                                false => return err_exit("cluster: unknown subaction '" + sub + "' (expected init, status, join, or leave)")

fn do_update() -> Int
    match tools.deploy.updater.rolling_update(flag("ARG"), flag("CLUSTER"))
        Ok(v: Bool) => return ok_exit("update complete")
        Err(e: UpdateError) => return err_exit(e.message)

fn do_rollback() -> Int
    match tools.deploy.updater.rollback(flag("CLUSTER"), flag("VERSION"))
        Ok(v: Bool) => return ok_exit("rollback complete")
        Err(e: UpdateError) => return err_exit(e.message)

fn do_model() -> Int
    String: sub = flag("SUBACTION")
    match sub == "download"
        true =>
            match tools.model.downloader.ensure_model(flag("SOURCE"), flag("ID"), flag("VOLUME"))
                Ok(v: Bool) => return ok_exit("model ready")
                Err(e: ModelError) => return err_exit(e.message)
        false =>
            match sub == "status"
                true =>
                    Bool: ready = tools.model.registry.model_ready(flag("VOLUME"))
                    match ready
                        true  => return ok_exit("ready")
                        false => return ok_exit("not ready")
                false => return err_exit("model: unknown subaction '" + sub + "' (expected download or status)")

fn do_health() -> Int
    ClusterMetrics: m = tools.deploy.health.cluster_metrics()
    match tools.deploy.health.readiness()
        true  => return ok_exit("ready (peers=" + (m.peer_count as String) + " tasks=" + (m.task_count as String) + ")")
        false => return ok_exit("not ready (peers=" + (m.peer_count as String) + " tasks=" + (m.task_count as String) + ")")

fn do_metrics() -> Int
    ClusterMetrics: m = tools.deploy.health.cluster_metrics()
    return ok_exit("peers=" + (m.peer_count as String) + " tasks=" + (m.task_count as String) + " tokens=" + (m.token_count as String))

fn do_logs() -> Int
    return err_exit("logs: needs a K8s API client (or a per-node remote log stream) not yet implemented")

public fn run() -> Int
    String: action = flag("ACTION")
    match action == "build"
        true => return do_build()
        false =>
            match action == "sign"
                true => return do_sign()
                false =>
                    match action == "push"
                        true => return do_push()
                        false =>
                            match action == "cluster"
                                true => return do_cluster()
                                false =>
                                    match action == "update"
                                        true => return do_update()
                                        false =>
                                            match action == "rollback"
                                                true => return do_rollback()
                                                false =>
                                                    match action == "model"
                                                        true => return do_model()
                                                        false =>
                                                            match action == "health"
                                                                true => return do_health()
                                                                false =>
                                                                    match action == "metrics"
                                                                        true => return do_metrics()
                                                                        false =>
                                                                            match action == "logs"
                                                                                true => return do_logs()
                                                                                false => return err_exit("deploy: unknown action '" + action + "'")
