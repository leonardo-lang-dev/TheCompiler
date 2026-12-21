module runtime.core.ffi.Tls

public extern sync
    fn leo_tls_connect(host: String, port: Int, ca_path: String, cert_path: String, key_path: String, out_handle: *Int) -> Bool
    fn leo_tls_handshake_ms() -> Int
    fn leo_tls_connect_timeout(host: String, port: Int, ca_path: String, cert_path: String, key_path: String, timeout_ms: Int, out_handle: *Int) -> Int
    fn leo_tls_connect_client(host: String, port: Int, out_handle: *Int) -> Bool
    # Why this thread's last HTTPS client connect failed, "" if it didn't
    # (an untrusted certificate, a name that doesn't match the host, ...).
    fn leo_tls_last_error() -> String
    # leo_tls_connect_client bounded by timeout_ms, TCP connect and
    # handshake together: 0 connected, 1 failed, 2 timed out.
    fn leo_tls_connect_client_timeout(host: String, port: Int, timeout_ms: Int, out_handle: *Int) -> Int
    # The same, trusting only a CA file ("": the system's store);
    # timeout_ms <= 0 is no bound.
    fn leo_tls_connect_client_ca(host: String, port: Int, ca_path: String, timeout_ms: Int, out_handle: *Int) -> Int
    fn leo_tls_listen(port: Int, ca_path: String, cert_path: String, key_path: String, out_handle: *Int) -> Bool
    fn leo_tls_accept(listen_handle: Int, out_conn_handle: *Int) -> Bool
    fn leo_tls_send(handle: Int, data: Array(Byte)) -> Int
    fn leo_tls_recv(handle: Int, n: Int) -> Array(Byte)
    fn leo_tls_peer_subject(handle: Int) -> Array(Byte)
    fn leo_tls_close(handle: Int) -> Int
    # Same SO_RCVTIMEO mechanism as leo_tcp_set_recv_timeout — see
    # tls_ops.c's own comment. millis <= 0 clears the timeout.
    fn leo_tls_set_recv_timeout(handle: Int, millis: Int) -> Int
    # Registers listen_handle with the I/O reactor (runtime/io_reactor.c)
    # — see driver.network's serve() and docs/driver-model.md §7.
    fn leo_tls_serve(listen_handle: Int, handler_qualified_name: String) -> Bool
    # ALPN (RFC 7301) — HTTP/2-over-TLS needs "h2"/"http/1.1" negotiation
    # during the handshake; see runtime/tls_ops.c's own comment.
    fn leo_tls_listen_alpn(port: Int, cert_path: String, key_path: String, alpn_protocols_csv: String, out_handle: *Int) -> Bool
    fn leo_tls_connect_client_alpn(host: String, port: Int, ca_path: String, alpn_protocols_csv: String, out_handle: *Int) -> Bool
    fn leo_tls_alpn_selected(handle: Int) -> Array(Byte)
