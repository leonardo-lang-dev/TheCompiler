# Two-node HTTPS server demo, in Docker

Two independent container replicas of the same Leonardo HTTPS static-file
server (`main.leo`, a copy of `examples/pwa_https_server.leo`), each doing
a real mTLS handshake and serving real content — validated end to end,
not just built.

**"Two node" here means two independent container replicas**, not
Leonardo's own cluster feature — `main.leo`'s own header comment says so
directly: HTTPS has no `driver.network`/cluster wiring in the SDK today.
This is the same shape as `../pod/`, run twice.

## A real gotcha found while building this

`net.tls.listen` (what `main.leo` uses) sets `SSL_VERIFY_PEER |
SSL_VERIFY_FAIL_IF_NO_PEER_CERT` (`runtime/tls_ops.c`'s `configure_ctx`)
— genuine mutual TLS, requiring a client certificate. `examples/
pwa_https_server.leo`'s own header comment shows `curl --cacert ca.pem
https://...` with no client cert, which fails against the actual server
(confirmed directly: handshake proceeds, then curl gets `certificate
verify failed` on the *server* side — omitted here since it's not the
interesting failure; the client-cert requirement is). `gen_certs.sh`
generates a client cert too, and every `curl` below passes `--cert
client.pem --key client.key` for that reason. Not something this demo
worked around — it's the SDK's actual, currently-undocumented behavior.

## Build and run

```bash
cd examples/bazel_monorepo/https_server
./gen_certs.sh
cd ..
bazel build --noenable_bzlmod //https_server:https_pod_payload
cp bazel-bin/https_server/https_pod_payload.tar https_server/https_pod_payload.tar
docker build -t https-pod-demo -f https_server/Dockerfile https_server/

docker run -d --name https-node-a -p 8443:8443 https-pod-demo
docker run -d --name https-node-b -p 8444:8443 https-pod-demo

CERTS=https_server/certs
curl --cacert "$CERTS/ca.pem" --cert "$CERTS/client.pem" --key "$CERTS/client.key" \
    https://localhost:8443/index.html   # node-a
curl --cacert "$CERTS/ca.pem" --cert "$CERTS/client.pem" --key "$CERTS/client.key" \
    https://localhost:8444/index.html   # node-b
```

Use `localhost`, not `127.0.0.1` — the demo cert's CN is `localhost`, and
`curl` checks the connection hostname against it.

## Validated

Both nodes: real mTLS handshake (TLSv1.2, ECDHE-RSA-AES256-GCM-SHA384),
`HTTP 200`, correct content (`index.html`, 2515 bytes). Independence
confirmed directly: stopped `https-node-a` mid-demo, `https-node-b` kept
serving unaffected (`HTTP 200`), `https-node-a` correctly unreachable
afterward (`HTTP 000`/connection refused) — two genuinely separate
processes, not a shared one.

## Cleanup

```bash
docker rm -f https-node-a https-node-b
docker rmi https-pod-demo
```
