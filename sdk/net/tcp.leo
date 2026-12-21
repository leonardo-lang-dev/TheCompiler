module net.tcp

import runtime.core.ffi.Tcp as Tcp

# driver.network dispatch primitives (runtime/scheduler.c, docs/driver-
# model.md §7) — resolved via the Symbol Table against whatever driver
# package is currently loaded, if any. Declared locally (not in a shared
# runtime.core.ffi.* module) matching the existing local-extern-block
# precedent driver packages themselves already use (e.g.
# runtime/default-driver-src/globalmemory.leo's own leo_driver_kv_*
# block) — this FFI surface is specific to net.tcp's own driver-dispatch
# wiring, not a general-purpose shared binding.
#
# Status codes (leo_network_driver_listen/serve/connect — see scheduler.c's
# own doc comment for the authoritative definition):
#   0 = success            1 = no driver.network — fall back to direct FFI
#   2 = signature mismatch 3 = not public (2/3: driver present but broken)
#   4 = driver present and called, but its own operation failed
# leo_network_driver_send/recv/close instead write a plain found/not-found
# bool: net.tcp's send_bytes/recv_bytes/close were always raw Int/
# Array(Byte) returns (no Result wrapper), so there's no separate error
# shape to construct — once found, the driver's own return value IS the
# result, exactly mirroring what the direct FFI path already returns.
extern sync
    fn leo_network_driver_listen(port: Int, out_handle: *Int) -> Int
    fn leo_network_driver_serve_stream(listener_handle: Int, conn_stream: Stream(Int), handler: fn(Stream(Int)) -> ()) -> Int
    fn leo_network_driver_connect(host: String, port: Int, out_handle: *Int) -> Int
    fn leo_network_driver_connect_timeout(host: String, port: Int, timeout_ms: Int, out_handle: *Int) -> Int
    fn leo_network_driver_send(conn_handle: Int, data: Array(Byte), found_out: *Bool) -> Int
    fn leo_network_driver_recv(conn_handle: Int, n: Int, found_out: *Bool) -> Array(Byte)
    fn leo_network_driver_close(handle: Int, found_out: *Bool) -> Int

public type NetError(message: String)

