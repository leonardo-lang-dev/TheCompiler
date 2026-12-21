module os.random

import runtime.core.ffi.Random as Random

public fn seed(s: Int) -> ()
    return Random.leo_random_seed(s)

public fn int() -> Int
    return Random.leo_random_int()

public fn range(min: Int, max: Int) -> Int
    return Random.leo_random_range(min, max)

public fn float() -> Float
    return Random.leo_random_float()
