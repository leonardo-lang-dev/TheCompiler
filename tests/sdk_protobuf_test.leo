# sdk_protobuf_test.leo — core.protobuf wire-format codec correctness.
# Hermetic — no network, hand-verified reference byte vectors (varint
# 300 = 0xAC 0x02 is the standard documented protobuf encoding example;
# every other vector here is independently hand-computed and shown in
# each assertion's own comment, not copied from an external source).
module tests.sdk_protobuf_test

import core.protobuf
import core.bytes
import core.testing

fn byte_at(b: Array(Byte), i: Int) -> Int
    return b.get(i) as Int

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── varint: hand-verified reference vectors ──────────────────────────
    Array(Byte): v0 = core.protobuf.encode_varint(0)
    t.assert_eq_int("encode_varint(0) len", v0.len(), 1)
    t.assert_eq_int("encode_varint(0) byte", byte_at(v0, 0), 0)

    Array(Byte): v1 = core.protobuf.encode_varint(1)
    t.assert_eq_int("encode_varint(1) len", v1.len(), 1)
    t.assert_eq_int("encode_varint(1) byte", byte_at(v1, 0), 1)

    Array(Byte): v127 = core.protobuf.encode_varint(127)
    t.assert_eq_int("encode_varint(127) len (still 1 byte, no continuation bit needed)", v127.len(), 1)
    t.assert_eq_int("encode_varint(127) byte", byte_at(v127, 0), 127)

    # 128 = 0b10000000 -> low 7 bits = 0 (continuation set: 0x80), remaining = 1 (no continuation: 0x01)
    Array(Byte): v128 = core.protobuf.encode_varint(128)
    t.assert_eq_int("encode_varint(128) len", v128.len(), 2)
    t.assert_eq_int("encode_varint(128) byte 0", byte_at(v128, 0), 128)
    t.assert_eq_int("encode_varint(128) byte 1", byte_at(v128, 1), 1)

    # 300 = 0b100101100 -> low 7 bits = 0101100 = 0x2C, continuation set: 0xAC;
    # remaining = 300 >> 7 = 2 (no continuation: 0x02) — the standard
    # documented protobuf encoding example (developers.google.com/protocol-buffers/docs/encoding).
    Array(Byte): v300 = core.protobuf.encode_varint(300)
    t.assert_eq_int("encode_varint(300) len", v300.len(), 2)
    t.assert_eq_int("encode_varint(300) byte 0", byte_at(v300, 0), 172)
    t.assert_eq_int("encode_varint(300) byte 1", byte_at(v300, 1), 2)

    # Round trip a spread of values, including some that need 3+ bytes.
    Array(Int): varint_cases = [0, 1, 127, 128, 300, 16384, 2097151, 4294967295, 9223372036854775807]
    Int: vi = 0
    loop
        match vi >= varint_cases.len()
            true => break
            false => ()
        Int: original = varint_cases.get(vi)
        Array(Byte): encoded = core.protobuf.encode_varint(original)
        match core.protobuf.decode_varint(encoded, 0)
            Err(e: ProtoError) => t.assert_true("decode_varint round trip for " + (original as String) + " succeeds (" + e.message + ")", false)
            Ok(dv: DecodedVarint) =>
                t.assert_eq_int("decode_varint round trip value for " + (original as String), dv.value, original)
                t.assert_eq_int("decode_varint round trip next_offset for " + (original as String), dv.next_offset, encoded.len())
        vi = vi + 1

    match core.protobuf.decode_varint([], 0)
        Err(e: ProtoError) => t.assert_true("decode_varint on empty input fails", true)
        Ok(dv: DecodedVarint) => t.assert_true("decode_varint on empty input fails", false)

    # A varint with the continuation bit set on every byte through 10
    # bytes (more than 64 bits' worth) must be rejected, not overflow
    # silently.
    Array(Byte): too_long = [128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte, 128 as Byte]
    match core.protobuf.decode_varint(too_long, 0)
        Err(e: ProtoError) => t.assert_true("decode_varint rejects an over-long (>64-bit) varint", true)
        Ok(dv: DecodedVarint) => t.assert_true("decode_varint rejects an over-long (>64-bit) varint", false)

    # ── tag: field_number/wire_type packing ───────────────────────────────
    # field 1, wire type 2 (length-delimited) -> (1 << 3) | 2 = 10 = 0x0A —
    # the classic first byte of any protobuf message whose field 1 is a
    # string/bytes/embedded message.
    Array(Byte): tag_1_2 = core.protobuf.encode_tag(1, core.protobuf.WIRE_LENGTH_DELIMITED)
    t.assert_eq_int("encode_tag(1, LENGTH_DELIMITED) byte", byte_at(tag_1_2, 0), 10)

    match core.protobuf.decode_tag(tag_1_2, 0)
        Err(e: ProtoError) => t.assert_true("decode_tag(1, LENGTH_DELIMITED) succeeds (" + e.message + ")", false)
        Ok(dt: DecodedTag) =>
            t.assert_eq_int("decode_tag field_number", dt.field_number, 1)
            t.assert_eq_int("decode_tag wire_type", dt.wire_type, core.protobuf.WIRE_LENGTH_DELIMITED)

    # field 5, wire type 0 (varint) -> (5 << 3) | 0 = 40
    Array(Byte): tag_5_0 = core.protobuf.encode_tag(5, core.protobuf.WIRE_VARINT)
    t.assert_eq_int("encode_tag(5, VARINT) byte", byte_at(tag_5_0, 0), 40)

    # ── fixed32 / fixed64: little-endian, hand-verified ───────────────────
    # 0x12345678 little-endian -> bytes [0x78, 0x56, 0x34, 0x12]
    Array(Byte): f32 = core.protobuf.encode_fixed32(305419896)
    t.assert_eq_int("encode_fixed32 len", f32.len(), 4)
    t.assert_eq_int("encode_fixed32 byte 0 (LSB first)", byte_at(f32, 0), 120)
    t.assert_eq_int("encode_fixed32 byte 1", byte_at(f32, 1), 86)
    t.assert_eq_int("encode_fixed32 byte 2", byte_at(f32, 2), 52)
    t.assert_eq_int("encode_fixed32 byte 3 (MSB last)", byte_at(f32, 3), 18)
    match core.protobuf.decode_fixed32(f32, 0)
        Err(e: ProtoError) => t.assert_true("decode_fixed32 round trip succeeds (" + e.message + ")", false)
        Ok(df: DecodedFixed32) =>
            t.assert_eq_int("decode_fixed32 round trip value", df.value, 305419896)
            t.assert_eq_int("decode_fixed32 round trip next_offset", df.next_offset, 4)

    Array(Byte): f64z = core.protobuf.encode_fixed64(0)
    t.assert_eq_int("encode_fixed64(0) len", f64z.len(), 8)
    match core.protobuf.decode_fixed64(f64z, 0)
        Err(e: ProtoError) => t.assert_true("decode_fixed64(0) round trip succeeds (" + e.message + ")", false)
        Ok(df: DecodedFixed64) => t.assert_eq_int("decode_fixed64(0) round trip value", df.value, 0)

    Array(Byte): f64big = core.protobuf.encode_fixed64(4294967296)   # 2^32, needs bit 32 set
    match core.protobuf.decode_fixed64(f64big, 0)
        Err(e: ProtoError) => t.assert_true("decode_fixed64(2^32) round trip succeeds (" + e.message + ")", false)
        Ok(df: DecodedFixed64) => t.assert_eq_int("decode_fixed64(2^32) round trip value", df.value, 4294967296)

    match core.protobuf.decode_fixed32([1 as Byte, 2 as Byte], 0)
        Err(e: ProtoError) => t.assert_true("decode_fixed32 rejects truncated input", true)
        Ok(df: DecodedFixed32) => t.assert_true("decode_fixed32 rejects truncated input", false)

    # ── length-delimited: varint(len) + payload ───────────────────────────
    Array(Byte): abc = core.bytes.from_string("abc")
    Array(Byte): ld = core.protobuf.encode_length_delimited(abc)
    t.assert_eq_int("encode_length_delimited('abc') len (1 length byte + 3 payload)", ld.len(), 4)
    t.assert_eq_int("encode_length_delimited('abc') length prefix", byte_at(ld, 0), 3)
    match core.protobuf.decode_length_delimited(ld, 0)
        Err(e: ProtoError) => t.assert_true("decode_length_delimited round trip succeeds (" + e.message + ")", false)
        Ok(db: DecodedBytes) =>
            t.assert_eq_string("decode_length_delimited round trip value", core.bytes.to_string(db.value), "abc")
            t.assert_eq_int("decode_length_delimited round trip next_offset", db.next_offset, 4)

    match core.protobuf.decode_length_delimited([5 as Byte, 1 as Byte, 2 as Byte], 0)
        Err(e: ProtoError) => t.assert_true("decode_length_delimited rejects a length exceeding remaining input", true)
        Ok(db: DecodedBytes) => t.assert_true("decode_length_delimited rejects a length exceeding remaining input", false)

    # ── whole-field wrappers ───────────────────────────────────────────────
    # A field-1 string "abc": tag(1,LENGTH_DELIMITED)=0x0A + len(3)=0x03 +
    # "abc" -> [0x0A, 0x03, 0x61, 0x62, 0x63], 5 bytes total.
    Array(Byte): sf = core.protobuf.encode_string_field(1, "abc")
    t.assert_eq_int("encode_string_field(1, 'abc') len", sf.len(), 5)
    t.assert_eq_int("encode_string_field byte 0 (tag)", byte_at(sf, 0), 10)
    t.assert_eq_int("encode_string_field byte 1 (length)", byte_at(sf, 1), 3)
    t.assert_eq_int("encode_string_field byte 2 ('a')", byte_at(sf, 2), 97)

    Array(Byte): vf = core.protobuf.encode_varint_field(5, 300)
    t.assert_eq_int("encode_varint_field(5, 300) len (1 tag byte + 2 varint bytes)", vf.len(), 3)
    t.assert_eq_int("encode_varint_field byte 0 (tag)", byte_at(vf, 0), 40)

    Array(Byte): bf_true = core.protobuf.encode_bool_field(2, true)
    t.assert_eq_int("encode_bool_field(2, true) payload byte", byte_at(bf_true, 1), 1)
    Array(Byte): bf_false = core.protobuf.encode_bool_field(2, false)
    t.assert_eq_int("encode_bool_field(2, false) payload byte", byte_at(bf_false, 1), 0)

    # ── skip_field: every wire type advances past its own payload ────────
    match core.protobuf.skip_field(vf, 1, core.protobuf.WIRE_VARINT)
        Err(e: ProtoError) => t.assert_true("skip_field(VARINT) succeeds (" + e.message + ")", false)
        Ok(next: Int) => t.assert_eq_int("skip_field(VARINT) lands past the varint", next, vf.len())

    match core.protobuf.skip_field(f64z, 0, core.protobuf.WIRE_FIXED64)
        Err(e: ProtoError) => t.assert_true("skip_field(FIXED64) succeeds (" + e.message + ")", false)
        Ok(next: Int) => t.assert_eq_int("skip_field(FIXED64) advances exactly 8 bytes", next, 8)

    match core.protobuf.skip_field(sf, 1, core.protobuf.WIRE_LENGTH_DELIMITED)
        Err(e: ProtoError) => t.assert_true("skip_field(LENGTH_DELIMITED) succeeds (" + e.message + ")", false)
        Ok(next: Int) => t.assert_eq_int("skip_field(LENGTH_DELIMITED) lands past the payload", next, sf.len())

    match core.protobuf.skip_field(f32, 0, core.protobuf.WIRE_FIXED32)
        Err(e: ProtoError) => t.assert_true("skip_field(FIXED32) succeeds (" + e.message + ")", false)
        Ok(next: Int) => t.assert_eq_int("skip_field(FIXED32) advances exactly 4 bytes", next, 4)

    match core.protobuf.skip_field([], 0, 3)
        Err(e: ProtoError) => t.assert_true("skip_field rejects an unsupported wire type (groups)", true)
        Ok(next: Int) => t.assert_true("skip_field rejects an unsupported wire type (groups)", false)

    # ── a realistic multi-field message, decoded field by field ─────────
    # Mirrors the shape gcp.pubsub's own hand-coded message decoders will
    # use: read a tag, dispatch on field_number, loop until the buffer is
    # consumed. Message: field 1 = varint 42, field 2 = string "hi".
    Array(Byte): msg = core.protobuf.encode_varint_field(1, 42).concat(core.protobuf.encode_string_field(2, "hi"))
    Int: field1_val = 0 - 1
    String: field2_val = ""
    Int: mp = 0
    loop
        match mp >= msg.len()
            true => break
            false => ()
        match core.protobuf.decode_tag(msg, mp)
            Err(e: ProtoError) => break
            Ok(dt: DecodedTag) =>
                match dt.field_number
                    1 =>
                        match core.protobuf.decode_varint(msg, dt.next_offset)
                            Err(e: ProtoError) => break
                            Ok(dv: DecodedVarint) =>
                                field1_val = dv.value
                                mp = dv.next_offset
                    2 =>
                        match core.protobuf.decode_length_delimited(msg, dt.next_offset)
                            Err(e: ProtoError) => break
                            Ok(db: DecodedBytes) =>
                                field2_val = core.bytes.to_string(db.value)
                                mp = db.next_offset
                    _ =>
                        match core.protobuf.skip_field(msg, dt.next_offset, dt.wire_type)
                            Err(e: ProtoError) => break
                            Ok(next: Int) =>
                                mp = next
    t.assert_eq_int("multi-field message: field 1 decoded", field1_val, 42)
    t.assert_eq_string("multi-field message: field 2 decoded", field2_val, "hi")

    t.print_summary("core.protobuf")
    return t.failed