public interface TcpConnection
    private construct
    Int: handle

    # Leonardo has no `self` expression (fields bind by bare name, not
    # `self.field` — confirmed nowhere in the lexer's keyword table), so
    # the whole-instance value handed to `f` is reconstructed from this
    # method's own `handle` field. That reconstruction is same-module
    # (this method lives in net.tcp itself), so `private construct`
    # doesn't block it. `sync` is load-bearing, not stylistic: it
    # guarantees `f` executes in-place (same node, same memory, no
    # write-back — see CLAUDE.md's call-semantics table), so a
    # `TcpConnection` — a bare Int handle meaningful only on the node
    # that accepted it — can never be smuggled onto another node via a
    # default-modifier or plain `future` handler the way a raw call to
    # `f` directly would allow.
    public sync fn with(f: fn(TcpConnection) -> ()) -> ()
        f(TcpConnection(handle))
        return ()

    public sync fn send_bytes(data: Array(Byte)) -> Int
        Bool: found = false
        Int: result = leo_network_driver_send(handle, data, &found)
        match found
            true =>
                return result
            false =>
                return Tcp.leo_tcp_send(handle, data)

    public sync fn recv_bytes(n: Int) -> Array(Byte)
        Bool: found = false
        Array(Byte): result = leo_network_driver_recv(handle, n, &found)
        match found
            true =>
                return result
            false =>
                return Tcp.leo_tcp_recv(handle, n)

    # Bounds a subsequent recv_bytes() to at most millis before it gives up
    # and returns an empty array, as if the peer had closed (SO_RCVTIMEO —
    # see tcp_ops.c's own comment). millis <= 0 clears the timeout back to
    # blocking. Deliberately NOT driver-dispatched, same reasoning as
    # as_stream() below: a raw socket option, not a capability a third-
    # party driver.network abstraction necessarily exposes uniformly.
    public sync fn set_recv_timeout(millis: Int) -> Int
        return Tcp.leo_tcp_set_recv_timeout(handle, millis)

    # Per-connection, epoll-driven, backpressure-aware data stream (TCP
    # only — runtime/io_reactor.c's own header comment explains why TLS
    # isn't in scope: SSL_read/SSL_write have no SSL_ERROR_WANT_READ/
    # WANT_WRITE handling to build a non-blocking state machine on top
    # of). Deliberately NOT driver-dispatched, same reasoning as
    # accept() below: this capability is tied to THIS runtime's own
    # reactor (io_reactor.c's g_conn_data table), not something a third-
    # party driver.network could meaningfully swap the way listen/
    # connect/send/recv/close can. `data`'s placeholder body is never
    # `.start`'d in the Leonardo sense — Tcp.leo_tcp_register_conn_data_
    # stream flips its runtime state directly and registers it with the
    # reactor, which becomes the real (and only) producer.
    #
    # Returns a Cursor directly, NOT the Stream itself — subscribing here,
    # BEFORE registering with the reactor, is load-bearing, not stylistic.
    # If a caller received the raw Stream and subscribed to it themselves
    # afterward, the reactor could already be draining the socket (data
    # already sitting in the kernel receive buffer for an established
    # connection is delivered on the very first epoll_wait, sometimes
    # before the caller's own next line of code runs) — leo_stream_
    # subscribe() starts a cursor's read_count at the CURRENT write head,
    # so any chunk pushed before that subscribe() call is silently skipped
    # forever (found empirically: a client that sent one write immediately
    # after connecting had it dropped, then the loop legitimately timed
    # out waiting for data that would never come). Subscribing here, before
    # Tcp.leo_tcp_register_conn_data_stream ever runs, guarantees the
    # cursor's read_count starts at 0 while total_written is still
    # provably 0 (nothing can push before the reactor even knows about
    # this fd) — no race window exists to lose the connection's first
    # bytes.
    public sync fn as_stream() -> Result(Cursor(Array(Byte)))
        stream data(Array(Byte))
            close
        Cursor(Array(Byte)): dcur = data.subscribe()
        match Tcp.leo_tcp_register_conn_data_stream(handle, data)
            true =>
                return Ok(dcur)
            false =>
                return Err(NetError("as_stream() registration failed (reactor not started, or too many active data streams)"))

    public sync fn close() -> Int
        Bool: deregistered = Tcp.leo_tcp_deregister_conn_data_stream(handle)
        Bool: found = false
        Int: result = leo_network_driver_close(handle, &found)
        match found
            true =>
                return result
            false =>
                return Tcp.leo_tcp_close(handle)

# A listening socket's backlog queues fully-established connections as soon
# as a client connects — accept() just dequeues one. That means a listener
# and a loopback client can be driven entirely sequentially in one thread
# (listen, then connect, then accept the now-queued connection): no real
# concurrency needed for the common same-process client+server case.
#
# accept() is deliberately NOT driver-dispatched — it stays exactly as it
# was before driver.network existed, direct FFI only. serve() (below) is
# the driver-mediated replacement for a hand-rolled accept loop; the two
# are alternatives, not layers — an application picks one pattern per
# listener, not both.
public interface TcpListener
    private construct
    Int: handle

    public sync fn accept() -> Result(TcpConnection)
        Int: h = 0
        match Tcp.leo_tcp_accept(handle, &h)
            true =>
                return Ok(TcpConnection(h))
            false =>
                return Err(NetError("accept failed"))

    public sync fn close() -> Int
        Bool: closed_stream = Tcp.leo_tcp_close_listener_stream(handle)
        Bool: found = false
        Int: result = leo_network_driver_close(handle, &found)
        match found
            true =>
                return result
            false =>
                return Tcp.leo_tcp_close(handle)

    # Registers this listener with the active driver.network's accept
    # reactor (docs/driver-model.md §7): `handler` is invoked ONCE — not
    # once per connection — and handed a Stream(Int) that the reactor
    # pushes each accepted connection's raw handle into directly (no
    # worker-pool dispatch at all for this mode). `handler`'s own loop
    # reads it: `Cursor(Int): cur = conns.subscribe(); loop { match
    # cur.read_timeout(ms) { Some(h) => TcpConnection(h).with(...) ; None
    # => break } }` — matching TcpConnection's own private-construct/
    # sync .with() shape (this interface's own header comment), so a
    # bare TcpConnection can never reach a default-modifier/plain-future
    # function even through this path. `conns` is never `.start`'d as a
    # Leonardo producer — its body is a placeholder that never runs; the
    # reactor pushes into its raw handle from C, not from this stream's
    # own declared body (see gen_stream_inline's "fresh handle every
    # execution" guarantee — this is exactly the primitive it already
    # provides, no new language feature needed for the handle itself).
    # Unlike every other method here, there is no non-driver fallback:
    # without an active driver.network, this always returns Err — see
    # this module's own extern block comment for why (accept-loop-free
    # serving has no meaning without something actually running the
    # reactor). Alternative to, not a layer on top of, accept()/a hand-
    # rolled accept loop — pick one pattern per listener, not both.
    public sync fn serve(handler: fn(Stream(Int)) -> ()) -> Result(())
        stream conns(Int)
            close
        Int: status = leo_network_driver_serve_stream(handle, conns, handler)
        match status == 0
            true =>
                return Ok(())
            false =>
                match status == 1
                    true =>
                        return Err(NetError("no network driver active — serve() requires one (see docs/driver-model.md §7)"))
                    false =>
                        return Err(NetError("driver.network.serve_stream failed (status " + (status as String) + ")"))

