# tools.deploy.config — ConfigMap + Secret access (tooling spec's
# config.leo). Real, not a stub: K8s projects ConfigMap `data` keys and
# Secret file paths into the pod exactly the way every other cluster
# bootstrap value already reaches this runtime — env vars (see
# sdk/cluster/admin_cli.leo's `env_or`/`env_int`, and
# tests/demo_two_node_cluster.leo before it) and mounted files
# (`--ca=/certs/ca.crt` etc. in the deployment spec's bootstrap
# invocation). This module is just named getters over that same
# mechanism, matching the deployment spec's ConfigMap/Secret example
# keys exactly (`CLUSTER_NAME`, `SEED_NODE`, `AI_DRIVER`, `MODEL_SOURCE`,
# `MODEL_ID`, `MODEL_VOLUME`, `PAGE_SIZE`, `STREAM_MAX_SIZE`) plus the
# conventional Secret mount paths (`/certs/{ca,node}.{crt,key}`).
module tools.deploy.config

import os.process

fn env_or(name: String, fallback: String) -> String
    return os.process.env(name) otherwise fallback

fn env_int(name: String, fallback: Int) -> Int
    String: raw = os.process.env(name) otherwise ""
    return (raw as Int) otherwise fallback

public fn cluster_name() -> String
    return env_or("CLUSTER_NAME", "")

public fn seed_node() -> String
    return env_or("SEED_NODE", "")

public fn ai_driver() -> String
    return env_or("AI_DRIVER", "")

public fn model_source() -> String
    return env_or("MODEL_SOURCE", "huggingface")

public fn model_id() -> String
    return env_or("MODEL_ID", "")

public fn model_volume() -> String
    return env_or("MODEL_VOLUME", "/leonardo-shared/models")

public fn page_size() -> Int
    return env_int("PAGE_SIZE", 4096)

public fn stream_max_size() -> String
    return env_or("STREAM_MAX_SIZE", "512mb")

public fn ca_path() -> String
    return env_or("LEONARDO_CA_PATH", "/certs/ca.crt")

public fn cert_path() -> String
    return env_or("LEONARDO_CERT_PATH", "/certs/node.crt")

public fn key_path() -> String
    return env_or("LEONARDO_KEY_PATH", "/certs/node.key")
