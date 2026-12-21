module net.tls

import runtime.core.ffi.Tls as Tls
import net.tcp
import core.bytes
import core.strings

# Reuses net.tcp's NetError rather than defining a duplicate — a failed
# TLS connect/listen/accept is still just "couldn't establish a
# connection" from the caller's point of view.

public interface TlsConnection
    private construct
    Int: handle

    # See net.tcp.TcpConnection.with()'s own comment for why this
    # reconstruct-from-field + sync shape is the correct one here too —
    # identical bare-Int-handle exposure, identical fix.
    public sync fn with(f: fn(TlsConnection) -> ()) -> ()
        f(TlsConnection(handle))
        return ()

    public sync fn send_bytes(data: Array(Byte)) -> Int
        return Tls.leo_tls_send(handle, data)

    public sync fn recv_bytes(n: Int) -> Array(Byte)
        return Tls.leo_tls_recv(handle, n)

    # Bounds a subsequent recv_bytes() to at most millis before it gives up
    # and returns an empty array, as if the peer had closed (SO_RCVTIMEO on
    # the underlying fd — see tls_ops.c's own comment). millis <= 0 clears
    # the timeout back to blocking.
    public sync fn set_recv_timeout(millis: Int) -> Int
        return Tls.leo_tls_set_recv_timeout(handle, millis)

    # The peer certificate's subject DN (e.g. "/C=US/O=leonardo-cluster/CN=node-3"),
    # verified during the handshake. Cluster_Name extension matching and
    # any other membership policy is built on top of this — see
    # docs/distributed-scheduler-architecture.md §3.2.
    public sync fn peer_subject() -> String
        return core.bytes.to_string(Tls.leo_tls_peer_subject(handle))

    public sync fn close() -> Int
        return Tls.leo_tls_close(handle)

    # The protocol ALPN actually negotiated during the handshake (e.g.
    # "h2" or "http/1.1") — empty string if neither side supported ALPN
    # or they had nothing in common. Only meaningful for connections
    # from an ALPN-aware listen()/connect_client() call below; a
    # connection from the plain connect()/connect_client()/listen()
    # never offered any protocol, so this is always "" for those.
    public sync fn alpn_protocol() -> String
        return core.bytes.to_string(Tls.leo_tls_alpn_selected(handle))

# Same same-process client+server smoke-testability as net.tcp's
# TcpListener: the underlying listen socket's backlog already holds the
# pending connection before accept() is called.
public interface TlsListener
    private construct
    Int: handle

    public sync fn accept() -> Result(TlsConnection)
        Int: h = 0
        match Tls.leo_tls_accept(handle, &h)
            true =>
                return Ok(TlsConnection(h))
            false =>
                return Err(NetError("mTLS accept/handshake failed"))

    public sync fn close() -> Int
        return Tls.leo_tls_close(handle)

public fn connect(host: String, port: Int, ca_path: String, cert_path: String, key_path: String) -> Result(TlsConnection)
    Int: h = 0
    match Tls.leo_tls_connect(host, port, ca_path, cert_path, key_path, &h)
        true =>
            return Ok(TlsConnection(h))
        false =>
            return Err(NetError("cannot establish mTLS connection to '" + host + "'"))

# How long connect waits for the mutual-TLS handshake, in ms:
# LEO_TLS_HANDSHAKE_MS, default 5000.
public sync fn handshake_ms() -> Int
    return Tls.leo_tls_handshake_ms()

# Whether connect_timeout's error says its deadline passed (the peer may
# be alive and slow), rather than that the peer refused or failed.
public sync fn is_timeout(e: NetError) -> Bool
    return core.strings.starts_with(e.message, TIMED_OUT)

const String: TIMED_OUT = "timed out: "

# connect, giving up after timeout_ms: the TCP connect and the mutual-TLS
# handshake share one deadline. connect itself bounds the handshake (5 s)
# but not the TCP connect: a peer whose packets are dropped holds it for
# the kernel's ~2 minutes.
public fn connect_timeout(host: String, port: Int, ca_path: String, cert_path: String, key_path: String, timeout_ms: Int) -> Result(TlsConnection)
    Int: h = 0
    Int: status = Tls.leo_tls_connect_timeout(host, port, ca_path, cert_path, key_path, timeout_ms, &h)
    match status == 0
        true => return Ok(TlsConnection(h))
        false =>
            match status == 2
                true => return Err(NetError(TIMED_OUT + "no mTLS connection to '" + host + ":" + (port as String) + "' within " + (timeout_ms as String) + " ms"))
                false => return Err(NetError("cannot establish mTLS connection to '" + host + "'"))