# Sanctioned escape hatch for a caller that already legitimately obtained
# a listener's raw Int handle (e.g. by unwrapping `listen()`'s own
# `Ok(TcpListener)` once and storing just the handle in a module-level
# static — cluster.observability's own `stream server` does exactly this,
# since a stream's declared "params" are its element-type annotation, not
# real call args, so it has no other way to carry a live TcpListener
# value into its body). `private construct` blocks bare `TcpListener(...)`
# from other modules; this function is the deliberate, explicit way back
# in — unlike a raw constructor call, it can't be used to fabricate a
# handle from nothing, only to re-wrap one the caller already has.
public fn wrap_listener_handle(handle: Int) -> TcpListener
    return TcpListener(handle)

# Same escape hatch, for TcpConnection — the mandatory counterpart to
# `serve()`'s Stream(Int): the reactor can only push a raw fd/handle (an
# 8-byte i64) into that stream from C, never a full TcpConnection
# instance, so a `serve()` handler (necessarily written in some OTHER
# module) needs this to turn what it reads off the stream back into a
# proper TcpConnection before calling `.with()`/`.as_stream()` on it.
public fn wrap_connection_handle(handle: Int) -> TcpConnection
    return TcpConnection(handle)

public fn connect(host: String, port: Int) -> Result(TcpConnection)
    Int: h = 0
    Int: status = leo_network_driver_connect(host, port, &h)
    match status == 0
        true =>
            return Ok(TcpConnection(h))
        false =>
            match status == 1
                true =>
                    match Tcp.leo_tcp_connect(host, port, &h)
                        true =>
                            return Ok(TcpConnection(h))
                        false =>
                            return Err(NetError("cannot connect to '" + host + "'"))
                false =>
                    return Err(NetError("driver.network connect failed (status " + (status as String) + ")"))

# connect, giving up after timeout_ms: Err(NetError("timed out: ...")) when
# the connection isn't established in time — an unreachable host fails at
# the deadline instead of after the kernel's ~2 min of SYN retries. Resolving
# the name counts against it too. Through driver.network.connect_timeout when the
# loaded driver has it, else directly (the same fallback connect() has).
public fn connect_timeout(host: String, port: Int, timeout_ms: Int) -> Result(TcpConnection)
    Int: h = 0
    Int: status = leo_network_driver_connect_timeout(host, port, timeout_ms, &h)
    match status == 1
        true =>
            status = Tcp.leo_tcp_connect_timeout(host, port, timeout_ms, &h)
        false =>
            match status == 5
                true =>
                    status = 2
                false => ()
    match status == 0
        true => return Ok(TcpConnection(h))
        false =>
            match status == 2
                true => return Err(NetError("timed out: no connection to '" + host + ":" + (port as String) + "' within " + (timeout_ms as String) + " ms"))
                false => return Err(NetError("cannot connect to '" + host + "'"))

public fn listen(port: Int) -> Result(TcpListener)
    Int: h = 0
    Int: status = leo_network_driver_listen(port, &h)
    match status == 0
        true =>
            return Ok(TcpListener(h))
        false =>
            match status == 1
                true =>
                    match Tcp.leo_tcp_listen(port, &h)
                        true =>
                            return Ok(TcpListener(h))
                        false =>
                            return Err(NetError("cannot listen on port"))
                false =>
                    return Err(NetError("driver.network listen failed (status " + (status as String) + ")"))
