# crypto.pbkdf2 — PBKDF2 (RFC 8018 §5.2), written in pure Leonardo on top
# of crypto.hmac.hmac_sha256 as its PRF. Same "genuinely generic, not
# built for one specific caller" shape as crypto.hkdf — used here to
# unblock SCRAM-SHA-256's Hi() function (RFC 5802 §2.2), but not
# SCRAM-specific in any way: any PBKDF2-HMAC-SHA256 consumer can use it
# directly.
module crypto.pbkdf2

import core.binary
import crypto.hmac

const Int: HASH_LEN = 32

# PBKDF2-HMAC-SHA256(password, salt, iterations, dk_len) — derives a
# dk_len-byte key. `iterations` must be >= 1 (RFC 8018 has no defined
# behavior for 0; callers are expected to pass a real iteration count,
# same as every other primitive here trusts its caller at the FFI/SDK
# boundary rather than re-validating).
public fn pbkdf2_hmac_sha256(password: Array(Byte), salt: Array(Byte), iterations: Int, dk_len: Int) -> Array(Byte)
    Array(Byte): dk = []
    Int: block_index = 1
    loop
        match dk.len() >= dk_len
            true => break
            false =>
                Array(Byte): block = derive_block(password, salt, iterations, block_index)
                dk = dk.concat(block)
                block_index = block_index + 1
    return dk.copy(0, dk_len)

# F(P, S, c, i) — one dk_len-independent HASH_LEN-byte block: U_1 xor
# U_2 xor ... xor U_c, where U_1 = PRF(P, S || INT(i)) and
# U_j = PRF(P, U_(j-1)) for j > 1.
fn derive_block(password: Array(Byte), salt: Array(Byte), iterations: Int, block_index: Int) -> Array(Byte)
    # `salt` is a caller-shared parameter, reused on every call from the
    # loop in pbkdf2_hmac_sha256 above — .concat() mutates its RECEIVER
    # (the codegen array-concat ownership bug fixed elsewhere in this
    # codebase), so `salt` must never be the receiver. Building a fresh
    # local (`salt_with_index`) as the receiver and using `salt` only as
    # the argument keeps this call safe across repeated invocations —
    # verified by tests/sdk_pbkdf2_test.leo's own repeated-call check.
    Array(Byte): salt_with_index = []
    salt_with_index = salt_with_index.concat(salt)
    salt_with_index = salt_with_index.concat(core.binary.pack_u32(block_index))
    Array(Byte): u = crypto.hmac.hmac_sha256(password, salt_with_index)
    Array(Byte): result = u.copy(0, u.len())
    Int: j = 2
    loop
        match j > iterations
            true => break
            false =>
                u = crypto.hmac.hmac_sha256(password, u)
                result = xor_bytes(result, u)
                j = j + 1
    return result

fn xor_bytes(a: Array(Byte), b: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = a.len()
    loop
        match i >= n
            true => break
            false =>
                Int: ab = a.get(i) as Int
                Int: bb = b.get(i) as Int
                out.append((ab ^ bb) as Byte)
                i = i + 1
    return out
