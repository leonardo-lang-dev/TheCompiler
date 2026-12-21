module io.console

import runtime.core.ffi.Console as Console

public fn print(s: String) -> ()
    Console.leo_print(s)
    return ()

public fn println(s: String) -> ()
    Console.leo_print(s + "\n")
    return ()

public fn eprint(s: String) -> ()
    Console.leo_eprint(s)
    return ()

public fn eprintln(s: String) -> ()
    Console.leo_eprint(s + "\n")
    return ()

public fn read_line() -> Option(String)
    String: line = ""
    match Console.leo_read_line(&line)
        true  => Some(line)
        false => None
