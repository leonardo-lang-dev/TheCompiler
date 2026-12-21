module runtime.core.ffi.Zlib

public extern sync
    fn leo_zlib_compress(data: Array(Byte)) -> Array(Byte)
    fn leo_zlib_decompress(data: Array(Byte)) -> Array(Byte)
