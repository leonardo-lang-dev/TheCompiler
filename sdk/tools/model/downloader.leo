# tools.model.downloader — model source driver manager (tooling spec's
# model/downloader.leo; deployment spec's "Model Source Driver —
# pluggabile" and "Bootstrap del modello").
#
# The lock/ready orchestration below is real, built entirely on
# tools.model.registry's os.fs-backed primitives — no network needed, so
# it's independently testable today (concurrent-pod races aside, see
# registry.leo's own caveat on acquire_lock). `fetch_model_bytes` — the
# actual huggingface/s3/registry/custom-driver byte transfer — is a
# separate, substantial feature (a pluggable-driver dispatch not unlike
# the native-library dlopen mechanism CLAUDE.md's generic-external-FFI
# section describes) and stays a stub until that's designed; net.http
# exists for the plain-HTTP case but the deployment spec's default
# source is HuggingFace over HTTPS, which needs net.tls wired the same
# way, plus S3/registry auth and the `--model-source=my_driver.so`
# custom-driver path. Wiring that in is out of scope for this pass.
module tools.model.downloader

import tools.model.registry
import os.fs
import os.time

type ModelError(message: String)

fn poll_download_progress() -> Option(Int)
    return None

public stream download_progress(percentuale: Int)
    loop
        match poll_download_progress()
            Some(pct: Int) => push pct
            None           => os.time.sleep_millis(200)

fn fetch_model_bytes(source: String, model_id: String, volume: String) -> Result(Bool)
    return Err(ModelError("fetch_model_bytes: source '" + source + "' not yet implemented — pluggable model-source drivers (huggingface/s3/registry/custom) are a separate feature, see this module's header comment"))

# Bootstrap sequence exactly as the deployment spec describes it: ready
# check -> lock acquisition -> download -> ready marker -> lock release,
# with a losing racer waiting rather than downloading a second copy.
public fn ensure_model(source: String, model_id: String, volume: String) -> Result(Bool)
    match tools.model.registry.model_ready(volume)
        true  => return Ok(true)
        false =>
            match tools.model.registry.acquire_lock(volume)
                false => return wait_for_model(volume)
                true  =>
                    match fetch_model_bytes(source, model_id, volume)
                        Err(e: ModelError) =>
                            tools.model.registry.release_lock(volume)
                            return Err(e)
                        Ok(v: Bool) =>
                            match tools.model.registry.write_ready_marker(volume)
                                Err(e: IOError) =>
                                    tools.model.registry.release_lock(volume)
                                    return Err(ModelError("write_ready_marker failed: " + e.message))
                                Ok(w: Bool) =>
                                    tools.model.registry.release_lock(volume)
                                    return Ok(true)

fn wait_for_model(volume: String) -> Result(Bool)
    Int: waited_ms = 0
    loop
        match tools.model.registry.model_ready(volume)
            true => return Ok(true)
            false =>
                match waited_ms >= 300000
                    true => return Err(ModelError("wait_for_model: timed out after 5 minutes waiting for '.model-ready' in " + volume))
                    false =>
                        os.time.sleep_millis(500)
                        waited_ms = waited_ms + 500
    return Err(ModelError("unreachable"))
