module tests.sdk_param_named_entry_test

# A parameter, or a local, named `entry`. LLVM values and block labels
# share one namespace, and every function's first block was labelled
# `entry`, so `%entry` named both: "unable to create block named 'entry'",
# and the module didn't compile. Found by the scripted driver.ai
# (`has_runs(entry: JsonValue)`). The block is now `leo.entry`, a name no
# Leonardo identifier can have. Returns 0, or the first failing check.

import io.console

type Entry(key: String, value: Int)

fn value_of(entry: Entry) -> Int
    return entry.value

fn doubled(entry: Int) -> Int
    Int: result = entry * 2
    return result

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
    Int: f = 0
    f = check(value_of(Entry("a", 7)) == 7, 1, f)
    f = check(doubled(21) == 42, 2, f)
    Int: entry = 5
    f = check(entry + 1 == 6, 3, f)
    io.console.println("param named entry: " + (f as String))
    return f
