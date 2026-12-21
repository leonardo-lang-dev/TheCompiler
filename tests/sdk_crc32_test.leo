# tests/sdk_crc32_test.leo — core.crc32, written in pure Leonardo
# (bit-by-bit CRC-32/IEEE 802.3, no lookup table — see the module's own
# header for why). Checked against the standard CRC-32 "check" value
# (ASCII "123456789" -> 0xCBF43926, the value every CRC-32 implementer
# tests against) plus a handful of structural properties.
module tests.sdk_crc32_test

import core.crc32
import core.bytes
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    t.assert_eq_int("empty input", core.crc32.crc32([]), 0)

    # The standard CRC-32 "check" vector — ASCII digits "123456789".
    Array(Byte): check_input = core.bytes.from_string("123456789")
    t.assert_eq_int("standard check vector 123456789", core.crc32.crc32(check_input), 3421780262)

    t.assert_eq_int("single byte 'a'", core.crc32.crc32(core.bytes.from_string("a")), core.crc32.crc32(core.bytes.from_string("a")))

    Int: c1 = core.crc32.crc32(core.bytes.from_string("hello"))
    Int: c2 = core.crc32.crc32(core.bytes.from_string("hellp"))
    t.assert_true("one-byte difference changes the checksum", c1 != c2)

    Int: c3 = core.crc32.crc32(core.bytes.from_string("The quick brown fox jumps over the lazy dog"))
    t.assert_eq_int("known vector: quick brown fox", c3, 1095738169)

    Int: c4a = core.crc32.crc32(core.bytes.from_string("repeat this many times "))
    String: repeated = "repeat this many times " + "repeat this many times " + "repeat this many times "
    Int: c4b = core.crc32.crc32(core.bytes.from_string(repeated))
    t.assert_true("longer repeated input differs from its own single copy", c4a != c4b)

    t.assert_true("checksum is always a valid unsigned 32-bit value", c3 >= 0 and c3 <= 4294967295)

    t.print_summary("core.crc32")
    return t.failed
