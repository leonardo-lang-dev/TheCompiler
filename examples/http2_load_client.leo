# examples/http2_load_client.leo — HTTP/2 (h2c) load-test client, run as
# its own OS process against examples/http2_load_server.leo (see that
# file's header comment for why "different process on this host" plays
# the role of "different node" here).
#
# This is a THIRD, independently-written minimal HTTP/2 client (the first
# two are net.http2's own server-side decode path and
# tests/sdk_http2_test.leo's per-request client) — built directly on
# net.hpack/net.http2_frame, but unlike sdk_http2_test.leo's h2c_request
# (one connection per request), this one holds a SINGLE TCP connection
# open per worker and sends many sequential requests over it on
# increasing odd client-initiated stream IDs (1, 3, 5, ... — RFC 9113
# §5.1.1), matching how a real HTTP/2 client actually behaves and
# exercising net.http2's per-connection HPACK dynamic-table reuse across
# multiple header blocks (a single DynamicTable declared once per
# connection, same pattern net.http2.leo's own handle_connection uses).
#
# Requests are sent strictly sequentially — wait for the full response
# before sending the next — deliberately matching the server's own
# documented scope limitation (net.http2.leo: "RESPONSES are not
# interleaved on the wire"); this load test measures connection-ceiling
# and per-connection request throughput, not concurrent-stream
# multiplexing (which the server doesn't support responding to
# concurrently yet regardless of what the client sends).
#
# Ramps concurrent connections in batches (same batch/threshold/stall/
# hold structure as ws_load_client.leo — see that file's header comment
# for the full rationale, including the fd-limit caveat and the
# stall-detection safeguard for a saturated dispatch pipeline), then
# holds at the ceiling with each connection issuing a request every
# KEEPALIVE_INTERVAL_MS, and reports final counts including total
# successful request/response round trips (the throughput number, not
# just the connection-count ceiling number).
#
# Run it (after examples/http2_load_server.leo is already running):
#   leonardo-c run examples/http2_load_client.leo
module examples.http2_load_client

import net.tcp
import net.http2_frame
import net.hpack
import net.http
import core.bytes
import io.console
import os.time

const String: HOST = "127.0.0.1"
const Int:    PORT = 8096

const Int: BATCH_SIZE            = 50
const Int: BATCH_DELAY_MS        = 300
const Int: MAX_TARGET            = 6000
const Int: FAILURE_THRESHOLD_PCT = 20
const Int: HOLD_DURATION_MS      = 10000
const Int: KEEPALIVE_INTERVAL_MS = 4000

type H2LoadError(message: String)
type H2ClientResponse(status: Int, body: Array(Byte))
type ClientReadFrame(frame_type: Int, flags: Int, stream_id: Int, payload: Array(Byte))

global Int:  g_attempted            = 0
global Int:  g_connected            = 0
global Int:  g_failed_connect       = 0
global Int:  g_failed_after_connect = 0
global Int:  g_active               = 0
global Int:  g_total_requests       = 0
global Bool: g_stop                 = false

# ── Minimal persistent-connection HTTP/2 client ───────────────────────────

fn recv_exact_client(conn: TcpConnection, n: Int) -> Array(Byte)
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

fn read_frame_from_conn(conn: TcpConnection) -> Result(ClientReadFrame)
    Array(Byte): header_bytes = recv_exact_client(conn, 9)
    match header_bytes.len() != 9
        true => return Err(H2LoadError("connection closed reading frame header"))
        false => ()
    match net.http2_frame.unpack_frame_header(header_bytes, 0)
        Err(e: Http2Error) => return Err(H2LoadError(e.message))
        Ok(dh: DecodedFrameHeader) =>
            Array(Byte): payload = recv_exact_client(conn, dh.header.length)
            match payload.len() != dh.header.length
                true => return Err(H2LoadError("connection closed mid-frame"))
                false => ()
            return Ok(ClientReadFrame(dh.header.frame_type, dh.header.flags, dh.header.stream_id, payload))

fn h2_handshake(conn: TcpConnection) -> ()
    Array(Byte): preface = core.bytes.from_string("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
    conn.send_bytes(preface)
    Array(Byte): empty_settings = []
    conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, 0, 0, empty_settings))
    return ()

fn h2_send_request(conn: TcpConnection, stream_id: Int, method: String, path: String, body: Array(Byte), enc_dyn: DynamicTable) -> ()
    Array(HttpHeader): req_headers = [HttpHeader(":method", method), HttpHeader(":scheme", "http"), HttpHeader(":authority", HOST + ":" + (PORT as String)), HttpHeader(":path", path)]
    Array(Byte): header_block = net.hpack.encode_header_block(req_headers, enc_dyn)
    Bool: has_body = body.len() > 0
    Int: hflags = net.http2_frame.FLAG_END_HEADERS
    match has_body
        false =>
            hflags = hflags | net.http2_frame.FLAG_END_STREAM
        true => ()
    conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, hflags, stream_id, header_block))
    match has_body
        true => conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_DATA, net.http2_frame.FLAG_END_STREAM, stream_id, body))
        false => ()
    return ()

