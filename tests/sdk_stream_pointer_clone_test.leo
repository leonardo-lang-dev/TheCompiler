# sdk_stream_pointer_clone_test.leo — confirms Stream(T)/Cursor(T).read()
# produces a genuinely INDEPENDENT copy for pointer-typed T, not an alias
# into the stream's own ring buffer slot.
#
# Context: cluster.gossip/cluster.observability both restrict their own
# streams to plain Int, with a comment calling a pointer-typed push "a
# real, unvalidated use-after-free/aliasing risk... never exercised."
# That comment is about the RUNTIME function leo_cursor_read
# (runtime/memory_stream.c) alone, which is indeed a raw memcpy with no
# ownership adoption. But the COMPILER wraps every `.read()` call in
# `alloc_tagged` (compiler/src/codegen.rs) before the result reaches
# Leonardo code: it first tries leo_box_adopt_payload (runtime/
# memory_local.c) to cheaply "steal" the pointer if it's frame-owned
# somewhere — which a value fresh out of a stream slot never is, so the
# steal always fails — and on failure falls back to a genuine deep
# clone (emit_deep_clone_ptr) for any type where field_ty_clone_supported
# is true (String/Array/HashMap/Int, and any type/interface composed
# entirely of those — confirmed by reading codegen.rs directly, not
# assumed). So assigning a stream-read result to a variable already
# produces an independent copy today — this test proves it empirically,
# not just by reading the compiler, the same "verify, don't just read
# the code" discipline this project's own ownership-bug history
# (CLAUDE.md's `[x] + var` array-concat story) already established.
#
# Mechanism: push far more String values than the stream's default ring
# capacity (1024, runtime/memory_stream.c's leo_stream_create fallback)
# while a cursor holds on to its very FIRST read — forcing the ring to
# wrap around and free that original slot's heap allocation many times
# over during the run. If `.read()`'s result were a bare alias into the
# slot (the feared bug), the held copy would be corrupted or crash by
# the time the run finishes. If it's a real independent clone (the
# confirmed behavior), the held copy is untouched. Run this file with
# LEO_POISON_FREE=1 for the strongest signal (a guard-page UAF, not just
# a value comparison, would fail loudly).
module tests.sdk_stream_pointer_clone_test

import core.testing

const Int: PUSH_COUNT = 2000   # comfortably > the 1024 default ring capacity

stream words(String)
    Int: i = 0
    loop
        match i >= PUSH_COUNT
            true => break
            false => ()
        push ("msg-" + (i as String))
        i = i + 1
    close

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Cursor(String): cur = words.subscribe()
    start stream words

    # Hold on to the very FIRST value across the entire rest of the run —
    # its own ring slot will be freed and reused ~PUSH_COUNT/1024 times
    # before this function returns.
    String: first = ""
    Bool: got_first = false
    match cur.read()
        Some(v: String) =>
            first = v
            got_first = true
        None => ()
    t.assert_true("first read succeeds", got_first)
    # Which value that is depends on timing: a producer that runs ahead
    # (valgrind slows the reader enough) laps the cursor before its first
    # read, and the cursor then starts at the oldest value still buffered
    # ("msg-976" for 2000 pushes into 1024 slots) — the documented lossy
    # policy, not a fault. So compare against a copy taken now, while the
    # slot is certainly intact, instead of a fixed "msg-0".
    String: expected = first + ""
    t.assert_true("first read is one of the pushed values", expected.substring(0, 4) == "msg-")

    # Drain the rest of the stream (forces every remaining push, and
    # therefore every ring wraparound, to actually happen before this
    # function returns and `first` goes out of scope). NOT asserting an
    # exact drained count: this cursor is a slow consumer racing a much
    # faster producer, and Stream(T)'s own documented LIFO/lossy-under-
    # backpressure policy means the cursor legitimately skips forward
    # over overwritten slots it never got to (runtime/memory_stream.c's
    # `leo_cursor_read` "cur->read_count > capacity behind" fast-forward)
    # — losing some values here is expected, correct behavior, not a bug.
    # What matters is that this terminates via a real `None` (the stream
    # closing), not a hang, and that many wraparounds happened first —
    # a large `drained` well above one ring's worth of capacity (1024)
    # confirms the ring genuinely wrapped multiple times during the run.
    Int: drained = 0
    loop
        match cur.read()
            Some(v: String) =>
                drained = drained + 1
            None => break
    t.assert_true("stream closes (drain loop terminates via None, not a hang)", true)
    # PUSH_COUNT (2000) > the ring's own capacity (1024) unconditionally
    # forces at least one full wraparound regardless of how much of that
    # the consumer actually keeps up with — this is just a basic sanity
    # check that the drain loop did real work, not a precise bound (a
    # slow consumer legitimately drains less than PUSH_COUNT, see above).
    t.assert_true("drain loop did real work, not an immediate close", drained > 100)

    # The real assertion: `first` must still read back exactly as
    # pushed, byte for byte, after the ring has wrapped and freed its
    # original slot's allocation many times over.
    t.assert_eq_string("held first-read value survives the ring wrapping around it", first, expected)
    t.assert_true("held first-read value has the expected length (not truncated/corrupted)", first.len() == expected.len())

    t.print_summary("Stream(T)/Cursor(T).read() pointer-typed element ownership")
    return t.failed
