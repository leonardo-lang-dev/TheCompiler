# core.compress — wire-format compression, built on zlib (one-shot API,
# nothing fancy: no streaming, no dictionaries, default level). See
# docs/distributed-scheduler-architecture.md §4.3.
#
# compress/decompress below are the CLUSTER WIRE format only: RFC 1950
# zlib framing wrapped in a bespoke, non-standard 4-byte length prefix
# leo_zlib_compress itself invents (runtime/zlib_ops.c) — not spec-
# compliant zlib, and not gzip. gzip/gunzip are a DIFFERENT, separate
# codec (real RFC 1952 gzip framing, runtime/gzip_ops.c) for HTTP
# `Content-Encoding: gzip` (net.http_server.maybe_gzip, docs/status.md's
# "PWA support" writeup) — deliberately different function names so
# nothing can accidentally cross-call the wrong one; the two are not
# interchangeable and never produce/consume each other's output. brotli/
# unbrotli are a third, equally separate codec (runtime/brotli_ops.c,
# libbrotlienc/libbrotlidec) for `Content-Encoding: br` — same HTTP-asset
# use case as gzip/gunzip, offered alongside it (smaller output, wider
# modern-client preference) rather than replacing it; the two never
# produce/consume each other's bytes either.
module core.compress

import runtime.core.ffi.Zlib as Zlib
import runtime.core.ffi.Gzip as Gzip
import runtime.core.ffi.Brotli as Brotli

public sync fn compress(data: Array(Byte)) -> Array(Byte)
    return Zlib.leo_zlib_compress(data)

public sync fn decompress(data: Array(Byte)) -> Array(Byte)
    return Zlib.leo_zlib_decompress(data)

public sync fn gzip(data: Array(Byte)) -> Array(Byte)
    return Gzip.leo_gzip_compress(data)

public sync fn gunzip(data: Array(Byte)) -> Array(Byte)
    return Gzip.leo_gzip_decompress(data)

public sync fn brotli(data: Array(Byte)) -> Array(Byte)
    return Brotli.leo_brotli_compress(data)

public sync fn unbrotli(data: Array(Byte)) -> Array(Byte)
    return Brotli.leo_brotli_decompress(data)
