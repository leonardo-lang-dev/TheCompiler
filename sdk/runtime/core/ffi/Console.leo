module runtime.core.ffi.Console

# Raw C bindings for runtime/io_ops.c.
# Use io.console for the safe, ergonomic API (print/println/read_line).
public extern sync
    fn leo_print(s: String) -> Int
    fn leo_eprint(s: String) -> Int
    fn leo_read_line(out_line: *String) -> Bool
