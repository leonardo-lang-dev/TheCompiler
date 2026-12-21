#!/usr/bin/env bash
# Throwaway, self-signed, test-only cert fixtures — one shared CA plus one
# leaf cert per node, both trusted by it (cluster.rpc's mTLS is symmetric:
# every node both listens and dials out, so there's no real "server" vs
# "client" cert distinction here, unlike ../https_server/gen_certs.sh).
# Same "never commit test key material" rule as runtime/gen_test_certs.sh.
set -euo pipefail
cd "$(dirname "$0")"

rm -rf certs
mkdir -p certs
cd certs

openssl genrsa -out ca.key 2048 >/dev/null 2>&1
openssl req -x509 -new -nodes -key ca.key -sha256 -days 3650 \
    -subj "/O=leonardo-demo/CN=leonardo-cluster-demo-ca" -out ca.pem >/dev/null 2>&1

gen_leaf() {
    local name="$1"
    openssl genrsa -out "${name}.key" 2048 >/dev/null 2>&1
    openssl req -new -key "${name}.key" -subj "/O=leonardo-demo/CN=${name}" \
        -out "${name}.csr" >/dev/null 2>&1
    openssl x509 -req -in "${name}.csr" -CA ca.pem -CAkey ca.key -CAcreateserial \
        -days 3650 -sha256 -out "${name}.pem" >/dev/null 2>&1
}

gen_leaf node-a
gen_leaf node-b
gen_leaf node-c
gen_leaf node-d

rm -f *.csr *.srl ca.key
echo "Test cert fixtures generated in $(pwd)"
