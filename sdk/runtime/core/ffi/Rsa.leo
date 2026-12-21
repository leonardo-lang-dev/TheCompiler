module runtime.core.ffi.Rsa

public extern sync
    fn leo_rsa_generate_private_key_pem() -> Array(Byte)
    fn leo_rsa_public_key_from_private_pem(priv_pem: Array(Byte)) -> Array(Byte)
    fn leo_rsa_sign_rs256(msg: Array(Byte), priv_pem: Array(Byte)) -> Array(Byte)
    fn leo_rsa_verify_rs256(msg: Array(Byte), sig: Array(Byte), pub_pem: Array(Byte)) -> Bool
