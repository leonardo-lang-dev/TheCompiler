module core.bytes

import runtime.core.ffi.Bytes as Bytes

public fn from_string(s: String) -> Array(Byte)
    return Bytes.leo_string_to_bytes(s)

public fn to_string(b: Array(Byte)) -> String
    return Bytes.leo_bytes_to_string(b)

# Shared by core.json and net.http (both used to keep their own private
# copy of this exact one-liner) — pure, deterministic, no reason to ever
# be a distribution candidate.
public sync fn is_digit(b: Int) -> Bool
    return b >= 48 and b <= 57
