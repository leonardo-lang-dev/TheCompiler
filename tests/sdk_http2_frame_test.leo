# sdk_http2_frame_test.leo — end-to-end coverage for net.http2_frame
# (RFC 9113 binary framing).
#
# Every fixture hex string is byte-for-byte output from
# golang.org/x/net/http2's real Framer (fetched via `go get` — same
# cross-validation discipline as tests/sdk_hpack_test.leo), run locally
# and manually decoded against RFC 9113's own frame diagrams before
# being pasted in here, so a layout mistake in this module shows up as
# a mismatch against an independent, authoritative implementation.
module tests.sdk_http2_frame_test

import net.http2_frame
import crypto.encoding
import core.bytes
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── SETTINGS: 2 entries (MAX_CONCURRENT_STREAMS=100, INITIAL_WINDOW_SIZE=65535) ──
    Array(Setting): settings = [Setting(net.http2_frame.SETTINGS_MAX_CONCURRENT_STREAMS, 100), Setting(net.http2_frame.SETTINGS_INITIAL_WINDOW_SIZE, 65535)]
    Array(Byte): settings_payload = net.http2_frame.pack_settings_payload(settings)
    Array(Byte): settings_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, 0, 0, settings_payload)
    t.assert_eq_string("SETTINGS frame matches Go Framer", crypto.encoding.to_hex(settings_frame), "00000c04000000000000030000006400040000ffff")

    match net.http2_frame.decode_settings_payload(settings_payload)
        Err(e: Http2Error) => t.assert_true("decode SETTINGS: " + e.message, false)
        Ok(decoded_settings: Array(Setting)) =>
            t.assert_eq_int("SETTINGS: 2 entries decoded", decoded_settings.len(), 2)
            match decoded_settings.len() == 2
                true =>
                    t.assert_eq_int("SETTINGS[0].id", decoded_settings.get(0).id, net.http2_frame.SETTINGS_MAX_CONCURRENT_STREAMS)
                    t.assert_eq_int("SETTINGS[0].value", decoded_settings.get(0).value, 100)
                    t.assert_eq_int("SETTINGS[1].id", decoded_settings.get(1).id, net.http2_frame.SETTINGS_INITIAL_WINDOW_SIZE)
                    t.assert_eq_int("SETTINGS[1].value", decoded_settings.get(1).value, 65535)
                false => ()

    # ── SETTINGS ACK: empty payload, ACK flag ────────────────────────────
    Array(Byte): settings_ack = net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, net.http2_frame.FLAG_ACK, 0, [])
    t.assert_eq_string("SETTINGS ACK matches Go Framer", crypto.encoding.to_hex(settings_ack), "000000040100000000")

    # ── WINDOW_UPDATE: stream 0, increment 65535 ─────────────────────────
    Array(Byte): wu_payload = net.http2_frame.pack_window_update_payload(65535)
    Array(Byte): wu_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_WINDOW_UPDATE, 0, 0, wu_payload)
    t.assert_eq_string("WINDOW_UPDATE matches Go Framer", crypto.encoding.to_hex(wu_frame), "0000040800000000000000ffff")
    match net.http2_frame.decode_window_update_payload(wu_payload)
        Err(e: Http2Error) => t.assert_true("decode WINDOW_UPDATE: " + e.message, false)
        Ok(inc: Int) => t.assert_eq_int("WINDOW_UPDATE increment decoded", inc, 65535)

    # WINDOW_UPDATE with the reserved top bit set on the increment word —
    # must be masked off, not treated as a huge/negative value.
    Array(Byte): wu_reserved = crypto.encoding.from_hex("ffff0000")
    match net.http2_frame.decode_window_update_payload(wu_reserved)
        Err(e: Http2Error) => t.assert_true("decode WINDOW_UPDATE reserved-bit: " + e.message, false)
        Ok(inc2: Int) => t.assert_eq_int("WINDOW_UPDATE reserved bit masked off", inc2, 2147418112)

    # ── RST_STREAM: stream 1, error code 8 (CANCEL) ──────────────────────
    Array(Byte): rst_payload = net.http2_frame.pack_rst_stream_payload(8)
    Array(Byte): rst_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_RST_STREAM, 0, 1, rst_payload)
    t.assert_eq_string("RST_STREAM matches Go Framer", crypto.encoding.to_hex(rst_frame), "00000403000000000100000008")
    match net.http2_frame.decode_rst_stream_payload(rst_payload)
        Err(e: Http2Error) => t.assert_true("decode RST_STREAM: " + e.message, false)
        Ok(code: Int) => t.assert_eq_int("RST_STREAM error code decoded", code, 8)

    # ── GOAWAY: last_stream_id=3, error=0, debug="bye" ───────────────────
    GoAway: ga = GoAway(3, 0, core.bytes.from_string("bye"))
    Array(Byte): ga_payload = net.http2_frame.pack_goaway_payload(ga)
    Array(Byte): ga_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_GOAWAY, 0, 0, ga_payload)
    t.assert_eq_string("GOAWAY matches Go Framer", crypto.encoding.to_hex(ga_frame), "00000b0700000000000000000300000000627965")
    match net.http2_frame.decode_goaway_payload(ga_payload)
        Err(e: Http2Error) => t.assert_true("decode GOAWAY: " + e.message, false)
        Ok(decoded_ga: GoAway) =>
            t.assert_eq_int("GOAWAY last_stream_id decoded", decoded_ga.last_stream_id, 3)
            t.assert_eq_int("GOAWAY error_code decoded", decoded_ga.error_code, 0)
            t.assert_eq_string("GOAWAY debug_data decoded", core.bytes.to_string(decoded_ga.debug_data), "bye")

    # ── PING: 8 opaque bytes, echoed as-is ───────────────────────────────
    Array(Byte): ping_payload = core.bytes.from_string("ABCDEFGH")
    Array(Byte): ping_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_PING, 0, 0, ping_payload)
    t.assert_eq_string("PING matches Go Framer", crypto.encoding.to_hex(ping_frame), "0000080600000000004142434445464748")
    match net.http2_frame.validate_ping_payload(ping_payload)
        Err(e: Http2Error) => t.assert_true("validate PING: " + e.message, false)
        Ok(p: Array(Byte)) => t.assert_eq_string("PING payload round trip", core.bytes.to_string(p), "ABCDEFGH")
    match net.http2_frame.validate_ping_payload(core.bytes.from_string("short"))
        Err(_) => t.assert_true("PING wrong length rejected", true)
        Ok(_) => t.assert_true("PING wrong length should have been rejected", false)

    # ── DATA: stream 1, END_STREAM, payload "hello" ──────────────────────
    Array(Byte): data_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_DATA, net.http2_frame.FLAG_END_STREAM, 1, core.bytes.from_string("hello"))
    t.assert_eq_string("DATA matches Go Framer", crypto.encoding.to_hex(data_frame), "00000500010000000168656c6c6f")

    # ── HEADERS: stream 1, END_STREAM+END_HEADERS, fake HPACK bytes ──────
    Array(Byte): headers_frame = net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, net.http2_frame.FLAG_END_STREAM | net.http2_frame.FLAG_END_HEADERS, 1, crypto.encoding.from_hex("8286"))
    t.assert_eq_string("HEADERS matches Go Framer", crypto.encoding.to_hex(headers_frame), "0000020105000000018286")

    # ── Frame header unpack: reserved bit on stream_id masked off ────────
    Array(Byte): reserved_header = crypto.encoding.from_hex("000000" + "01" + "00" + "80000001")
    match net.http2_frame.unpack_frame_header(reserved_header, 0)
        Err(e: Http2Error) => t.assert_true("unpack reserved-bit header: " + e.message, false)
        Ok(dh: DecodedFrameHeader) =>
            t.assert_eq_int("frame header stream_id reserved bit masked off", dh.header.stream_id, 1)
            t.assert_eq_int("frame header next_offset", dh.next_offset, 9)

    # ── Frame header unpack: truncated input never crashes ───────────────
    match net.http2_frame.unpack_frame_header(crypto.encoding.from_hex("0000"), 0)
        Err(_) => t.assert_true("truncated frame header rejected", true)
        Ok(_) => t.assert_true("truncated frame header should have been rejected", false)

    # ── DATA padding (RFC 9113 §6.1): PADDED flag, pad_len=2, "hi" + 2 pad bytes ──
    Array(Byte): padded_data = [2 as Byte, 104 as Byte, 105 as Byte, 0 as Byte, 0 as Byte]
    match net.http2_frame.parse_data_payload(padded_data, net.http2_frame.FLAG_PADDED)
        Err(e: Http2Error) => t.assert_true("parse padded DATA: " + e.message, false)
        Ok(unpadded: Array(Byte)) => t.assert_eq_string("padded DATA strips correctly", core.bytes.to_string(unpadded), "hi")

    # Padding length exceeding the payload must be rejected, not crash.
    Array(Byte): bad_padded = [10 as Byte, 104 as Byte]
    match net.http2_frame.parse_data_payload(bad_padded, net.http2_frame.FLAG_PADDED)
        Err(_) => t.assert_true("oversized padding length rejected", true)
        Ok(_) => t.assert_true("oversized padding length should have been rejected", false)

    # ── HEADERS with PRIORITY flag: 5-byte stream-dep+weight prefix skipped ──
    Array(Byte): priority_headers = [0 as Byte, 0 as Byte, 0 as Byte, 16 as Byte, 15 as Byte, 130 as Byte, 134 as Byte]
    match net.http2_frame.parse_headers_payload(priority_headers, net.http2_frame.FLAG_PRIORITY)
        Err(e: Http2Error) => t.assert_true("parse HEADERS with priority: " + e.message, false)
        Ok(fragment: Array(Byte)) => t.assert_eq_string("priority prefix stripped", crypto.encoding.to_hex(fragment), "8286")

    # ── PADDED + PRIORITY combined ────────────────────────────────────────
    Array(Byte): both_flags = [1 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 16 as Byte, 15 as Byte, 130 as Byte, 134 as Byte, 0 as Byte]
    match net.http2_frame.parse_headers_payload(both_flags, net.http2_frame.FLAG_PADDED | net.http2_frame.FLAG_PRIORITY)
        Err(e: Http2Error) => t.assert_true("parse HEADERS with padding+priority: " + e.message, false)
        Ok(fragment2: Array(Byte)) => t.assert_eq_string("padding+priority both stripped", crypto.encoding.to_hex(fragment2), "8286")

    t.print_summary("net.http2_frame (RFC 9113 binary framing — cross-validated against golang.org/x/net/http2)")
    return t.failed
