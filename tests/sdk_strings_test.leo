module tests.sdk_strings_test

import core.strings
import core.testing

sync fn unwrap_or(o: Option(Int), d: Int) -> Int
    match o
        Some(v: Int) => v
        None => d

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    t.assert_true("is_empty true", core.strings.is_empty(""))
    t.assert_false("is_empty false", core.strings.is_empty("a"))

    t.assert_eq_string("char_at", core.strings.char_at("hello", 1), "e")

    t.assert_true("starts_with true", core.strings.starts_with("hello world", "hello"))
    t.assert_false("starts_with false", core.strings.starts_with("hello world", "world"))
    t.assert_true("starts_with empty prefix", core.strings.starts_with("hello", ""))

    t.assert_true("ends_with true", core.strings.ends_with("hello world", "world"))
    t.assert_false("ends_with false", core.strings.ends_with("hello world", "hello"))

    t.assert_eq_int("index_of_from found", unwrap_or(core.strings.index_of_from("hello", "l", 0), -1), 2)
    t.assert_eq_int("index_of_from later occurrence", unwrap_or(core.strings.index_of_from("hello", "l", 3), -1), 3)
    t.assert_eq_int("index_of_from not found", unwrap_or(core.strings.index_of_from("hello", "z", 0), -1), -1)

    t.assert_eq_int("index_of found", unwrap_or(core.strings.index_of("hello", "ll"), -1), 2)
    t.assert_eq_int("index_of not found", unwrap_or(core.strings.index_of("hello", "z"), -1), -1)

    t.assert_eq_int("last_index_of", unwrap_or(core.strings.last_index_of("hello", "l"), -1), 3)
    t.assert_eq_int("last_index_of not found", unwrap_or(core.strings.last_index_of("hello", "z"), -1), -1)

    t.assert_true("contains true", core.strings.contains("hello world", "lo wo"))
    t.assert_false("contains false", core.strings.contains("hello world", "xyz"))

    Array(Int): occurrences = core.strings.find_all("abcabcabc", "abc")
    t.assert_eq_int("find_all count", occurrences.len(), 3)
    t.assert_eq_int("find_all first", occurrences.get(0), 0)
    t.assert_eq_int("find_all second", occurrences.get(1), 3)
    t.assert_eq_int("find_all third", occurrences.get(2), 6)

    t.assert_eq_int("count basic", core.strings.count("abcabcabc", "abc"), 3)
    t.assert_eq_int("count overlapping not double counted", core.strings.count("aaaa", "aa"), 2)
    t.assert_eq_int("count none", core.strings.count("abc", "xyz"), 0)

    t.assert_true("equals_ignore_case true", core.strings.equals_ignore_case("Hello", "HELLO"))
    t.assert_false("equals_ignore_case false", core.strings.equals_ignore_case("Hello", "World"))
    t.assert_false("equals_ignore_case different length", core.strings.equals_ignore_case("Hello", "Hell"))

    Array(String): parts = core.strings.split("a,b,,c", ",")
    t.assert_eq_int("split count", parts.len(), 4)
    t.assert_eq_string("split[0]", parts.get(0), "a")
    t.assert_eq_string("split[1]", parts.get(1), "b")
    t.assert_eq_string("split[2] empty", parts.get(2), "")
    t.assert_eq_string("split[3]", parts.get(3), "c")

    Array(String): ws_parts = core.strings.split_whitespace("  hello   world  foo ")
    t.assert_eq_int("split_whitespace count", ws_parts.len(), 3)
    t.assert_eq_string("split_whitespace[0]", ws_parts.get(0), "hello")
    t.assert_eq_string("split_whitespace[2]", ws_parts.get(2), "foo")

    Array(String): ls = core.strings.lines("line1\nline2\nline3")
    t.assert_eq_int("lines count", ls.len(), 3)
    t.assert_eq_string("lines[1]", ls.get(1), "line2")

    t.assert_eq_string("join basic", core.strings.join(["a", "b", "c"], ", "), "a, b, c")
    t.assert_eq_string("join single", core.strings.join(["only"], ", "), "only")
    t.assert_eq_string("join empty array", core.strings.join([], ", "), "")

    t.assert_eq_string("trim_start", core.strings.trim_start("   hello  "), "hello  ")
    t.assert_eq_string("trim_end", core.strings.trim_end("   hello  "), "   hello")
    t.assert_eq_string("trim both", core.strings.trim("   hello  "), "hello")
    t.assert_eq_string("trim no whitespace", core.strings.trim("hello"), "hello")

    t.assert_eq_string("pad_left", core.strings.pad_left("7", 3, "0"), "007")
    t.assert_eq_string("pad_left already long enough", core.strings.pad_left("hello", 3, "0"), "hello")
    t.assert_eq_string("pad_right", core.strings.pad_right("7", 3, "0"), "700")

    t.assert_eq_string("to_upper", core.strings.to_upper("Hello World"), "HELLO WORLD")
    t.assert_eq_string("to_lower", core.strings.to_lower("Hello World"), "hello world")

    t.assert_eq_string("reverse", core.strings.reverse("hello"), "olleh")
    t.assert_eq_string("reverse empty", core.strings.reverse(""), "")
    t.assert_eq_string("reverse single", core.strings.reverse("a"), "a")

    t.assert_eq_string("repeat", core.strings.repeat("ab", 3), "ababab")
    t.assert_eq_string("repeat zero", core.strings.repeat("ab", 0), "")

    t.assert_eq_string("replace all", core.strings.replace("aXbXcXd", "X", "-"), "a-b-c-d")
    t.assert_eq_string("replace none found", core.strings.replace("hello", "z", "-"), "hello")
    t.assert_eq_string("replace_first", core.strings.replace_first("aXbXcXd", "X", "-"), "a-bXcXd")

    Array(String): fmt_args = ["World", "42"]
    t.assert_eq_string("format", core.strings.format("Hello {}, number {}", fmt_args), "Hello World, number 42")

    t.print_summary("core.strings")
    return t.failed
