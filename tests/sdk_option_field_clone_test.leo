# sdk_option_field_clone_test.leo — constructor-field copy semantics for
# Option(T)-typed fields. Every OTHER pointer-typed field kind
# (String, clonable Array(T), inline-lambda Fn) already gets an
# independent copy in gen_constructor_call so a constructor argument can
# never alias the caller's own variable; Option(T) had no clone path at
# all (docs/status.md, "One real bug found, deliberately not fixed here")
# — a constructor field just aliased the caller's box, a documented,
# pre-existing leak-on-construction gap. Fixed by clone_option_field,
# which makes an independent copy of the box (and, when the inner type is
# itself clonable — scalar/String/clonable-Array — of the owned payload
# too) via the same leo_str_dup/leo_array_clone primitives the String/
# Array(T) cases already use.
#
# These tests prove the fix is genuinely an independent COPY, not just a
# leak fix: reassigning the source variable after construction must never
# change the value already stored in the constructed instance.

module tests.sdk_option_field_clone_test

import core.testing

type Box(name: Option(String))
type IntBox(n: Option(Int))
type ListBox(xs: Option(Array(Int)))

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # Some(String) field: reassigning the source var after construction
    # must not change the constructed instance's own copy.
    Option(String): maybe = Some("hello")
    Box: b1 = Box(name: maybe)
    maybe = Some("goodbye")
    match b1.name
        Some(v) => t.assert_eq_string("Box keeps its own String copy after source reassigned", v, "hello")
        None => t.assert_true("Box.name should still be Some", false)

    match maybe
        Some(v) => t.assert_eq_string("source var reflects its own reassignment", v, "goodbye")
        None => t.assert_true("maybe should still be Some", false)

    # None field: passes straight through, no clone needed.
    Option(String): nothing = None
    Box: b2 = Box(name: nothing)
    match b2.name
        Some(_) => t.assert_true("Box.name from None source should be None", false)
        None => t.assert_true("Box.name from None source should be None", true)

    # Two sibling instances built from the SAME source variable: each must
    # own an independent copy, not alias each other (the exact hazard
    # gen_constructor_call's own doc comment calls out for core.regex's
    # Match(source: s, ...) built many times from the same `s`).
    Option(String): shared = Some("shared-value")
    Box: b3 = Box(name: shared)
    Box: b4 = Box(name: shared)
    shared = Some("mutated")
    match b3.name
        Some(v) => t.assert_eq_string("b3 keeps independent copy", v, "shared-value")
        None => t.assert_true("b3.name should still be Some", false)
    match b4.name
        Some(v) => t.assert_eq_string("b4 keeps independent copy", v, "shared-value")
        None => t.assert_true("b4.name should still be Some", false)

    # Some(Int): scalar payload, no inner pointer to clone, just the box.
    Option(Int): maybe_n = Some(41)
    IntBox: ib = IntBox(n: maybe_n)
    maybe_n = Some(999)
    match ib.n
        Some(v) => t.assert_eq_int("IntBox keeps its own Int copy", v, 41)
        None => t.assert_true("IntBox.n should still be Some", false)

    # Some(Array(Int)): clonable inner Array(T) — both the box AND the
    # array element buffer must be independently copied.
    Array(Int): arr = [1, 2, 3]
    Option(Array(Int)): maybe_arr = Some(arr)
    ListBox: lb = ListBox(xs: maybe_arr)
    arr.append(99)
    match maybe_arr
        Some(a) =>
            t.assert_eq_int("source array mutation is visible on source Option", a.len(), 4)
        None => t.assert_true("maybe_arr should still be Some", false)
    match lb.xs
        Some(a) =>
            t.assert_eq_int("ListBox array copy unaffected by later source mutation", a.len(), 3)
        None => t.assert_true("ListBox.xs should still be Some", false)

    t.print_summary("Option(T) constructor-field clone")
    return t.failed
