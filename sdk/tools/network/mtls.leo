# tools.network.mtls — mTLS certificate lifecycle (tooling spec's
# network/mtls.leo; deployment spec's "Livello 2 — mTLS al bootstrap").
#
# Cert issuance/renewal needs an X.509 CA operation (sign a CSR with the
# cluster CA key) — net.tls/runtime.core.ffi.Tls (sdk/net/tls.leo) only
# wrap OpenSSL's connect/listen/accept/send/recv paths today, no
# certificate-authority primitive. generate_node_cert/renew_cert stay
# stubs until that FFI exists (or a subprocess primitive lets this shell
# out to `openssl ca`, same gap as tools.deploy.builder/signer).
# verify_cert has the same gap: checking a cert file against a CA file
# with no live handshake needs an offline X.509 verify primitive, not
# just net.tls's connect-time verification.
module tools.network.mtls

import os.time

type CertError(message: String)

public fn generate_node_cert(node_id: String, ca_key: String) -> Result(String)
    return Err(CertError("generate_node_cert: needs an X.509 CA-signing primitive not yet implemented"))

public sync fn verify_cert(cert_path: String, ca_path: String) -> Result(Bool)
    return Err(CertError("verify_cert: needs an offline X.509 verify primitive not yet implemented"))

public fn renew_cert(node_id: String, ca_key: String) -> Result(String)
    return Err(CertError("renew_cert: needs an X.509 CA-signing primitive not yet implemented"))

# Real event source pending, same reasoning as tools.deploy.cluster/health's
# poll stubs.
fn check_cert_expiry() -> Option(String)
    return None

public stream cert_expiry_events(node_id: String)
    loop
        match check_cert_expiry()
            Some(node: String) => push node
            None                => os.time.sleep_millis(200)

# Placeholder for the spec's `resident agent cert_manager()` — `agent`
# isn't a real Leonardo construct yet (see the paused ai.core.lib design
# discussion). Once it lands this becomes a genuine `resident agent`;
# for now it's a plain fn so callers have a stable name to depend on.
public fn cert_manager_tick() -> Result(Bool)
    return Err(CertError("cert_manager_tick: needs renew_cert/generate_node_cert wired first"))
