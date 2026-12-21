# sdk_tcp_chat_test.leo — a small real TCP chat server, built specifically
# to prove `future fn`/`Promise(T)`/`.await()` (docs/leonardo-spec.md's
# "Deferred execution") solves the exact problem that motivated it: an
# accept loop dispatching each connection to a plain handler function
# serializes connections (every call blocks its caller, regardless of
# modifier — see docs/status.md's Phase D writeup). Here the accept loop
# dispatches each connection to a `future fn`, so accepting client N+1
# never waits for client N's handler to finish.
#
# Protocol (deliberately minimal — this is a concurrency proof, not a
# chat protocol design): each message is length-prefixed (4-byte
# big-endian length + UTF-8 body, `core.binary`/`core.bytes`), since
# `TcpConnection.recv_bytes(n)` is a single `recv()` call that can return
# short (runtime/tcp_ops.c) — `recv_exact` loops to fill the requested
# size, the same idiom `net.http.leo`'s `recv_all_tcp` already uses for
# read-until-close. Each of three "poster" clients sends one line and gets
# it echoed straight back; a fourth "checker" client, connecting only once
# the first three are done, gets back the combined log — proving it can
# see everything the three earlier, genuinely-concurrent clients posted.
#
# The shared log is three independent `global String` slots
# (docs/driver-model.md), one per poster — not a `static` one:
# `static`/plain module vars compile to an ordinary LLVM global with no
# synchronization at all (confirmed by reading collect_module_vars/
# gen_field_access — no lock, no driver hop), unsafe to mutate from
# multiple future fn worker threads at once. `global` vars route every
# read/write through the active driver's `driver_kv.c`, which IS
# mutex-protected (see runtime/driver_kv.c's g_driver_kv_lock) — the only
# shared-mutable-state primitive in this language that's actually safe
# across concurrent future fn calls today, but ONLY per individual read
# or write: a Leonardo statement like `g_log = g_log + x` is a
# read-then-write PAIR of separately-locked driver round trips, not one
# atomic operation. A prior version of this test had all three posters
# accumulate into ONE shared `g_log` this way — genuinely racy (found via
# real, intermittent CI failures, not theoretical): two concurrent
# posters can both read the SAME pre-update value before either writes
# back, so the second write silently clobbers the first (last-writer-
# wins), losing a message. Sequencing a fourth, later "checker" client
# after all three posters' own `.await()`s complete does NOT fix this —
# it only orders the checker's read after the posters' writes, not the
# posters' writes against EACH OTHER, which is exactly where the race
# was. Three independent globals sidesteps it for real: each poster's
# handler does a bare, unconditional SET on a key nobody else ever
# touches (no read-modify-write at all, so there is nothing left to
# race), and the checker — sequenced strictly after all three posters'
# `.await()`s, same as before — reads all three once every writer is
# provably done.
module tests.sdk_tcp_chat_test

import net.tcp
import core.bytes
import core.binary
import core.strings
import core.testing

global String: g_log_alice = ""
global String: g_log_bob = ""
global String: g_log_carol = ""

const Int: PORT = 59123

fn send_msg(conn: TcpConnection, text: String) -> ()
    Array(Byte): payload = core.bytes.from_string(text)
    Array(Byte): header = core.binary.pack_u32(payload.len())
    conn.send_bytes(header)
    conn.send_bytes(payload)
    return ()

fn recv_exact(conn: TcpConnection, n: Int) -> Array(Byte)
    Array(Byte): result = []
    loop
        match result.len() >= n
            true => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(n - result.len())
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    return result

fn recv_msg(conn: TcpConnection) -> String
    Array(Byte): header = recv_exact(conn, 4)
    Int: len = core.binary.unpack_u32(header, 0)
    Array(Byte): body = recv_exact(conn, len)
    return core.bytes.to_string(body)

# Handles ONE poster connection: read a line, SET (never read-then-write)
# this poster's own dedicated slot, echo the line back, close. A bare set
# on a key nobody else ever writes has nothing to race against — see this
# module's own header comment. `future fn` — the accept loop below moves
# on to the next `.accept()` immediately after dispatch, instead of
# blocking here until this client is done.
future fn handle_poster(conn: TcpConnection, slot: Int) -> ()
    String: line = recv_msg(conn)
    match slot
        0 =>
            g_log_alice = line
        1 =>
            g_log_bob = line
        2 =>
            g_log_carol = line
        _ => ()
    send_msg(conn, line)
    conn.close()
    return ()

