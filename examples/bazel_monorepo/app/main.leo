module examples.app.main

import examples.greeter
import examples.mathutils
import io.console

sync fn run() -> Int
    String: msg = examples.greeter.greet("Bazel")
    Int: n = examples.mathutils.double(21)
    io.console.println(msg)
    io.console.println("double(21) = " + (n as String))
    return 0
