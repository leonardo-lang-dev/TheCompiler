module tests.sdk_qualified_constructor_test

# A module-qualified constructor of another module's `type`,
# `net.http.HttpHeader(...)`. The type checker accepted it, but codegen
# looked for a FUNCTION named HttpHeader in net.http and failed with a
# bogus E012 "add 'import net.http'" (compiler/src/codegen.rs, the
# cross-module branch of the method-call path). Found writing the REST
# gateway's session headers (docs/agent-plan.md M7). Returns 0, or the
# first failing check.

import io.console
import net.http

fn run() -> Int
    HttpHeader: h = net.http.HttpHeader("X-Leo-Session", "abc")
    HttpResponse: r = net.http.HttpResponse(200, [h], [])
    Int: f = 0
    match h.name == "X-Leo-Session" and h.value == "abc"
        true => ()
        false =>
            f = 1
    match f == 0 and r.status == 200 and r.headers.len() == 1
        true => ()
        false =>
            f = 2
    io.console.println("qualified constructor: " + (f as String))
    return f
