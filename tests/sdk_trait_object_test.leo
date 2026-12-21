# sdk_trait_object_test.leo — real dynamic dispatch for structural
# interface conformance, the case docs/ownership.md §9b's existing
# monomorphization path can't cover: a trait-typed value stored somewhere
# (an `Array(Trait)` element) and read back WITHOUT the concrete type known
# at that read site.
#
# Found building a Prometheus custom-metrics SDK feature: `Array(CustomMetric)`
# holding two different concrete metric types, read back by index and
# dispatched — every call silently returned the TRAIT's own placeholder
# body (`""`/`0`), never the concrete override, no error, no crash. Root
# cause: structural conformance is implemented ENTIRELY via
# `ensure_fn_monomorphized` (generate a specialization of the whole callee
# per concrete argument type, resolved at the call site where the concrete
# type is statically known) — genuinely correct for a trait-typed FUNCTION
# PARAMETER (this file's own `describe_via_array` doesn't even reach the
# new code path; sdk_structural_conformance_test.leo already covers that
# case). It has nothing to fall back on once a value crosses through a
# slot whose STATIC type is the trait and the concrete type is gone by the
# time something calls a method on it — `Array(Trait).get(i)` being the
# motivating shape.
#
# Fixed with a minimal trait-object mechanism (codegen.rs's
# `ensure_trait_vtable`/`emit_trait_box`, both with their own header
# comments): `.append()` into a trait-typed array boxes the value (a
# 2-word `{ vtable ptr, data ptr }` cell), and a method call whose receiver
# is still trait-typed at that point dispatches through the box's vtable
# instead of calling the trait's own body directly. No change to the
# runtime (`runtime/*.c`) — the vtable is a plain LLVM constant array, the
# dispatch is a plain indirect call, both entirely within the compiler.
#
# A second, independent bug surfaced building the SAME feature further:
# pushing `Array(CustomMetric)` through a `Stream(Array(CustomMetric))` and
# reading it back (`cur.read()` — the shape a "poll a lambda periodically,
# publish batches via a stream" design needs) crashed with a NULL-pointer
# SIGSEGV inside a real dynamic-dispatch call, but only after crossing the
# stream — the exact same array read directly (no stream) worked fine.
# Root cause: `cur.read()`'s result is a BORROWED alias into the stream's
# own ring buffer (`docs/status.md`'s "stream ring-buffer ownership"), so
# wrapping it in `Some(...)` (`alloc_tagged`'s `owned=0` fallback) clones it
# first — and for `Array(CustomMetric)`, cloning walks each element through
# `emit_deep_clone_ptr`'s generic `Named` branch, which called the TRAIT's
# own auto-generated `.__clone` (`gen_clone_fn`) — a function sized from
# `type_fields.get("CustomMetric")`, which is EMPTY BY DEFINITION for a
# trait (zero fields, zero methods with bodies that matter — see this
# file's own header above). That clone allocates a 0-byte struct and
# returns it WITHOUT EVER TOUCHING its argument — silently discarding the
# real `{vtable, data}` box and replacing it with 16 bytes of adjacent heap
# garbage read back as if they were the box's own fields. `.get(0)` itself
# never crashed (it just returns whatever pointer is stored, valid-looking
# or not); only the first real DEREFERENCE — the vtable-field load inside
# `.name()`'s indirect dispatch — did.
#
# Fixed with `emit_trait_box_clone` (codegen.rs, own header comment):
# `emit_deep_clone_ptr`'s `Named` arm now checks `is_trait_interface` FIRST
# and, for a trait, allocates a fresh 2-word box and copies BOTH fields
# verbatim from the source box (vtable — a compile-time constant, always
# safe to share; data — a PLAIN ALIAS, same rule `emit_trait_box` already
# established, since a trait box never owns what its data field points at).
# No recursive per-field logic needed, unlike a real interface clone — two
# boxes sharing one underlying instance is correct by construction. Still
# entirely compiler-side; `runtime/*.c` untouched by this fix either.

module tests.sdk_trait_object_test