# Handles the fourth, sequenced-after "checker" connection: reads all
# three posters' slots (safe here — dispatched only after all three
# posters' `.await()`s have already returned, see run() below) and
# echoes the combined log back, proving a later reader sees every
# earlier, genuinely-concurrent poster's write.
future fn handle_checker(conn: TcpConnection) -> ()
    String: line = recv_msg(conn)
    String: combined = g_log_alice + "\n" + g_log_bob + "\n" + g_log_carol + "\n" + line
    send_msg(conn, combined)
    conn.close()
    return ()

# Accepts exactly `n` connections then returns — a fixed count instead of
# an unbounded loop so this test has a clean, deterministic end without
# needing to force-close the listener out from under a blocking accept().
# The three posters race each other to connect (that's the concurrency
# being proven), so which of alice/bob/carol lands on accept index 0 vs 1
# vs 2 isn't fixed — but each index IS unique (accept()'s own strictly
# sequential loop guarantees that), so whichever poster gets index i
# writes to slot i and nothing else ever touches that slot: no collision
# regardless of arrival order. The checker is always index 3: run() below
# only issues its connect() after all three posters' own `.await()`s have
# already returned, so it can only ever be accepted after them.
future fn accept_loop(listener: TcpListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                match i == 3
                    true =>
                        Promise(()): checked = handle_checker(conn)
                    false =>
                        Promise(()): posted = handle_poster(conn, i)
            Err(_) => ()
        i = i + 1
    return ()

future fn run_client(port: Int, message: String) -> String
    match net.tcp.connect("127.0.0.1", port)
        Ok(conn) =>
            send_msg(conn, message)
            String: resp = recv_msg(conn)
            conn.close()
            return resp
        Err(e: NetError) => return "CONNECT_FAILED: " + e.message

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener) =>
            # 4 connections total: 3 concurrent chat posts + 1 sequenced
            # checker below.
            Promise(()): server = accept_loop(listener, 4)

            # ── The actual proof: three clients dispatched CONCURRENTLY —
            # all three Promises are created before any is awaited, so all
            # three connections are in flight (and their handlers running
            # on the worker pool) at once. If future fn regressed back to
            # blocking semantics, this would take 3x as long and each
            # client's connection would only even reach accept() after the
            # previous one's handler fully finished. ──
            Promise(String): pa = run_client(PORT, "alice: hi everyone")
            Promise(String): pb = run_client(PORT, "bob: yo")
            Promise(String): pc = run_client(PORT, "carol: hey team")

            Result(String): ra = pa.await()
            Result(String): rb = pb.await()
            Result(String): rc = pc.await()

            match ra
                Ok(s: String) => t.assert_true("alice's connection completed", core.strings.contains(s, "alice: hi everyone"))
                Err(_) => t.assert_true("alice's connection did not error", false)
            match rb
                Ok(s: String) => t.assert_true("bob's connection completed", core.strings.contains(s, "bob: yo"))
                Err(_) => t.assert_true("bob's connection did not error", false)
            match rc
                Ok(s: String) => t.assert_true("carol's connection completed", core.strings.contains(s, "carol: hey team"))
                Err(_) => t.assert_true("carol's connection did not error", false)

            # ── Chat proof: a 4th, sequenced client sees the FULL shared
            # log — every prior message, posted from three genuinely
            # different connections/worker-thread invocations, is visible
            # here. This is what actually makes it a *chat*, not just
            # three independent echoes. ──
            Result(String): rd = run_client(PORT, "dave: checking the log").await()
            match rd
                Ok(s: String) =>
                    t.assert_true("shared log contains alice's message", core.strings.contains(s, "alice: hi everyone"))
                    t.assert_true("shared log contains bob's message", core.strings.contains(s, "bob: yo"))
                    t.assert_true("shared log contains carol's message", core.strings.contains(s, "carol: hey team"))
                    t.assert_true("shared log contains dave's own message", core.strings.contains(s, "dave: checking the log"))
                Err(_) => t.assert_true("dave's connection did not error", false)

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("TCP chat over future fn (real accept loop, real sockets)")
    return t.failed
