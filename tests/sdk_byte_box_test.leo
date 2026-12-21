module tests.sdk_byte_box_test

# A Byte in an Option or a Result box. Until 0.6 `box_to_i64` and
# `unbox_from_i64` (compiler/src/codegen.rs) had no Byte arm: `Ok(b)` stored
# the i8 as an i64 and a `Some(b: Byte)` binding used the i64 payload as an
# i8, both invalid LLVM IR, so no program with a `Result(Byte)` or an
# `Option(Byte)` compiled. Found by tests/sdk_json_cast_test.leo
# (`v as Byte`). Returns 0, or the first failing check.

import io.console

fn half(b: Byte) -> Result(Byte)
    match (b as Int) % 2 == 0
        true => return Ok(((b as Int) / 2) as Byte)
        false => return Err("odd")

fn first_byte(xs: Array(Byte)) -> Option(Byte)
    match xs.len() > 0
        true => return Some(xs[0])
        false => return None

fn check(ok: Bool, code: Int, first: Int) -> Int
    match first != 0
        true => return first
        false => ()
    match ok
        true => return 0
        false =>
            io.console.println("FAIL check " + (code as String))
            return code

fn half_of(b: Byte) -> Int
    match half(b)
        Ok(h: Byte) => return h as Int
        Err(e: String) => return 0 - 1

fn first_of(xs: Array(Byte)) -> Int
    match first_byte(xs)
        Some(b: Byte) => return b as Int
        None => return 0 - 1

fn run() -> Int
    Int: f = 0
    f = check(half_of(200 as Byte) == 100, 1, f)
    f = check(half_of(255 as Byte) == 0 - 1, 2, f)
    Array(Byte): xs = [250 as Byte, 1 as Byte]
    f = check(first_of(xs) == 250, 3, f)
    Array(Byte): empty = []
    f = check(first_of(empty) == 0 - 1, 4, f)
    io.console.println("byte boxes: " + (f as String))
    return f