import core.testing

interface CustomMetric
    fn name() -> String
        return "TRAIT_DEFAULT_NAME"

    fn value() -> Int
        return -1

interface OrdersProcessed
    Int: count

    fn name() -> String
        return "orders_processed"

    fn value() -> Int
        return count

interface QueueDepth
    Int: depth

    fn name() -> String
        return "queue_depth"

    fn value() -> Int
        return depth

fn render_one(m: CustomMetric) -> String
    return m.name() + "=" + (m.value() as String)

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    OrdersProcessed: concrete = OrdersProcessed(count: 42)
    t.assert_eq_string("direct call on concrete type (sanity baseline)", concrete.name(), "orders_processed")

    # ── The minimal repro: one element through Array(Trait) ─────────────
    Array(CustomMetric): single = []
    single.append(OrdersProcessed(count: 99))
    t.assert_eq_string("single element via Array(Trait).get(0): name dispatches to concrete override, not trait default", single.get(0).name(), "orders_processed")
    t.assert_eq_int("single element via Array(Trait).get(0): value reads the concrete instance's own field", single.get(0).value(), 99)

    # ── The actual motivating case: 2+ different concrete types, same array ──
    Array(CustomMetric): metrics = []
    metrics.append(OrdersProcessed(count: 7))
    metrics.append(QueueDepth(depth: 3))
    metrics.append(OrdersProcessed(count: 100))

    t.assert_eq_string("heterogeneous array[0] (OrdersProcessed): name", metrics.get(0).name(), "orders_processed")
    t.assert_eq_int("heterogeneous array[0] (OrdersProcessed): value", metrics.get(0).value(), 7)
    t.assert_eq_string("heterogeneous array[1] (QueueDepth): name", metrics.get(1).name(), "queue_depth")
    t.assert_eq_int("heterogeneous array[1] (QueueDepth): value", metrics.get(1).value(), 3)
    t.assert_eq_string("heterogeneous array[2] (OrdersProcessed, second instance): name", metrics.get(2).name(), "orders_processed")
    t.assert_eq_int("heterogeneous array[2] (OrdersProcessed, second instance): value — must not alias array[0]'s data pointer", metrics.get(2).value(), 100)

    # ── Iterated via a loop (the real render-a-Prometheus-endpoint shape) ──
    String: rendered = ""
    Int: i = 0
    Int: n = metrics.len()
    loop
        match i >= n
            true => break
            false => ()
        rendered = rendered + render_one(metrics.get(i)) + ";"
        i = i + 1
    t.assert_eq_string("full loop render matches all three concrete values in order", rendered, "orders_processed=7;queue_depth=3;orders_processed=100;")

    # ── Regression: Array(Trait) cloned crossing a Stream(T) boundary ──────
    # cur.read()'s result is a borrowed stream-buffer alias, boxed into
    # Some(...) via a real clone (alloc_tagged's owned=0 fallback) — the
    # exact path that used to route each element through the TRAIT's own
    # bogus 0-field .__clone instead of a real trait-box clone. A single
    # element is enough to exercise it; sdk_hetero_stream_test.leo already
    # covers Stream(T) push/read mechanics broadly, this is scoped to the
    # trait-box clone specifically.
    stream metric_producer(Array(CustomMetric))
        Array(CustomMetric): batch = []
        batch.append(OrdersProcessed(count: 77))
        push batch
        close

    Cursor(Array(CustomMetric)): cur = metric_producer.subscribe()
    metric_producer.start

    match cur.read()
        Some(batch: Array(CustomMetric)) =>
            t.assert_eq_string("Array(Trait) read back from a Stream(T): name dispatches to concrete override after the clone", batch.get(0).name(), "orders_processed")
            t.assert_eq_int("Array(Trait) read back from a Stream(T): value reads the concrete instance's own field after the clone", batch.get(0).value(), 77)
        None =>
            t.assert_true("Array(Trait) stream produced a value", false)

    t.print_summary("Trait objects: real dynamic dispatch for Array(Trait)")
    return t.failed
