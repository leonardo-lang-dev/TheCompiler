module tests.sdk_sibling_call_arg_test

# A bare sibling self-call's record or String result passed straight on as
# an argument, inside an interface method. Until 0.6 nobody owned it: the
# sibling branch of gen_call leaves its result un-adopted on purpose, and
# no consumer adopted an argument (compiler/src/codegen.rs,
# coerce_call_arg), so each call leaked the value; and a String result
# passed on in a function needing no other frame leaked too, sibling call
# or not (codegen.rs, expr_may_need_frame). Found by valgrind on
# an agent record's `ai.core.drive(__spec(), ...)` (docs/agent-plan.md
# M5); tests/valgrind_sweep.sh fails on the leak. Returns 0, or the first
# failing check.

import io.console

type Spec(name: String, n: Int)

fn width(s: Spec) -> Int
    return s.n + 1

fn size(s: String) -> Int
    return s.len()

fn mk(n: String) -> String
    return n + "?"

# A function that needs no frame but for its call's String result: the
# frame analysis left String out of the results a call hands its caller,
# so the String was never adopted and leaked on every call.
fn use_free(n: String) -> Int
    return size(mk(n))

interface Rec
    String: name

    fn spec() -> Spec
        return Spec(name + "!", 3)

    fn label() -> String
        return name + "?"

    fn use_spec() -> Int
        return width(spec())

    fn use_label() -> Int
        return size(label())

fn check(ok: Bool, code: Int, first: Int) -> Int
    match first != 0
        true => return first
        false => ()
    match ok
        true => return 0
        false =>
            io.console.println("FAIL check " + (code as String))
            return code

fn run() -> Int
    Rec: r = Rec("ab")
    Int: f = 0
    Int: i = 0
    loop
        match i >= 50
            true => break
            false => ()
        f = check(r.use_spec() == 4, 1, f)
        f = check(r.use_label() == 3, 2, f)
        f = check(use_free("ab") == 3, 3, f)
        i = i + 1
    io.console.println("sibling call argument: " + (f as String))
    return f
