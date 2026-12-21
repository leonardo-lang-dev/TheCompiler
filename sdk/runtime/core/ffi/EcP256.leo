module runtime.core.ffi.EcP256

public extern sync
    fn leo_ec_p256_keygen() -> Array(Byte)
    fn leo_ec_p256_ecdh(priv_key: Array(Byte), peer_pub: Array(Byte)) -> Array(Byte)
    fn leo_ec_p256_sign(msg: Array(Byte), priv_key: Array(Byte)) -> Array(Byte)
    fn leo_ec_p256_verify(msg: Array(Byte), sig: Array(Byte), pub_key: Array(Byte)) -> Bool