# Reads frames off `conn` until the response for `stream_id` is fully
# received (END_STREAM seen). Also ACKs any non-ACK SETTINGS it sees
# along the way (the server's own initial SETTINGS, or any later one) —
# necessary because with one shared connection across many requests,
# that exchange can happen at any point, not just at handshake time.
fn h2_read_response(conn: TcpConnection, dyn: DynamicTable, stream_id: Int) -> Result(H2ClientResponse)
    Array(Byte): header_block_acc = []
    Array(Byte): resp_body = []
    Int: resp_status = 0
    Bool: resp_done = false
    loop
        match resp_done
            true => break
            false => ()
        match read_frame_from_conn(conn)
            Err(e: H2LoadError) => return Err(e)
            Ok(rf: ClientReadFrame) =>
                match rf.frame_type
                    4 =>
                        match (rf.flags & net.http2_frame.FLAG_ACK) == net.http2_frame.FLAG_ACK
                            true => ()
                            false =>
                                Array(Byte): ack = []
                                conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, net.http2_frame.FLAG_ACK, 0, ack))
                    1 =>
                        match rf.stream_id == stream_id
                            true =>
                                match net.http2_frame.parse_headers_payload(rf.payload, rf.flags)
                                    Err(e2: Http2Error) => return Err(H2LoadError(e2.message))
                                    Ok(fragment: Array(Byte)) =>
                                        header_block_acc = header_block_acc.concat(fragment)
                                        Bool: end_headers = (rf.flags & net.http2_frame.FLAG_END_HEADERS) == net.http2_frame.FLAG_END_HEADERS
                                        match end_headers
                                            true =>
                                                match net.hpack.decode_header_block(header_block_acc, dyn)
                                                    Err(e3: HpackError) => return Err(H2LoadError(e3.message))
                                                    Ok(decoded: Array(HttpHeader)) =>
                                                        Int: di = 0
                                                        loop
                                                            match di >= decoded.len()
                                                                true => break
                                                                false => ()
                                                            HttpHeader: dh2 = decoded.get(di)
                                                            match dh2.name == ":status"
                                                                true =>
                                                                    match dh2.value as Int
                                                                        Ok(sv: Int) =>
                                                                            resp_status = sv
                                                                        Err(_) => ()
                                                                false => ()
                                                            di = di + 1
                                                        Bool: end_stream = (rf.flags & net.http2_frame.FLAG_END_STREAM) == net.http2_frame.FLAG_END_STREAM
                                                        match end_stream
                                                            true =>
                                                                resp_done = true
                                                            false => ()
                                            false => ()
                            false => ()
                    9 =>
                        match rf.stream_id == stream_id
                            true =>
                                header_block_acc = header_block_acc.concat(rf.payload)
                                Bool: end_headers2 = (rf.flags & net.http2_frame.FLAG_END_HEADERS) == net.http2_frame.FLAG_END_HEADERS
                                match end_headers2
                                    true =>
                                        match net.hpack.decode_header_block(header_block_acc, dyn)
                                            Err(e4: HpackError) => return Err(H2LoadError(e4.message))
                                            Ok(decoded2: Array(HttpHeader)) =>
                                                Int: di2 = 0
                                                loop
                                                    match di2 >= decoded2.len()
                                                        true => break
                                                        false => ()
                                                    HttpHeader: dh3 = decoded2.get(di2)
                                                    match dh3.name == ":status"
                                                        true =>
                                                            match dh3.value as Int
                                                                Ok(sv2: Int) =>
                                                                    resp_status = sv2
                                                                Err(_) => ()
                                                        false => ()
                                                    di2 = di2 + 1
                                    false => ()
                            false => ()
                    0 =>
                        match rf.stream_id == stream_id
                            true =>
                                match net.http2_frame.parse_data_payload(rf.payload, rf.flags)
                                    Err(e5: Http2Error) => return Err(H2LoadError(e5.message))
                                    Ok(chunk: Array(Byte)) =>
                                        resp_body = resp_body.concat(chunk)
                                        Bool: end_stream2 = (rf.flags & net.http2_frame.FLAG_END_STREAM) == net.http2_frame.FLAG_END_STREAM
                                        match end_stream2
                                            true =>
                                                resp_done = true
                                            false => ()
                            false => ()
                    8 =>
                        # WINDOW_UPDATE from the server — this load client
                        # never sends a request body large enough to be
                        # flow-controlled, so there is nothing to act on;
                        # reading and discarding it is enough to keep the
                        # frame stream in sync.
                        ()
                    _ => ()
    return Ok(H2ClientResponse(resp_status, resp_body))

# ── Load-ramp worker ───────────────────────────────────────────────────────

