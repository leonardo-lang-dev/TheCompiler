module runtime.core.ffi.Ed25519

public extern sync
    fn leo_ed25519_keygen() -> Array(Byte)
    fn leo_ed25519_sign(msg: Array(Byte), priv_key: Array(Byte)) -> Array(Byte)
    fn leo_ed25519_verify(msg: Array(Byte), sig: Array(Byte), pub_key: Array(Byte)) -> Bool
