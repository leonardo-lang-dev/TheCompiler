module runtime.core.ffi.AesGcm

public extern sync
    fn leo_secure_random_bytes(n: Int) -> Array(Byte)
    fn leo_aes128gcm_encrypt(plaintext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    fn leo_aes128gcm_decrypt(ciphertext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    fn leo_aes256gcm_encrypt(plaintext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    fn leo_aes256gcm_decrypt(ciphertext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
