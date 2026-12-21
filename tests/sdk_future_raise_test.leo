module tests.sdk_future_raise_test

# An exception nobody inside a `future fn` catches becomes Err at
# `.await()` (docs/leonardo-spec.md, "Deferred execution") instead of
# aborting the program, which it did until 2026-10-12. Covers a user
# exception with an owned String payload, IndexOutOfBounds from `.get(i)`,
# a raise from a nested call, a `try` inside the future that still handles
# its own exception, String-returning futures mixing success and failure
# concurrently, an un-awaited `-> ()` future that raises, and the Err
# message ("future fn raised <Name>: <String payload>"). Run under
# valgrind by tests/valgrind_sweep.sh (the payloads and the frames the
# raise skipped must be freed). Returns 0, or the first failing check.

import io.console

exception Boom

future fn boom(n: Int) -> Int
    match n > 2
        true =>
            raise Boom("too big: " + (n as String))
        false => ()
    return n

future fn out_of_range(i: Int) -> Int
    Array(Int): xs = [1, 2, 3]
    return xs.get(i)

sync fn deep(n: Int) -> String
    String: s = "level " + (n as String)
    match n == 0
        true =>
            raise Boom(s)
        false => ()
    return deep(n - 1)

future fn nested(n: Int) -> String
    String: before = "start"
    return before + deep(n)

future fn handled(n: Int) -> Int
    try
        raise Boom("inside")
    catch Boom(m: String)
        return n + 1
    return 0

future fn label(n: Int) -> String
    match n % 2 == 1
        true =>
            raise Boom("odd " + (n as String))
        false => ()
    return "even " + (n as String)

future fn bare(n: Int) -> Int
    raise Boom()
    return n

future fn fire(n: Int) -> ()
    raise Boom("nobody waits for this one")
    return ()

fn int_of(r: Result(Int)) -> Int
    match r
        Ok(v) => return v
        Err(_) => return -1

fn str_of(r: Result(String)) -> String
    match r
        Ok(v) => return v
        Err(_) => return "ERR"

# The Err message names the exception, and carries a String payload.
fn err_int(r: Result(Int)) -> String
    match r
        Ok(v) => return "ok"
        Err(e: String) => return e

fn err_str(r: Result(String)) -> String
    match r
        Ok(v) => return "ok"
        Err(e: String) => return e

fn check(ok: Bool, code: Int, first: Int) -> Int
    match first != 0
        true => return first
        false => ()
    match ok
        true => return 0
        false => return code

fn run() -> Int
    Int: f = 0
    f = check(int_of(boom(1).await()) == 1, 1, f)
    f = check(int_of(boom(5).await()) == -1, 2, f)
    f = check(int_of(out_of_range(1).await()) == 2, 3, f)
    f = check(int_of(out_of_range(10).await()) == -1, 4, f)
    f = check(str_of(nested(3).await()) == "ERR", 5, f)
    f = check(int_of(handled(4).await()) == 5, 6, f)
    Array(Promise(String)): ps = []
    Int: i = 0
    loop
        match i >= 6
            true => break
            false => ()
        ps.append(label(i))
        i = i + 1
    String: joined = ""
    Int: j = 0
    loop
        match j >= 6
            true => break
            false => ()
        joined = joined + str_of(ps.get(j).await()) + ","
        j = j + 1
    f = check(joined == "even 0,ERR,even 2,ERR,even 4,ERR,", 7, f)
    f = check(err_int(boom(5).await()) == "future fn raised Boom: too big: 5", 9, f)
    f = check(err_int(out_of_range(10).await()) == "future fn raised IndexOutOfBounds: index 10 out of range for array of length 3", 10, f)
    f = check(err_str(nested(2).await()) == "future fn raised Boom: level 0", 11, f)
    f = check(err_int(bare(1).await()) == "future fn raised Boom", 12, f)
    fire(1)
    # The program is still running after all of the above.
    f = check(int_of(boom(2).await()) == 2, 8, f)
    io.console.println("future raise: " + (f as String))
    return f
