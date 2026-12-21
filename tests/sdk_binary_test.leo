module tests.sdk_binary_test

import core.binary
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── u16 round-trip ──────────────────────────────────────────────────
    Array(Byte): z16 = core.binary.pack_u16(0)
    t.assert_eq_int("pack_u16(0) len", z16.len(), 2)
    t.assert_eq_int("unpack_u16(0)", core.binary.unpack_u16(z16, 0), 0)

    Array(Byte): small16 = core.binary.pack_u16(258)
    t.assert_eq_int("unpack_u16(258)", core.binary.unpack_u16(small16, 0), 258)

    Array(Byte): max16 = core.binary.pack_u16(65535)
    t.assert_eq_int("unpack_u16(65535)", core.binary.unpack_u16(max16, 0), 65535)

    # ── u32 round-trip ──────────────────────────────────────────────────
    Array(Byte): z32 = core.binary.pack_u32(0)
    t.assert_eq_int("pack_u32(0) len", z32.len(), 4)
    t.assert_eq_int("unpack_u32(0)", core.binary.unpack_u32(z32, 0), 0)

    Array(Byte): small32 = core.binary.pack_u32(70000)
    t.assert_eq_int("unpack_u32(70000)", core.binary.unpack_u32(small32, 0), 70000)

    Array(Byte): max32 = core.binary.pack_u32(4294967295)
    t.assert_eq_int("unpack_u32(4294967295)", core.binary.unpack_u32(max32, 0), 4294967295)

    # ── u64 round-trip (added for RFC 6455's WebSocket extended-length
    # frame header, which needs a genuine 64-bit form beyond u32) ───────
    Array(Byte): z64 = core.binary.pack_u64(0)
    t.assert_eq_int("pack_u64(0) len", z64.len(), 8)
    t.assert_eq_int("unpack_u64(0)", core.binary.unpack_u64(z64, 0), 0)

    Array(Byte): mid64 = core.binary.pack_u64(70000)
    t.assert_eq_int("unpack_u64(70000)", core.binary.unpack_u64(mid64, 0), 70000)

    Array(Byte): big64 = core.binary.pack_u64(4294967296)
    t.assert_eq_int("unpack_u64(2^32, exceeds u32 range)", core.binary.unpack_u64(big64, 0), 4294967296)

    # ── multi-field buffer (matches the wire header's own layout) ───────
    Array(Byte): combined = core.binary.pack_u16(777) + core.binary.pack_u32(123456)
    t.assert_eq_int("combined len", combined.len(), 6)
    t.assert_eq_int("combined u16 at offset 0", core.binary.unpack_u16(combined, 0), 777)
    t.assert_eq_int("combined u32 at offset 2", core.binary.unpack_u32(combined, 2), 123456)

    t.print_summary("core.binary")
    return t.failed