# Standard client HTTPS connect — system trust store, SNI + hostname
# verification, no client certificate. For talking to ordinary internet
# servers (e.g. a container registry), not cluster-membership mTLS —
# see connect() above for that. Reuses TlsConnection: its send_bytes/
# recv_bytes/close/peer_subject methods are already handle-index-generic,
# so no separate connection type is needed for this second connect path.
public fn connect_client(host: String, port: Int) -> Result(TlsConnection)
    Int: h = 0
    match Tls.leo_tls_connect_client(host, port, &h)
        true =>
            return Ok(TlsConnection(h))
        false =>
            return Err(NetError("cannot establish HTTPS connection to '" + host + "'" + why_not()))

# ": <why>" for the last HTTPS connect that failed on this thread, "" when
# the runtime doesn't know.
sync fn why_not() -> String
    String: why = Tls.leo_tls_last_error()
    match why == ""
        true => return ""
        false => return ": " + why

# connect_client, giving up after timeout_ms: the TCP connect and the TLS
# handshake share the budget. Err(NetError("timed out: ...")) when it
# passes. connect_client itself has no bound at all: a peer that accepts
# and never answers the handshake hangs it.
public fn connect_client_timeout(host: String, port: Int, timeout_ms: Int) -> Result(TlsConnection)
    return connect_client_ca(host, port, "", timeout_ms)

# connect_client_timeout to a server whose certificate is signed by a
# private CA: the CA file `ca_path` (PEM) is trusted, and nothing else;
# the certificate must still name the host (or hold its IP address). ""
# is the system's trust store; `timeout_ms` <= 0 is no bound.
public fn connect_client_ca(host: String, port: Int, ca_path: String, timeout_ms: Int) -> Result(TlsConnection)
    Int: h = 0
    Int: status = Tls.leo_tls_connect_client_ca(host, port, ca_path, timeout_ms, &h)
    match status == 0
        true => return Ok(TlsConnection(h))
        false =>
            match status == 2
                true => return Err(NetError("timed out: no HTTPS connection to '" + host + ":" + (port as String) + "' within " + (timeout_ms as String) + " ms"))
                false => return Err(NetError("cannot establish HTTPS connection to '" + host + "'" + why_not()))

public fn listen(port: Int, ca_path: String, cert_path: String, key_path: String) -> Result(TlsListener)
    Int: h = 0
    match Tls.leo_tls_listen(port, ca_path, cert_path, key_path, &h)
        true =>
            return Ok(TlsListener(h))
        false =>
            return Err(NetError("cannot listen on port with given TLS config"))

# ALPN-aware variants — `protocols` is the caller's own preference order
# (e.g. ["h2", "http/1.1"]); see TlsConnection.alpn_protocol() to read
# back what was actually negotiated. Kept separate from plain listen()/
# connect_client() above rather than adding an optional parameter to
# them, so every existing caller keeps negotiating nothing, unchanged.
# listen_alpn() is server-only-authenticated (no ca_path — clients are
# never asked for a certificate), the trust model an ordinary HTTP/2 web
# server needs, not listen()'s mutual-TLS cluster-membership model.

public fn listen_alpn(port: Int, cert_path: String, key_path: String, protocols: Array(String)) -> Result(TlsListener)
    Int: h = 0
    match Tls.leo_tls_listen_alpn(port, cert_path, key_path, core.strings.join(protocols, ","), &h)
        true =>
            return Ok(TlsListener(h))
        false =>
            return Err(NetError("cannot listen on port with given TLS/ALPN config"))

# System trust store, no client certificate — for talking to real
# internet HTTP/2 servers, exactly like connect_client() above.
public fn connect_client_alpn(host: String, port: Int, protocols: Array(String)) -> Result(TlsConnection)
    Int: h = 0
    match Tls.leo_tls_connect_client_alpn(host, port, "", core.strings.join(protocols, ","), &h)
        true =>
            return Ok(TlsConnection(h))
        false =>
            return Err(NetError("cannot establish HTTPS/ALPN connection to '" + host + "'"))

# Same, but trust is pinned to `ca_path` instead of the system store —
# still no client certificate sent. Lets a test (or an internal
# deployment with its own CA) connect to a self-signed/private-CA HTTP/2
# server without needing it in the OS trust store.
public fn connect_client_alpn_ca(host: String, port: Int, ca_path: String, protocols: Array(String)) -> Result(TlsConnection)
    Int: h = 0
    match Tls.leo_tls_connect_client_alpn(host, port, ca_path, core.strings.join(protocols, ","), &h)
        true =>
            return Ok(TlsConnection(h))
        false =>
            return Err(NetError("cannot establish HTTPS/ALPN connection to '" + host + "'"))
