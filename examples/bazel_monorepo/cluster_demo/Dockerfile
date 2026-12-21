# Same minimal distroless/cc base as ../pod/ and ../https_server/ — see
# their Dockerfiles/README.md for the full "no shell" rationale, which
# applies unchanged here.
FROM gcr.io/distroless/cc-debian12

ADD cluster_pod_payload.tar /

# Membership/gossip/admin routing (--node-id, --cert/--key, --rpc-port,
# --obs-port, --gossip-node/--gossip-node2) is entirely `--cluster=
# enabled` CLI flags, passed as trailing `docker run` arguments — Docker
# appends them after this fixed ENTRYPOINT (exec-form, no shell
# involved) exactly like any other argv. See README.md for the actual
# per-node invocations. main.leo's own `dispatch_loop` workload
# additionally reads NODE_ID/CA_PATH/CERT_PATH/KEY_PATH from the
# environment (`-e` flags / docker-compose.yml's `environment:` — see
# main.leo's own header comment for why env vars duplicate the CLI flag
# values rather than a new cluster.bootstrap accessor).
ENTRYPOINT ["/app/leonardo", "/app/cluster_demo.zip", "tests.cluster_cli_node", "--pkg=/app/sdk.zip", "--pkg=/app/runtime-drivers.zip"]
