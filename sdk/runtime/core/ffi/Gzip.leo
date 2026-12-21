module runtime.core.ffi.Gzip

public extern sync
    fn leo_gzip_compress(data: Array(Byte)) -> Array(Byte)
    fn leo_gzip_decompress(data: Array(Byte)) -> Array(Byte)
