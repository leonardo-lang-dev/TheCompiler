# sdk_private_construct_test.leo — end-to-end coverage for the new
# `private construct` interface marker (C1 of the stream/epoll network I/O
# plan). The cross-module REJECTION case (E024) is a compile-time error,
# already covered by Rust unit tests in compiler/src/typeck.rs
# (test_e024_private_construct_rejected_cross_module and its neighbors) —
# this file exercises what a single module CAN actually run: a factory
# function constructing a private-constructor interface, its methods
# working normally afterward, and a plain (no `private construct`)
# interface continuing to behave exactly as before.
module tests.sdk_private_construct_test

import core.testing

public interface Sealed
    private construct
    Int: value

    public sync fn get() -> Int
        return value

    public sync fn doubled() -> Int
        return value * 2

fn make_sealed(v: Int) -> Sealed
    return Sealed(v)

public interface Open
    Int: value

    public sync fn get() -> Int
        return value

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # Same-module factory construction of a `private construct` interface
    # must work exactly like an ordinary constructor call.
    Sealed: s = make_sealed(21)
    t.assert_eq_int("Sealed.get() after factory construction", s.get(), 21)
    t.assert_eq_int("Sealed.doubled()", s.doubled(), 42)

    # Direct same-module construction (not just via a factory fn) must
    # also work — "private" is module-local, not module-forbidden.
    Sealed: s2 = Sealed(5)
    t.assert_eq_int("Sealed(5) direct same-module construction", s2.get(), 5)

    # A plain interface with no `private construct` marker is unaffected —
    # regression guard for the overwhelming common case.
    Open: o = Open(7)
    t.assert_eq_int("Open(7) plain interface unaffected", o.get(), 7)

    t.print_summary("private construct (same-module construction + methods)")
    return t.failed
