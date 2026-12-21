module runtime.core.ffi.Brotli

public extern sync
    fn leo_brotli_compress(data: Array(Byte)) -> Array(Byte)
    fn leo_brotli_decompress(data: Array(Byte)) -> Array(Byte)
