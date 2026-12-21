# sdk_json_unicode_test.leo — core.json's \uXXXX escapes decode to UTF-8,
# a surrogate pair to one character.
#
# A character beyond the BMP is written as two escapes (RFC 8259 §7):
# "\ud83d\ude00" is U+1F600, F0 9F 98 80 in UTF-8. parse_string_body used to
# encode each half on its own (ED A0 BD ED B8 80, CESU-8), so every emoji
# that came escaped, as Python's json writes them by default, came out as six
# bytes of garbage. Found by the agent fuzzer (tests/run_agent_fuzz.sh). A
# half without its partner has no UTF-8 form: it decodes to U+FFFD.
module tests.sdk_json_unicode_test

import core.json
import core.testing

fn text_of(json: String) -> String
    match core.json.parse(json)
        Err(e: JsonError) => return "error: " + e.message
        Ok(v: JsonValue) =>
            match v as String
                Ok(s: String) => return s
                Err(why: String) => return "not a string: " + why

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    t.assert_eq_string("one byte", text_of("\"\\u0041\""), "A")
    t.assert_eq_string("two bytes", text_of("\"\\u00e9\""), "é")
    t.assert_eq_string("three bytes", text_of("\"\\u20AC\""), "€")
    t.assert_eq_string("a surrogate pair", text_of("\"\\ud83d\\ude00\""), "😀")
    t.assert_eq_int("a surrogate pair is four bytes", text_of("\"\\ud83d\\ude00\"").len(), 4)
    String: last = text_of("\"\\uDBFF\\uDFFF\"")
    t.assert_eq_int("the last code point, length", last.len(), 4)
    t.assert_eq_int("the last code point, bytes", (last.byte_at(0) * 16777216) + (last.byte_at(1) * 65536) + (last.byte_at(2) * 256) + last.byte_at(3), 4103061439)
    t.assert_eq_string("pairs among text", text_of("\"a\\ud83d\\ude00b\\ud83c\\udf55\""), "a😀b🍕")
    t.assert_eq_string("a lone high half", text_of("\"x\\ud83dy\""), "x�y")
    t.assert_eq_string("a lone high half at the end", text_of("\"\\ud83d\""), "�")
    t.assert_eq_string("a lone low half", text_of("\"\\ude00\""), "�")
    t.assert_eq_string("a high half, then another escape", text_of("\"\\ud83d\\u0041\""), "�A")
    t.assert_eq_string("two high halves, then a low", text_of("\"\\ud83d\\ud83d\\ude00\""), "�😀")
    t.assert_eq_string("raw UTF-8 is kept", text_of("\"😀é\""), "😀é")
    t.assert_eq_string("written back as UTF-8", core.json.stringify(text_of("\"\\ud83d\\ude00\"") as JsonValue), "\"😀\"")
    t.print_summary("core.json unicode escapes")
    return t.failed