future fn conn_worker(id: Int) -> ()
    g_attempted = g_attempted + 1
    match net.tcp.connect(HOST, PORT)
        Err(e: NetError) =>
            g_failed_connect = g_failed_connect + 1
            return ()
        Ok(conn: TcpConnection) =>
            h2_handshake(conn)
            DynamicTable: dyn = net.hpack.new_dynamic_table(4096)
            DynamicTable: enc_dyn = net.hpack.new_dynamic_table(4096)
            Array(Byte): no_body = []
            Int: stream_id = 1

            h2_send_request(conn, stream_id, "GET", "/", no_body, enc_dyn)
            match h2_read_response(conn, dyn, stream_id)
                Err(e2: H2LoadError) =>
                    g_failed_after_connect = g_failed_after_connect + 1
                    conn.close()
                    return ()
                Ok(r: H2ClientResponse) =>
                    match r.status == 200
                        false =>
                            g_failed_after_connect = g_failed_after_connect + 1
                            conn.close()
                            return ()
                        true =>
                            g_total_requests = g_total_requests + 1

            g_connected = g_connected + 1
            g_active = g_active + 1
            stream_id = stream_id + 2

            Bool: alive = true
            loop
                match g_stop or (alive == false)
                    true => break
                    false => ()
                os.time.sleep_millis(KEEPALIVE_INTERVAL_MS)
                match g_stop
                    true => break
                    false =>
                        h2_send_request(conn, stream_id, "GET", "/", no_body, enc_dyn)
                        match h2_read_response(conn, dyn, stream_id)
                            Err(_) =>
                                alive = false
                            Ok(r2: H2ClientResponse) =>
                                match r2.status == 200
                                    true =>
                                        g_total_requests = g_total_requests + 1
                                        stream_id = stream_id + 2
                                    false =>
                                        alive = false

            conn.close()
            g_active = g_active - 1
    return ()

sync fn print_batch_report(batch_num: Int, batch_attempted: Int, batch_failed: Int) -> Int
    Int: failure_pct = 0
    match batch_attempted > 0
        true =>
            failure_pct = (batch_failed * 100) / batch_attempted
        false => ()
    io.console.println("[client] batch " + (batch_num as String) + ": attempted=" + (g_attempted as String) + " connected=" + (g_connected as String) + " active=" + (g_active as String) + " failed_connect=" + (g_failed_connect as String) + " failed_after=" + (g_failed_after_connect as String) + " requests=" + (g_total_requests as String) + " batch_failure_pct=" + (failure_pct as String) + "%")
    return failure_pct

public fn run() -> Int
    io.console.println("http2 load client -> http://" + HOST + ":" + (PORT as String) + "/")
    io.console.println("ramping in batches of " + (BATCH_SIZE as String) + ", stopping if a batch's failure rate exceeds " + (FAILURE_THRESHOLD_PCT as String) + "%, target ceiling " + (MAX_TARGET as String))

    Int: batch_num = 0
    Int: stall_rounds = 0
    Bool: keep_ramping = true
    loop
        match keep_ramping
            false => break
            true => ()
        match g_attempted >= MAX_TARGET
            true =>
                io.console.println("[client] reached MAX_TARGET without hitting the failure threshold")
                keep_ramping = false
            false =>
                Int: before_attempted = g_attempted
                Int: before_failed = g_failed_connect + g_failed_after_connect
                Int: k = 0
                loop
                    match k >= BATCH_SIZE
                        true => break
                        false =>
                            Promise(()): w = conn_worker(before_attempted + k)
                            k = k + 1
                os.time.sleep_millis(BATCH_DELAY_MS)
                Int: batch_attempted = g_attempted - before_attempted
                Int: batch_failed = (g_failed_connect + g_failed_after_connect) - before_failed
                batch_num = batch_num + 1
                Int: failure_pct = print_batch_report(batch_num, batch_attempted, batch_failed)
                match failure_pct > FAILURE_THRESHOLD_PCT
                    true =>
                        io.console.println("[client] failure threshold exceeded -- stopping ramp (peak active so far: " + (g_active as String) + ")")
                        keep_ramping = false
                    false => ()
                match batch_attempted == 0
                    true =>
                        stall_rounds = stall_rounds + 1
                    false =>
                        stall_rounds = 0
                match stall_rounds >= 3
                    true =>
                        io.console.println("[client] no new connections attempted for 3 consecutive rounds -- dispatch pipeline saturated, stopping ramp (active: " + (g_active as String) + ")")
                        keep_ramping = false
                    false => ()

    io.console.println("[client] ramp phase done. Holding for " + (HOLD_DURATION_MS as String) + "ms at active=" + (g_active as String) + "...")
    os.time.sleep_millis(HOLD_DURATION_MS)

    io.console.println("[client] FINAL: attempted=" + (g_attempted as String) + " connected=" + (g_connected as String) + " still_active=" + (g_active as String) + " failed_connect=" + (g_failed_connect as String) + " failed_after_connect=" + (g_failed_after_connect as String) + " total_requests=" + (g_total_requests as String))

    g_stop = true
    io.console.println("[client] signaled stop, waiting for workers to close cleanly...")
    os.time.sleep_millis(3000)
    io.console.println("[client] done.")
    return 0
