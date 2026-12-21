module runtime.core.ffi.Time

# Raw C bindings for runtime/time_ops.c.
# Use os.time for the safe, ergonomic API.
public extern sync
    fn leo_time_now_millis() -> Int
    fn leo_time_monotonic_millis() -> Int
    fn leo_sleep_millis(ms: Int) -> ()
