module tests.sdk_regex_test

import core.regex
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── compile() success/failure ───────────────────────────────────────
    Result(Regex): bad = core.regex.compile("(unclosed")
    match bad
        Ok(r: Regex) => t.assert_true("unclosed paren should fail to compile", false)
        Err(e: RegexError) => t.assert_true("unclosed paren correctly fails", true)

    Result(Regex): r_digits = core.regex.compile("[0-9]+")
    match r_digits
        Ok(re: Regex) =>
            # ── is_match ─────────────────────────────────────────────────
            t.assert_true("is_match: digits found", re.is_match("abc123"))
            t.assert_false("is_match: no digits", re.is_match("abcxyz"))

            # ── find + Match accessors ──────────────────────────────────
            match re.find("abc123def")
                Some(m: Match) =>
                    t.assert_eq_int("match_start", m.match_start(), 3)
                    t.assert_eq_int("end", m.end(), 6)
                    t.assert_true("text", m.text() == "123")
                None => t.assert_true("find should match", false)

            match re.find("no digits here")
                Some(m: Match) => t.assert_true("find should not match", false)
                None => t.assert_true("find correctly no match", true)

            # ── find_all ─────────────────────────────────────────────────
            Array(Match): all_m = re.find_all("a1 b22 c333")
            t.assert_eq_int("find_all count", all_m.len(), 3)
            t.assert_true("find_all[0] text", all_m.get(0).text() == "1")
            t.assert_true("find_all[1] text", all_m.get(1).text() == "22")
            t.assert_true("find_all[2] text", all_m.get(2).text() == "333")

            # ── replace_all ──────────────────────────────────────────────
            t.assert_true("replace_all basic", re.replace_all("a1 b22 c333", "#") == "a# b# c#")
            t.assert_true("replace_all no match unchanged", re.replace_all("abcxyz", "#") == "abcxyz")

            # ── split ────────────────────────────────────────────────────
            Array(String): parts = re.split("a1b22c333d")
            t.assert_eq_int("split count", parts.len(), 4)
            t.assert_true("split[0]", parts.get(0) == "a")
            t.assert_true("split[1]", parts.get(1) == "b")
            t.assert_true("split[2]", parts.get(2) == "c")
            t.assert_true("split[3]", parts.get(3) == "d")
        Err(e: RegexError) => t.assert_true("[0-9]+ should compile", false)

    # ── capture groups (unnamed) ─────────────────────────────────────────
    Result(Regex): r_pair = core.regex.compile("([a-z]+)=([0-9]+)")
    match r_pair
        Ok(re: Regex) =>
            match re.find("key=42")
                Some(m: Match) =>
                    match m.group(0)
                        Some(g0: String) => t.assert_true("group(0) whole match", g0 == "key=42")
                        None => t.assert_true("group(0) should be Some", false)
                    match m.group(1)
                        Some(g1: String) => t.assert_true("group(1) captures key", g1 == "key")
                        None => t.assert_true("group(1) should be Some", false)
                    match m.group(2)
                        Some(g2: String) => t.assert_true("group(2) captures value", g2 == "42")
                        None => t.assert_true("group(2) should be Some", false)
                    match m.group(3)
                        Some(g3: String) => t.assert_true("group(3) out of range should be None", false)
                        None => t.assert_true("group(3) out of range correctly None", true)
                None => t.assert_true("key=42 should match", false)

            # replace_all with $1/$2 backreferences
            t.assert_true("replace_all backreference swap", re.replace_all("key=42", "$2=$1") == "42=key")
        Err(e: RegexError) => t.assert_true("([a-z]+)=([0-9]+) should compile", false)

    # ── named capture groups ─────────────────────────────────────────────
    Result(Regex): r_named = core.regex.compile("(?<word>[a-z]+)-(?<num>[0-9]+)")
    match r_named
        Ok(re: Regex) =>
            match re.find("item-7")
                Some(m: Match) =>
                    match m.group_named("word")
                        Some(w: String) => t.assert_true("group_named word", w == "item")
                        None => t.assert_true("group_named word should be Some", false)
                    match m.group_named("num")
                        Some(nm: String) => t.assert_true("group_named num", nm == "7")
                        None => t.assert_true("group_named num should be Some", false)
                    match m.group_named("missing")
                        Some(x: String) => t.assert_true("group_named missing should be None", false)
                        None => t.assert_true("group_named missing correctly None", true)
                None => t.assert_true("item-7 should match", false)
            t.assert_true("replace_all named backreference", re.replace_all("item-7", "${num}:${word}") == "7:item")
        Err(e: RegexError) => t.assert_true("named group pattern should compile", false)

    # ── anchors ────────────────────────────────────────────────────────
    Result(Regex): r_anchor = core.regex.compile("^abc$")
    match r_anchor
        Ok(re: Regex) =>
            t.assert_true("anchored exact match", re.is_match("abc"))
            t.assert_false("anchored no match with prefix", re.is_match("xabc"))
            t.assert_false("anchored no match with suffix", re.is_match("abcx"))
        Err(e: RegexError) => t.assert_true("^abc$ should compile", false)

    # ── quantifiers: *, +, ?, {m,n} ───────────────────────────────────────
    Result(Regex): r_star = core.regex.compile("ab*c")
    match r_star
        Ok(re: Regex) =>
            t.assert_true("star: zero b's", re.is_match("ac"))
            t.assert_true("star: many b's", re.is_match("abbbbc"))
        Err(e: RegexError) => t.assert_true("ab*c should compile", false)

    Result(Regex): r_opt = core.regex.compile("colou?r")
    match r_opt
        Ok(re: Regex) =>
            t.assert_true("optional: color", re.is_match("color"))
            t.assert_true("optional: colour", re.is_match("colour"))
        Err(e: RegexError) => t.assert_true("colou?r should compile", false)

    Result(Regex): r_range = core.regex.compile("a{2,4}")
    match r_range
        Ok(re: Regex) =>
            t.assert_false("range: 1 a is too few", re.is_match("ba"))
            match re.find("aaaaaa")
                Some(m: Match) => t.assert_eq_int("range: greedy takes 4", m.text().len(), 4)
                None => t.assert_true("range should match", false)
        Err(e: RegexError) => t.assert_true("a{2,4} should compile", false)

    # ── alternation ───────────────────────────────────────────────────────
    Result(Regex): r_alt = core.regex.compile("cat|dog|bird")
    match r_alt
        Ok(re: Regex) =>
            t.assert_true("alternation: cat", re.is_match("I have a cat"))
            t.assert_true("alternation: dog", re.is_match("a dog barks"))
            t.assert_false("alternation: fish not in list", re.is_match("a fish swims"))
        Err(e: RegexError) => t.assert_true("cat|dog|bird should compile", false)

    # ── character classes ─────────────────────────────────────────────────
    Result(Regex): r_class = core.regex.compile("[^0-9]+")
    match r_class
        Ok(re: Regex) =>
            match re.find("abc123")
                Some(m: Match) => t.assert_true("negated class", m.text() == "abc")
                None => t.assert_true("negated class should match", false)
        Err(e: RegexError) => t.assert_true("[^0-9]+ should compile", false)

    Result(Regex): r_word = core.regex.compile("\\w+")
    match r_word
        Ok(re: Regex) =>
            match re.find("  hello_world!  ")
                Some(m: Match) => t.assert_true("\\w+ word class", m.text() == "hello_world")
                None => t.assert_true("\\w+ should match", false)
        Err(e: RegexError) => t.assert_true("\\w+ should compile", false)

    # ── ignore_case option ─────────────────────────────────────────────────
    Result(Regex): r_ci = core.regex.compile_with_options("hello", false, true)
    match r_ci
        Ok(re: Regex) =>
            t.assert_true("ignore_case matches upper", re.is_match("HELLO world"))
            t.assert_true("ignore_case matches mixed", re.is_match("HeLLo world"))
        Err(e: RegexError) => t.assert_true("ignore_case pattern should compile", false)

    Result(Regex): r_cs = core.regex.compile("hello")
    match r_cs
        Ok(re: Regex) =>
            t.assert_false("case-sensitive default rejects upper", re.is_match("HELLO world"))
        Err(e: RegexError) => t.assert_true("case-sensitive pattern should compile", false)

    # ── Regex.scan special form ───────────────────────────────────────────
    Result(Regex): r_scan = core.regex.compile("([0-9]+)-([0-9]+)")
    match r_scan
        Ok(re: Regex) =>
            match re.scan("10-20", fn(a: Int, b: Int) => a + b)
                Some(sum: Int) => t.assert_eq_int("scan sums captured numbers", sum, 30)
                None => t.assert_true("scan should match", false)
            match re.scan("no digits here", fn(a: Int, b: Int) => a + b)
                Some(sum: Int) => t.assert_true("scan should not match", false)
                None => t.assert_true("scan correctly no match", true)
        Err(e: RegexError) => t.assert_true("scan pattern should compile", false)

    Result(Regex): r_scan_str = core.regex.compile("hello ([a-z]+)")
    match r_scan_str
        Ok(re: Regex) =>
            match re.scan("hello world", fn(w: String) => w)
                Some(word: String) => t.assert_true("scan captured word is 'world'", word == "world")
                None => t.assert_true("scan should match word", false)
        Err(e: RegexError) => t.assert_true("scan str pattern should compile", false)

    # ── edge cases ─────────────────────────────────────────────────────────
    Result(Regex): r_empty_input = core.regex.compile("a+")
    match r_empty_input
        Ok(re: Regex) =>
            t.assert_false("empty string never matches a+", re.is_match(""))
            Array(String): parts_empty = re.split("")
            t.assert_eq_int("split of empty string yields one empty part", parts_empty.len(), 1)
        Err(e: RegexError) => t.assert_true("a+ should compile", false)

    t.print_summary("core.regex")
    return t.failed
