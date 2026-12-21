module tests.sdk_lambda_in_method_test

# A lambda inside an interface method that names a field or a sibling
# method. Until 0.6 the lifted lambda function referenced the method's own
# `%__self`, which it doesn't have, so no such module compiled
# (compiler/src/codegen.rs, gen_lambda's needs_self). The instance is now
# captured as a borrow: a write from the lambda reaches the instance's
# field, and lasts after the method returns. An agent's lambda tool writing
# its state needs exactly this (docs/agent-design.md P10). Returns 0, or
# the first failing check.

import io.console

fn apply(f: fn(Int) -> Int, x: Int) -> Int
    return f(x)

interface Tally
    String: name
    Int: count
    Array(String): seen

    fn label() -> String
        return name + ":" + (count as String)

    # Reads a field.
    fn peek(by: Int) -> Int
        return apply(fn(x: Int) => x + count, by)

    # Writes a scalar and an array field, from a block lambda.
    fn bump(by: Int) -> Int
        return apply(fn(x: Int) ->
            count = count + x
            seen = seen + [name]
            return count
        , by)

    # Calls a sibling method.
    fn described() -> String
        Array(Int): one = [1]
        Array(String): out = one.map(fn(i: Int) => label())
        return out[0]

    # A local of the method shadows nothing: the lambda reads the field.
    fn mixed(by: Int) -> Int
        Int: base = 100
        return apply(fn(x: Int) => base + x + count, by)

    fn seen_count() -> Int
        return seen.len()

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
    Tally: t = Tally("a", 5, [])
    Int: f = 0
    f = check(t.peek(2) == 7, 1, f)
    f = check(t.bump(2) == 7, 2, f)
    f = check(t.bump(3) == 10, 3, f)
    f = check(t.peek(0) == 10, 4, f)
    f = check(t.seen_count() == 2, 5, f)
    f = check(t.described() == "a:10", 6, f)
    f = check(t.mixed(1) == 111, 7, f)
    io.console.println("lambda in method: " + (f as String))
    return f
