#!/usr/bin/env bash
# Regenerates the test-only TLS certificates embedded in
# tests/sdk_https_server_test.leo and tests/sdk_tls_alpn_test.leo (their
# *_PEM constants), and prints them as Leonardo string literals to paste.
# The tests used to run these same openssl commands through a POSIX shell
# at every run; embedding the output keeps them self-contained and lets them
# run on Windows too (0.7 plan W5). Long validity: test fixtures only,
# never trusted outside these tests.
set -euo pipefail
d=$(mktemp -d)
cd "$d"
days=36500
# Mutual TLS (sdk_https_server_test): a CA, and a server and a client
# certificate it signs.
openssl genrsa -out ca.key 2048 2>/dev/null
openssl req -x509 -new -nodes -key ca.key -sha256 -days $days -subj "/O=leonardo-test/CN=ca" -out ca.pem
for who in server client; do
    openssl genrsa -out $who.key 2048 2>/dev/null
    openssl req -new -key $who.key -subj "/O=leonardo-test/CN=$who" -out $who.csr
    openssl x509 -req -in $who.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days $days -sha256 -out $who.pem 2>/dev/null
done
# ALPN (sdk_tls_alpn_test): a self-signed server certificate for 127.0.0.1.
openssl genrsa -out alpn.key 2048 2>/dev/null
openssl req -x509 -new -nodes -key alpn.key -sha256 -days $days -subj "/O=leonardo-test/CN=127.0.0.1" \
    -addext "subjectAltName=IP:127.0.0.1" -out alpn.pem
lit() { printf '"%s"\n' "$(sed 's/$/\\n/' "$1" | tr -d '\n')"; }
for f in ca.pem server.pem server.key client.pem client.key alpn.pem alpn.key; do
    echo "$f: $(lit $f)"
done
rm -rf "$d"
