module runtime.core.ffi.Bits

# Raw C bindings for runtime/bit_ops.c.
# Use HashMap(K, V) from core.datatype.HashMap for the safe, high-level map API.

public extern sync
    fn leo_popcount(x: Int) -> Int
    fn leo_hash_int(x: Int) -> Int
    fn leo_hash_str(s: String) -> Int
