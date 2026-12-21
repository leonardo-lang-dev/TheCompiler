module runtime.core.ffi.Tcp

# Raw C bindings for runtime/tcp_ops.c.
# Use net.tcp for the safe, ergonomic API.
public extern sync
    fn leo_tcp_connect(host: String, port: Int, out_handle: *Int) -> Bool
    # leo_tcp_connect bounded by timeout_ms: 0 connected, 1 failed, 2 timed
    # out (an unreachable host fails at the deadline, not after the
    # kernel's ~2 min of SYN retries).
    fn leo_tcp_connect_timeout(host: String, port: Int, timeout_ms: Int, out_handle: *Int) -> Int
    fn leo_tcp_listen(port: Int, out_handle: *Int) -> Bool
    fn leo_tcp_accept(listen_handle: Int, out_conn_handle: *Int) -> Bool
    fn leo_tcp_send(handle: Int, data: Array(Byte)) -> Int
    fn leo_tcp_recv(handle: Int, n: Int) -> Array(Byte)
    fn leo_tcp_close(handle: Int) -> Int
    # Bounds a subsequent leo_tcp_recv() to at most millis before it gives
    # up (SO_RCVTIMEO) — see tcp_ops.c's own comment. millis <= 0 clears
    # the timeout (blocking recv, the socket's default).
    fn leo_tcp_set_recv_timeout(handle: Int, millis: Int) -> Int
    # Registers listen_handle with the I/O reactor (runtime/io_reactor.c)
    # instead of accepting anything itself. Superseded by leo_tcp_serve_
    # stream below as driver.network's own serve() dispatch target — kept
    # here as still-valid, still-generic reactor infrastructure (the
    # handler-by-name registration path io_reactor.c still supports),
    # just no longer called from net.tcp.leo.
    fn leo_tcp_serve(listen_handle: Int, handler_qualified_name: String) -> Bool
    # Stream-based serve() (docs/driver-model.md §7): registers
    # listen_handle with the reactor's stream-dispatch mode and spawns
    # `handler` once on its own dedicated thread — see tcp_ops.c's
    # leo_tcp_serve_stream for the exact mechanism.
    fn leo_tcp_serve_stream(listen_handle: Int, conn_stream: Stream(Int), handler: fn(Stream(Int)) -> ()) -> Bool
    # TcpConnection.as_stream() (TCP only): non-blocking per-connection
    # data via the same epoll reactor, with backpressure — see
    # runtime/io_reactor.c's g_conn_data table.
    fn leo_tcp_register_conn_data_stream(handle: Int, data_stream: Stream(Array(Byte))) -> Bool
    fn leo_tcp_deregister_conn_data_stream(handle: Int) -> Bool
    # TcpListener.close(): closes (never destroys) the listener's own
    # accept-stream if serve() was ever called on it.
    fn leo_tcp_close_listener_stream(listen_handle: Int) -> Bool
    # Arc B integration point (docs/status.md): recovers the port number
    # a listening handle is bound to (via getsockname()), since driver.
    # network.serve_stream() only ever receives the raw fd. -1 on error.
    fn leo_tcp_get_local_port(handle: Int) -> Int
