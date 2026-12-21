#!/usr/bin/env bash
# Throwaway, self-signed, test-only cert fixtures for the HTTPS pod demo —
# same pattern as runtime/gen_test_certs.sh. net.tls.listen (see main.leo)
# sets SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT (runtime/
# tls_ops.c's configure_ctx) — genuine mutual TLS, so a client cert is
# required too, not just the CA for curl --cacert.
#
# Regenerated fresh on every run; nothing here is committed to the repo
# (see .gitignore) — same "never commit throwaway test key material"
# rule gen_test_certs.sh already follows.
set -euo pipefail
cd "$(dirname "$0")"

rm -rf certs
mkdir -p certs
cd certs

openssl genrsa -out ca.key 2048 >/dev/null 2>&1
openssl req -x509 -new -nodes -key ca.key -sha256 -days 3650 \
    -subj "/O=leonardo-demo/CN=leonardo-demo-ca" -out ca.pem >/dev/null 2>&1

openssl genrsa -out server.key 2048 >/dev/null 2>&1
openssl req -new -key server.key -subj "/O=leonardo-demo/CN=localhost" \
    -out server.csr >/dev/null 2>&1
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial \
    -days 3650 -sha256 -out server.pem >/dev/null 2>&1

openssl genrsa -out client.key 2048 >/dev/null 2>&1
openssl req -new -key client.key -subj "/O=leonardo-demo/CN=leonardo-demo-client" \
    -out client.csr >/dev/null 2>&1
openssl x509 -req -in client.csr -CA ca.pem -CAkey ca.key -CAcreateserial \
    -days 3650 -sha256 -out client.pem >/dev/null 2>&1

rm -f *.csr *.srl ca.key
echo "Test cert fixtures generated in $(pwd)"
