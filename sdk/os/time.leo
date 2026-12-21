module os.time

import runtime.core.ffi.Time as Time

public fn now_millis() -> Int
    return Time.leo_time_now_millis()

public fn monotonic_millis() -> Int
    return Time.leo_time_monotonic_millis()

public fn sleep_millis(ms: Int) -> ()
    return Time.leo_sleep_millis(ms)
