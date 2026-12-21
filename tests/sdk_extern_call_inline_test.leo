module tests.sdk_extern_call_inline_test

# A call to an `extern fn` of the same module, used directly in an
# expression. Codegen's own type inference (infer_ty) had no entry for a
# module's own externs, so `leo_time_monotonic_millis() > 0` inferred
# `Any` and failed ("BinOp ... not supported for type 'Any' in codegen");
# binding the call to a typed variable first worked, which hid it (see
# sdk/net/websocket_client.leo's comment on cross-module consts for a
# relative). Found by ai.core's `leo_ai_reach(agent) == 0`. Returns 0, or
# the first failing check.

import io.console

extern sync
    fn leo_time_monotonic_millis() -> Int
    fn leo_int_to_string(n: Int) -> String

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
    f = check(leo_time_monotonic_millis() > 0, 1, f)
    f = check(leo_int_to_string(42) == "42", 2, f)
    f = check(leo_int_to_string(7) + "!" == "7!", 3, f)
    io.console.println("extern call inline: " + (f as String))
    return f
