module tests.sdk_trie_test

import core.datatype.Trie
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Trie: tr = Trie(child_bytes: [[]], child_next: [[]], is_end: [false], word_count: 0)
    t.assert_true("new is empty", tr.is_empty())
    t.assert_eq_int("new count", tr.count(), 0)
    t.assert_false("contains on empty", tr.contains("cat"))
    t.assert_false("starts_with on empty", tr.starts_with("c"))

    t.assert_true("insert cat is new", tr.insert("cat"))
    t.assert_true("insert car is new", tr.insert("car"))
    t.assert_true("insert card is new", tr.insert("card"))
    t.assert_true("insert dog is new", tr.insert("dog"))
    t.assert_false("insert cat again is not new", tr.insert("cat"))
    t.assert_eq_int("count after inserts", tr.count(), 4)

    t.assert_true("contains cat", tr.contains("cat"))
    t.assert_true("contains car", tr.contains("car"))
    t.assert_true("contains card", tr.contains("card"))
    t.assert_true("contains dog", tr.contains("dog"))
    t.assert_false("does not contain ca (prefix only)", tr.contains("ca"))
    t.assert_false("does not contain caterpillar", tr.contains("caterpillar"))

    t.assert_true("starts_with c", tr.starts_with("c"))
    t.assert_true("starts_with ca", tr.starts_with("ca"))
    t.assert_true("starts_with car", tr.starts_with("car"))
    t.assert_true("starts_with card", tr.starts_with("card"))
    t.assert_false("does not start_with cardx", tr.starts_with("cardx"))
    t.assert_false("does not start_with z", tr.starts_with("z"))

    # empty-string edge cases
    t.assert_false("does not contain empty string", tr.contains(""))
    t.assert_true("starts_with empty string is always true", tr.starts_with(""))

    t.assert_true("remove car", tr.remove("car"))
    t.assert_false("remove car again returns false", tr.remove("car"))
    t.assert_eq_int("count after remove", tr.count(), 3)
    t.assert_false("no longer contains car", tr.contains("car"))
    # removing "car" must not affect "card" (shared prefix path stays live)
    t.assert_true("still contains card after removing car", tr.contains("card"))
    t.assert_true("still starts_with car (card's path)", tr.starts_with("car"))

    t.assert_false("remove nonexistent word", tr.remove("elephant"))

    tr.clear()
    t.assert_true("cleared is empty", tr.is_empty())
    t.assert_eq_int("cleared count", tr.count(), 0)
    t.assert_false("cleared contains nothing", tr.contains("cat"))

    t.print_summary("core.datatype.Trie")
    return t.failed
