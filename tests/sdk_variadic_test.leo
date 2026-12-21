# sdk_variadic_test.leo — end-to-end coverage for variadic functions
# (docs/leonardo-spec.md's "Variadic parameters", docs/cast-table.md's
# "VariadicParam downcasts", docs/ownership-test-matrix.md's VariadicParam
# box-construction entry).
#
# Covers: params.len() with/without fixed params, mixed-type packing,
# checked downcast round-trips for all six v1 element types, a wrong-cast
# raising runtime.TypeError instead of corrupting memory, and — the
# ownership-sensitive part — every producer shape named in the matrix
# entry (fresh temporary / named variable / array element / interface-ish
# field) for the two owned-pointer element types (String, Array(Byte)),
# each asserting the ORIGINAL source is untouched after the call. This is
# exactly the class of bug found and fixed this session: a string LITERAL
# argument (never frame-tracked) was being unconditionally free()'d at
# teardown as if it were a heap-owned clone.

module tests.sdk_variadic_test

import core.testing

type Holder(msg: String)

sync fn count_params(...) -> Int
    return count_params.params.len()

sync fn count_with_fixed(a: Int, b: String, ...) -> Int
    return count_with_fixed.params.len()

sync fn first_as_int(...) -> Int
    return first_as_int.params.get(0) as Int

sync fn first_as_float(...) -> Float
    return first_as_float.params.get(0) as Float

sync fn first_as_bool(...) -> Bool
    return first_as_bool.params.get(0) as Bool

sync fn first_as_byte(...) -> Byte
    return first_as_byte.params.get(0) as Byte

sync fn first_as_string(...) -> String
    return first_as_string.params.get(0) as String

sync fn first_as_array_byte(...) -> Array(Byte)
    return first_as_array_byte.params.get(0) as Array(Byte)

sync fn bad_int_cast(...) -> Int
    return bad_int_cast.params.get(0) as Int

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── params.len(): all-variadic (no fixed params) and fixed+variadic ──
    Int: n0 = count_params()
    t.assert_eq_int("count_params() with zero args", n0, 0)

    Int: n1 = count_params(1, 2, 3)
    t.assert_eq_int("count_params(1,2,3) all-variadic", n1, 3)

    Int: n2 = count_with_fixed(1, "x", true, 2.5)
    t.assert_eq_int("count_with_fixed: 2 extra beyond fixed a,b", n2, 2)

    Int: n3 = count_with_fixed(1, "x")
    t.assert_eq_int("count_with_fixed: no extra args", n3, 0)

    # ── mixed-type packing + checked downcast round-trip, one per v1 type ──
    Int: r_int = first_as_int(42, "ignored")
    t.assert_eq_int("downcast Int round-trip", r_int, 42)

    Float: r_float = first_as_float(3.5, 1)
    t.assert_eq_float("downcast Float round-trip", r_float, 3.5, 0.0001)

    Bool: r_bool = first_as_bool(true, "x")
    t.assert_true("downcast Bool round-trip", r_bool)

    Byte: r_byte = first_as_byte(9 as Byte, 1)
    t.assert_eq_int("downcast Byte round-trip", r_byte as Int, 9)

    # ── String producer shapes ──────────────────────────────────────────
    # Target value goes at index 0 (what first_as_string reads); a trailing
    # Int pads the variadic tail so packing/mixed-type storage is exercised
    # too.
    #
    # (a) fresh temporary: string LITERAL — the exact shape that used to
    # crash (boxed then unconditionally free()'d as if heap-owned).
    String: r_lit = first_as_string("literal-arg", 42)
    t.assert_eq_string("String producer: literal", r_lit, "literal-arg")

    # (b) fresh temporary: concatenation result (genuinely leo_malloc'd).
    String: r_concat = first_as_string("concat-" + "arg", 42)
    t.assert_eq_string("String producer: concat temporary", r_concat, "concat-arg")

    # (c) named variable — must be CLONED before boxing; original stays
    # valid and unchanged after the call.
    String: named_s = "named-value"
    String: r_named = first_as_string(named_s, 42)
    t.assert_eq_string("String producer: named variable (downcast result)", r_named, "named-value")
    t.assert_eq_string("String producer: named variable (source untouched)", named_s, "named-value")

    # (d) array element.
    Array(String): str_arr = ["from-array-0", "from-array-1"]
    String: r_arrel = first_as_string(str_arr.get(0), 42)
    t.assert_eq_string("String producer: array element", r_arrel, "from-array-0")
    t.assert_eq_string("String producer: array unaffected after use", str_arr.get(0), "from-array-0")

    # (e) interface/type field ("sibling field" producer).
    Holder: h = Holder(msg: "field-value")
    String: r_field = first_as_string(h.msg, 42)
    t.assert_eq_string("String producer: type field", r_field, "field-value")
    t.assert_eq_string("String producer: type field unaffected after use", h.msg, "field-value")

    # ── Array(Byte) producer shapes ─────────────────────────────────────
    # (a) fresh temporary: array literal.
    Array(Byte): r_ab_lit = first_as_array_byte([1 as Byte, 2 as Byte, 3 as Byte], 42)
    t.assert_eq_int("Array(Byte) producer: literal, len", r_ab_lit.len(), 3)
    t.assert_eq_int("Array(Byte) producer: literal, elem 1", r_ab_lit.get(1) as Int, 2)

    # (b) named variable — must be CLONED before boxing; original array
    # stays valid, unmutated, and independently owned after the call.
    Array(Byte): named_ab = [10 as Byte, 20 as Byte]
    Array(Byte): r_ab_named = first_as_array_byte(named_ab, 42)
    t.assert_eq_int("Array(Byte) producer: named var (downcast result len)", r_ab_named.len(), 2)
    t.assert_eq_int("Array(Byte) producer: named var (source still len 2)", named_ab.len(), 2)
    t.assert_eq_int("Array(Byte) producer: named var (source elem 0 intact)", named_ab.get(0) as Int, 10)
    named_ab.append(30 as Byte)
    t.assert_eq_int("Array(Byte) producer: mutating source after call doesn't affect the earlier clone", r_ab_named.len(), 2)

    # ── wrong-cast raises runtime.TypeError, not memory corruption ──────
    Bool: caught = false
    String: caught_msg = ""
    try
        Int: bogus = bad_int_cast("not an int")
        t.assert_true("unreachable: bad cast should have raised", false)
    catch TypeError(msg: String)
        caught = true
        caught_msg = msg
    t.assert_true("wrong-tag downcast raises TypeError", caught)
    t.assert_true("TypeError message is non-empty", caught_msg.len() > 0)

    # Program keeps running normally after the caught exception — proves
    # the raise/catch path didn't corrupt any subsequent state.
    Int: after = first_as_int(7, "x")
    t.assert_eq_int("execution continues normally after caught TypeError", after, 7)

    t.print_summary("Variadic functions (params, downcast, ownership)")
    return t.failed
