module runtime.core.ffi.Random

# Raw C bindings for runtime/random_ops.c.
# Use os.random for the safe, ergonomic API.
public extern sync
    fn leo_random_seed(seed: Int) -> ()
    fn leo_random_int() -> Int
    fn leo_random_range(min: Int, max: Int) -> Int
    fn leo_random_float() -> Float
