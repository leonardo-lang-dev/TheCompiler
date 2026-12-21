# tests/sdk_trait_zerofield_test.leo — regression test for a real
# SIGSEGV found building a "regex calling back into a caller-supplied
# interface method" demo (tests/demo_regex_fn_callback.leo).
#
# Root cause, confirmed via `gdb` against a core dump (`mov (%rax),%rax`
# dereferencing a bogus "vtable pointer"): `codegen.rs`'s
# `is_trait_interface(name)` — "zero fields, at least one method" — is a
# purely STRUCTURAL check, used both to decide when a function needs
# monomorphizing for a trait-typed parameter (`gen_call`'s `trait_subst`,
# where it's the right check) AND, separately, inside `gen_method_call`
# to decide whether a receiver needs real vtable/box dispatch (where it
# ISN'T — it can't tell "this name is a genuinely erased trait slot"
# from "this name is a concrete, stateless type that happens to be
# trait-shaped"). Before the fix, boxing (`{ vtable, data }`, built by
# `emit_trait_box`) only ever happened at ONE site — `.append()` into a
# trait-TYPED array, coercing a DIFFERENT concrete type into the trait.
# A directly-constructed value of a trait-shaped type itself (`Doubler:
# d = Doubler()`, or a trait-typed function PARAMETER whose caller
# happened to pass ANOTHER trait-shaped concrete type — monomorphization
# substitutes the parameter to that concrete name, but the concrete name
# is STILL structurally trait-shaped) was just a raw, never-boxed
# `leo_interface_alloc`'d pointer — so `gen_method_call`'s dispatch tried
# to read a vtable pointer out of the first word of unboxed memory:
# garbage in, a real SIGSEGV out.
#
# Fix: `gen_constructor_call` now ALWAYS boxes a trait-shaped interface's
# own constructor result — self-referential vtable, pointing at its own
# methods — via `emit_trait_box` + `leo_interface_field_adopt` (moves
# the raw instance's frame ownership INTO the box itself, so it travels
# with the box through return/argument-passing exactly like
# `.append()`'s own `leo_array_own` already does for the array case).
# This makes the invariant `gen_method_call`'s dispatch code already
# assumed ("is_trait_interface(name) implies the value is a box")
# genuinely true everywhere, instead of true only at the one call site
# that used to build one.
module tests.sdk_trait_zerofield_test

import core.testing

interface Transformer
    fn apply() -> String
        return "default"

interface Doubler
    fn apply() -> String
        return "doubled"

interface WithField
    Int: x
    fn apply() -> String
        return "field=" + (x as String)

fn call_it(t: Transformer) -> String
    return t.apply()

fn make_one() -> Doubler
    Doubler: d = Doubler()
    return d

fn make_batch() -> Array(Transformer)
    Array(Transformer): out = []
    out.append(Doubler())
    out.append(WithField(x: 42))
    return out

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── 1. Self-use: a zero-field interface constructed and called AS
    # ITSELF, no upcasting anywhere — the original, minimal crash shape. ──
    Doubler: d = Doubler()
    t.assert_eq_string("zero-field interface used as itself", d.apply(), "doubled")

    # ── 2. Trait-typed parameter, caller passes a DIFFERENT zero-field
    # concrete type — the shape demo_regex_fn_callback.leo's interface-
    # based callback actually needs. ──────────────────────────────────
    t.assert_eq_string("zero-field concrete type via a trait-typed parameter", call_it(Doubler()), "doubled")

    # ── 3. Ownership: construct inside a HELPER function, use after it
    # returns — the exact shape a previous, already-fixed bug ("Bug #4")
    # broke for the WITH-FIELDS case; this proves the same UAF class
    # doesn't reappear for a self-boxed ZERO-FIELD type. ────────────────
    t.assert_eq_string("zero-field interface survives its constructing function's return", make_one().apply(), "doubled")

    # ── 4. Heterogeneous array: a zero-field concrete type (self-boxed
    # at construction) appended alongside a with-fields concrete type
    # (boxed only at the append site) into the SAME trait-typed array —
    # proves no double-boxing regression for the zero-field element, and
    # no regression for the already-working with-fields element. ───────
    Array(Transformer): batch = make_batch()
    t.assert_eq_int("heterogeneous array has both elements", batch.len(), 2)
    t.assert_eq_string("heterogeneous array[0] (zero-field Doubler)", batch.get(0).apply(), "doubled")
    t.assert_eq_string("heterogeneous array[1] (with-fields WithField)", batch.get(1).apply(), "field=42")

    t.print_summary("zero-field trait-shaped interface: self-use, trait-parameter use, cross-function ownership, heterogeneous array")
    return t.failed
