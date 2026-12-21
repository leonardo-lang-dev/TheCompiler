module tests.sdk_json_cast_no_import_test

# Casts through JSON in a module that doesn't import core.json. The type
# checker accepts them (the build bundles core.json for a cast), but until
# 0.6 codegen didn't know `JsonValue` there: core.json was registered only
# by the cast's own generation, after the cast had already been classified
# (compiler/src/codegen.rs, is_json_value_ty), so `p as JsonValue` failed
# with "cast from P to JsonValue not supported". Found keeping a persistent
# agent's handle as a JsonValue from another module (docs/agent-plan.md
# M5). Returns 0, or the first failing check.

import io.console

type P(name: String, n: Int)

type Q(name: String, n: Int)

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
    JsonValue: j = P("a", 2) as JsonValue
    match j as P
        Ok(p: P) =>
            f = check(p.name == "a" and p.n == 2, 1, f)
        Err(e: String) =>
            f = check(false, 1, f)
    match P("b", 3) as Q
        Ok(q: Q) =>
            f = check(q.name == "b" and q.n == 3, 2, f)
        Err(e: String) =>
            f = check(false, 2, f)
    io.console.println("json cast without import: " + (f as String))
    return f
