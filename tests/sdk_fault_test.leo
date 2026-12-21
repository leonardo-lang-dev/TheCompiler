module tests.sdk_fault_test

# core.fault: the Trail of an interrupted call (docs/checkpoint-epic-b.md
# B-D5). Decoding the runtime's text form, the queries, describe().

import core.testing
import core.fault
import core.strings

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # The example of docs/checkpoint-design.md §8.7.
    String: text = "0\tlost\t1\tshop.checkout\n1\tdone\t1\tshop.price\n1\tdone\t1\tshop.reserve_stock\n1\tlost\t1\tpay.charge\n2\tdone\t1\tpay.gateway_authorize\n2\tlost\t1\tpay.gateway_capture\n"
    Trail: tr = core.fault.decode(text)
    t.assert_eq_int("six steps", tr.len(), 6)
    match tr.root()
        Some(r: TrailStep) =>
            t.assert_eq_string("root is the interrupted call", r.name, "shop.checkout")
            t.assert_eq_int("root depth 0", r.depth, 0)
        None => t.assert_true("root present", false)
    Array(TrailStep): lost = tr.lost()
    t.assert_eq_int("three lost steps", lost.len(), 3)
    t.assert_eq_string("deepest lost step", lost[2].name, "pay.gateway_capture")
    t.assert_eq_int("its depth", lost[2].depth, 2)
    t.assert_eq_int("nothing running", tr.running().len(), 0)

    String: d = tr.describe()
    Array(String): lines = core.strings.lines(d)
    t.assert_eq_int("describe: one line per step", lines.len(), 6)
    t.assert_true("describe: root first", core.strings.starts_with(lines[0], "shop.checkout"))
    t.assert_true("describe: root state", core.strings.ends_with(lines[0], " lost"))
    t.assert_true("describe: depth 2 indented", core.strings.starts_with(lines[5], "        pay.gateway_capture"))

    # Occurrence and running.
    Trail: rep = core.fault.decode("0\trunning\t3\tjob.step\n")
    TrailStep: s0 = rep.steps()[0]
    t.assert_eq_int("occurrence read", s0.occurrence, 3)
    t.assert_eq_int("running step", rep.running().len(), 1)
    t.assert_true("describe shows the occurrence", core.strings.contains(rep.describe(), "job.step #3"))

    # No trailing newline, empty lines skipped.
    Trail: nt = core.fault.decode("0\tlost\t1\ta.b\n\n1\tdone\t1\ta.c")
    t.assert_eq_int("no trailing newline, blank line skipped", nt.len(), 2)

    # A malformed line is kept as a lost step, never dropped.
    Trail: bad = core.fault.decode("not a step\n")
    t.assert_eq_int("malformed line kept", bad.len(), 1)
    t.assert_eq_string("kept by its raw text", bad.steps()[0].name, "not a step")
    t.assert_eq_string("as lost", bad.steps()[0].state, "lost")
    Trail: badnum = core.fault.decode("x\tdone\t1\ta.b\n")
    t.assert_eq_string("non-numeric depth: raw text kept", badnum.steps()[0].name, "x\tdone\t1\ta.b")

    # Empty trail (an interrupted call the journal knows nothing about yet).
    Trail: empty = core.fault.decode("")
    t.assert_eq_int("empty trail", empty.len(), 0)
    match empty.root()
        Some(r: TrailStep) => t.assert_true("empty trail has no root", false)
        None => t.assert_true("empty trail has no root", true)
    t.assert_eq_string("empty describe", empty.describe(), "")

    t.print_summary("core.fault")
    return t.failed
