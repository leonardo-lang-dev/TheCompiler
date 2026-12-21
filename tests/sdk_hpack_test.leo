# sdk_hpack_test.leo — end-to-end coverage for net.hpack (RFC 7541).
#
# Every fixture byte string below was produced by (or independently
# cross-decoded against) golang.org/x/net/http2/hpack — the real, widely-
# deployed Go HPACK implementation, run locally (`go get`/`go run`
# against the actual module, not the vendored copy net.hpack's own
# Huffman/static tables were generated from) — not transcribed from the
# RFC text or recalled from memory, so a subtle bit-level error in this
# module's Huffman/static tables would show up here as a real mismatch
# against an independent, authoritative implementation rather than
# passing by construction.
module tests.sdk_hpack_test

import net.hpack
import net.http
import crypto.encoding
import core.bytes
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Huffman encode: byte-for-byte against golang.org/x/net/http2/hpack.AppendHuffmanString ──
    t.assert_eq_string("huffman(www.example.com)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string("www.example.com"))), "f1e3c2e5f23a6ba0ab90f4ff")
    t.assert_eq_string("huffman(custom-value)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string("custom-value"))), "25a849e95bb8e8b4bf")
    t.assert_eq_string("huffman(no-cache)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string("no-cache"))), "a8eb10649cbf")
    t.assert_eq_string("huffman(/sample/path)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string("/sample/path"))), "6103a6ba0ac5634cff")
    t.assert_eq_string("huffman(empty)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string(""))), "")
    t.assert_eq_string("huffman(a)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string("a"))), "1f")
    t.assert_eq_string("huffman(Hello, HTTP/2 world!)", crypto.encoding.to_hex(net.hpack.huffman_encode(core.bytes.from_string("Hello, HTTP/2 world!"))), "c65a283fd298f7efd6c094f07b2893f8")

    # ── Huffman decode: round trip our own encoder's output ─────────────
    check_huffman_roundtrip(t, "www.example.com")
    check_huffman_roundtrip(t, "custom-value")
    check_huffman_roundtrip(t, "")
    check_huffman_roundtrip(t, "a")
    check_huffman_roundtrip(t, "The quick brown fox jumps over the lazy dog. 1234567890!@#$%^&*()")

    # ── Huffman decode: the real Go library's own encoded bytes (not
    # ours) — proves our DECODE table independently, not just that our
    # encode/decode are self-consistent with each other. ─────────────────
    match net.hpack.huffman_decode(crypto.encoding.from_hex("f1e3c2e5f23a6ba0ab90f4ff"))
        Err(e: HpackError) => t.assert_true("decode Go's www.example.com: " + e.message, false)
        Ok(b: Array(Byte)) => t.assert_eq_string("decode Go's www.example.com", core.bytes.to_string(b), "www.example.com")

    match net.hpack.huffman_decode(crypto.encoding.from_hex("c65a283fd298f7efd6c094f07b2893f8"))
        Err(e: HpackError) => t.assert_true("decode Go's Hello HTTP/2: " + e.message, false)
        Ok(b2: Array(Byte)) => t.assert_eq_string("decode Go's Hello HTTP/2", core.bytes.to_string(b2), "Hello, HTTP/2 world!")

    # ── Huffman decode: malformed input never crashes, always Err ───────
    match net.hpack.huffman_decode(crypto.encoding.from_hex("00"))
        Err(_) => t.assert_true("malformed Huffman (0x00) rejected", true)
        Ok(_) => t.assert_true("malformed Huffman (0x00) should have been rejected", false)

    # ── Integer encode/decode (RFC 7541 §5.1), including the exact
    # values RFC 7541 Appendix C.1 uses as its own worked examples ──────
    check_int_roundtrip(t, 10, 5, 0)     # fits in prefix directly
    check_int_roundtrip(t, 1337, 5, 0)   # RFC 7541 C.1.2's own example
    check_int_roundtrip(t, 42, 8, 0)     # RFC 7541 C.1.3's own example
    check_int_roundtrip(t, 0, 7, 128)
    check_int_roundtrip(t, 126, 7, 128)
    check_int_roundtrip(t, 127, 7, 128)  # exactly at the prefix boundary
    check_int_roundtrip(t, 128, 7, 128)  # just past it, needs a continuation byte
    check_int_roundtrip(t, 1000000, 7, 0)

    # RFC 7541 Appendix C.1.2's own literal bytes: 1337 encoded with a
    # 5-bit prefix is 0x1f 0x9a 0x0a.
    t.assert_eq_string("encode_int(1337, 5, 0) matches RFC C.1.2", crypto.encoding.to_hex(net.hpack.encode_int(1337, 5, 0)), "1f9a0a")

    # ── String literal encode/decode (RFC 7541 §5.2) ─────────────────────
    check_string_roundtrip(t, "hello world", true)
    check_string_roundtrip(t, "hello world", false)
    check_string_roundtrip(t, "", true)
    check_string_roundtrip(t, "", false)

    # ── Static table (RFC 7541 Appendix A) spot checks ───────────────────
    match net.hpack.static_table_entry(1)
        Some(h: HttpHeader) => t.assert_eq_string("static[1] name", h.name, ":authority")
        None => t.assert_true("static[1] exists", false)
    match net.hpack.static_table_entry(8)
        Some(h2: HttpHeader) => t.assert_eq_bool("static[8] is :status 200", h2.name == ":status" and h2.value == "200", true)
        None => t.assert_true("static[8] exists", false)
    match net.hpack.static_table_entry(61)
        Some(h3: HttpHeader) => t.assert_eq_string("static[61] name", h3.name, "www-authenticate")
        None => t.assert_true("static[61] exists", false)
    match net.hpack.static_table_entry(0)
        Some(_) => t.assert_true("static[0] should not exist", false)
        None => t.assert_true("static[0] absent", true)
    match net.hpack.static_table_entry(62)
        Some(_) => t.assert_true("static[62] should not exist (dynamic-table-only index)", false)
        None => t.assert_true("static[62] absent", true)

    # ── decode_header_block: RFC 7541 Appendix C.4.1's own request,
    # produced fresh by the real Go library above (matches the RFC's own
    # published bytes byte-for-byte, independently confirmed). ──────────
    DynamicTable: dyn1 = net.hpack.new_dynamic_table(4096)
    match net.hpack.decode_header_block(crypto.encoding.from_hex("828684418cf1e3c2e5f23a6ba0ab90f4ff"), dyn1)
        Err(e: HpackError) => t.assert_true("decode C.4.1 fixture: " + e.message, false)
        Ok(hs: Array(HttpHeader)) =>
            t.assert_eq_int("C.4.1: 4 headers", hs.len(), 4)
            match hs.len() == 4
                true =>
                    t.assert_eq_bool("C.4.1[0]", hs.get(0).name == ":method" and hs.get(0).value == "GET", true)
                    t.assert_eq_bool("C.4.1[1]", hs.get(1).name == ":scheme" and hs.get(1).value == "http", true)
                    t.assert_eq_bool("C.4.1[2]", hs.get(2).name == ":path" and hs.get(2).value == "/", true)
                    t.assert_eq_bool("C.4.1[3]", hs.get(3).name == ":authority" and hs.get(3).value == "www.example.com", true)
                false => ()

    # ── decode_header_block: Never Indexed (§6.2.3) — Go's own encoder
    # output for a sensitive field, must decode the same as a plain
    # literal (this server has no further hop's cache to protect). ─────
    DynamicTable: dyn2 = net.hpack.new_dynamic_table(4096)
    match net.hpack.decode_header_block(crypto.encoding.from_hex("1f088941496152b24fd4b57f"), dyn2)
        Err(e: HpackError) => t.assert_true("decode never-indexed fixture: " + e.message, false)
        Ok(hs2: Array(HttpHeader)) =>
            t.assert_eq_int("never-indexed: 1 header", hs2.len(), 1)
            match hs2.len() == 1
                true => t.assert_eq_bool("never-indexed value", hs2.get(0).name == "authorization" and hs2.get(0).value == "secret-token", true)
                false => ()

    # ── decode_header_block: dynamic table growth — three fields, the
    # third a repeat of the first, Go's encoder referencing it back via
    # the dynamic table it had just grown (proves both incremental
    # indexing on decode AND correct dynamic-table indexing math). ─────
    DynamicTable: dyn3 = net.hpack.new_dynamic_table(4096)
    match net.hpack.decode_header_block(crypto.encoding.from_hex("4087f2b12d424f4ac3841d15ce3f4088f2b12d424f4ad1ff838ca91fbf"), dyn3)
        Err(e: HpackError) => t.assert_true("decode dyn-growth fixture: " + e.message, false)
        Ok(hs3: Array(HttpHeader)) =>
            t.assert_eq_int("dyn-growth: 3 headers", hs3.len(), 3)
            match hs3.len() == 3
                true =>
                    t.assert_eq_bool("dyn-growth[0]", hs3.get(0).name == "x-custom-a" and hs3.get(0).value == "alpha", true)
                    t.assert_eq_bool("dyn-growth[1]", hs3.get(1).name == "x-custom-b" and hs3.get(1).value == "beta", true)
                    t.assert_eq_bool("dyn-growth[2]", hs3.get(2).name == "x-custom-a" and hs3.get(2).value == "alpha", true)
                false => ()
            # Only 2 entries, not 3: Go's encoder recognized the third
            # header already matched an entry its OWN dynamic table
            # tracked from the first write, and emitted a plain Indexed
            # Header Field reference instead of re-inserting it — the
            # correct, compression-optimal HPACK behavior. Our decoder
            # correctly does NOT insert on an Indexed Header Field
            # (§6.1 never touches the dynamic table, only §6.2.1 does).
            t.assert_eq_int("dyn-growth: dynamic table has 2 entries (3rd header was an indexed reference, not a re-insertion)", dyn3.entries.len(), 2)

    # ── encode_header_block: :status 200 must be the single indexed
    # byte 0x88 (static table index 8) — matches Go's own encoder. A
    # static exact-name+value match always wins over the (here, freshly
    # empty) dynamic table, so this is unaffected by encode_header_block
    # now also indexing/mirroring what it sends. ────────────────────────
    DynamicTable: enc_status_dyn = net.hpack.new_dynamic_table(4096)
    t.assert_eq_string("encode :status 200 is indexed 0x88", crypto.encoding.to_hex(net.hpack.encode_header_block([HttpHeader(":status", "200")], enc_status_dyn)), "88")

    # ── encode_header_block -> decode_header_block round trip, our own
    # encoder feeding our own decoder (self-consistency across a mix of
    # exact static match / static name match / no match at all). ──────
    Array(HttpHeader): original = [HttpHeader(":status", "200"), HttpHeader("content-type", "text/html"), HttpHeader("x-request-id", "abc-123")]
    DynamicTable: enc_dyn = net.hpack.new_dynamic_table(4096)
    Array(Byte): encoded = net.hpack.encode_header_block(original, enc_dyn)
    DynamicTable: dyn4 = net.hpack.new_dynamic_table(4096)
    match net.hpack.decode_header_block(encoded, dyn4)
        Err(e: HpackError) => t.assert_true("round trip decode: " + e.message, false)
        Ok(hs4: Array(HttpHeader)) =>
            t.assert_eq_int("round trip: 3 headers", hs4.len(), 3)
            match hs4.len() == 3
                true =>
                    t.assert_eq_bool("round trip[0]", hs4.get(0).name == ":status" and hs4.get(0).value == "200", true)
                    t.assert_eq_bool("round trip[1]", hs4.get(1).name == "content-type" and hs4.get(1).value == "text/html", true)
                    t.assert_eq_bool("round trip[2]", hs4.get(2).name == "x-request-id" and hs4.get(2).value == "abc-123", true)
                false => ()

    # ── Tier 2 catalog item #9: encode_header_block must actually mirror
    # its own dynamic table across repeated calls (real compression, not
    # just always-literal-without-indexing correctness). Send the SAME
    # header set twice through the SAME encoder DynamicTable, exactly the
    # "many requests/responses on one connection repeat headers" shape
    # net.http2.handle_connection's own enc_dyn threading is for. ───────
    DynamicTable: rep_dyn = net.hpack.new_dynamic_table(4096)
    Array(HttpHeader): rep_headers = [HttpHeader("content-type", "application/json"), HttpHeader("x-custom-repeated", "same-value-every-time")]
    Array(Byte): rep_first = net.hpack.encode_header_block(rep_headers, rep_dyn)
    t.assert_eq_int("repeated-header encode: dynamic table grew by 2 after first block", rep_dyn.entries.len(), 2)
    Array(Byte): rep_second = net.hpack.encode_header_block(rep_headers, rep_dyn)
    # Second block: both headers now hit the dynamic table by exact
    # name+value -> each is a single-byte Indexed Header Field (§6.1),
    # and NOTHING new is inserted (an Indexed Header Field reference
    # never touches the dynamic table — same invariant the decode side's
    # own "dyn-growth" fixture above already asserts).
    t.assert_eq_int("repeated-header encode: second block still only 2 entries (indexed, not re-inserted)", rep_dyn.entries.len(), 2)
    t.assert_true("repeated-header encode: second block is smaller (both hit the dynamic table)", rep_second.len() < rep_first.len())
    # Genuinely compact: two indexed references (RFC 7541 §6.1's 1-byte
    # minimum each, larger only if the combined index needs a
    # continuation byte — comfortably not the case for a 2-entry table)
    # fit in 2 bytes.
    t.assert_eq_int("repeated-header encode: second block is exactly 2 indexed-reference bytes", rep_second.len(), 2)
    # Round-trips correctly through our own decoder using the SAME
    # sequence a real peer would maintain (a fresh decoder table, primed
    # by decoding the first block before the second).
    DynamicTable: rep_decode_dyn = net.hpack.new_dynamic_table(4096)
    match net.hpack.decode_header_block(rep_first, rep_decode_dyn)
        Err(e2: HpackError) => t.assert_true("repeated-header decode block 1: " + e2.message, false)
        Ok(_) => ()
    match net.hpack.decode_header_block(rep_second, rep_decode_dyn)
        Err(e3: HpackError) => t.assert_true("repeated-header decode block 2: " + e3.message, false)
        Ok(rep_out: Array(HttpHeader)) =>
            t.assert_eq_int("repeated-header decode block 2: 2 headers", rep_out.len(), 2)
            match rep_out.len() == 2
                true =>
                    t.assert_eq_bool("repeated-header decode block 2[0]", rep_out.get(0).name == "content-type" and rep_out.get(0).value == "application/json", true)
                    t.assert_eq_bool("repeated-header decode block 2[1]", rep_out.get(1).name == "x-custom-repeated" and rep_out.get(1).value == "same-value-every-time", true)
                false => ()

    # ── DynamicTable: eviction under a small max_size ────────────────────
    DynamicTable: small = net.hpack.new_dynamic_table(60)
    small.insert(HttpHeader("a", "1"))    # size 1+1+32 = 34
    small.insert(HttpHeader("b", "2"))    # size 34; total 68 > 60 -> evicts "a"
    t.assert_eq_int("small dyn table: 1 entry survives eviction", small.entries.len(), 1)
    match small.get(1)
        Some(h4: HttpHeader) => t.assert_eq_bool("small dyn table: newest survivor is b", h4.name == "b" and h4.value == "2", true)
        None => t.assert_true("small dyn table: entry 1 should exist", false)

    # An entry alone larger than max_size empties the table (§4.4).
    small.insert(HttpHeader("huge-name-that-does-not-fit", "and-a-huge-value-too-long-for-the-table"))
    t.assert_eq_int("oversized entry empties the table", small.entries.len(), 0)

    t.print_summary("net.hpack (RFC 7541 HPACK — cross-validated against golang.org/x/net/http2/hpack)")
    return t.failed

sync fn check_huffman_roundtrip(t: TestReport, s: String) -> ()
    Array(Byte): encoded = net.hpack.huffman_encode(core.bytes.from_string(s))
    match net.hpack.huffman_decode(encoded)
        Err(e: HpackError) => t.assert_true("huffman round trip '" + s + "': " + e.message, false)
        Ok(decoded: Array(Byte)) => t.assert_eq_string("huffman round trip '" + s + "'", core.bytes.to_string(decoded), s)
    return ()

sync fn check_int_roundtrip(t: TestReport, value: Int, prefix_bits: Int, top_bits: Int) -> ()
    Array(Byte): encoded = net.hpack.encode_int(value, prefix_bits, top_bits)
    match net.hpack.decode_int(encoded, 0, prefix_bits)
        Err(e: HpackError) => t.assert_true("int round trip " + (value as String) + ": " + e.message, false)
        Ok(di: DecodedInt) => t.assert_eq_int("int round trip " + (value as String), di.value, value)
    return ()

sync fn check_string_roundtrip(t: TestReport, s: String, use_huffman: Bool) -> ()
    String: label_suffix = "?"
    match use_huffman
        true =>
            label_suffix = "huffman"
        false =>
            label_suffix = "raw"
    Array(Byte): encoded = net.hpack.encode_string(s, use_huffman)
    match net.hpack.decode_string(encoded, 0)
        Err(e: HpackError) => t.assert_true("string round trip '" + s + "' (" + label_suffix + "): " + e.message, false)
        Ok(ds: DecodedString) => t.assert_eq_string("string round trip '" + s + "' (" + label_suffix + ")", ds.value, s)
    return ()
