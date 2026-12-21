module runtime.core.ffi.Bytes

# Raw C bindings for runtime/bytes_ops.c.
# Use core.bytes for the safe, ergonomic API (from_string/to_string).
public extern sync
    fn leo_string_to_bytes(s: String) -> Array(Byte)
    fn leo_bytes_to_string(arr: Array(Byte)) -> String
