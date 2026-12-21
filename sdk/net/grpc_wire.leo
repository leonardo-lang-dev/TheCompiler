# net.grpc_wire — gRPC's own message framing: the 5-byte
# compression-flag+length prefix wrapped around each Protobuf message
# inside an HTTP/2 DATA frame (https://grpc.io/docs/guides/wire.html).
# Pure, no I/O, no knowledge of any particular gRPC service's own
# message schemas — those live in whichever module actually defines
# them (e.g. `gcp.pubsub.grpc_wire`'s `StreamingPullRequest`/
# `StreamingPullResponse`, or a `callable`-fn's own synthesized request/
# response, per `docs/grpc-callable-design.md`), each built on top of
# `core.protobuf`'s wire codec and this module's framing.
#
# Extracted out of `gcp.pubsub.grpc_wire` (originally built for that
# package's own `StreamingPull` work) once a second, unrelated consumer
# needed the exact same framing with none of the Pub/Sub-specific
# message types — see `docs/grpc-callable-design.md` §3.2/§4/§8 and
# `docs/status.md`'s entry on pulling `core.protobuf`/`gcp.pubsub.
# grpc_wire` into this branch. Byte-for-byte identical behavior to the
# original, not a rewrite.
module net.grpc_wire

import core.binary

public type GrpcWireError(message: String)

# ── gRPC message framing (5-byte header: 1-byte compression flag, never
# supported here — this module never compresses individual messages —
# + 4-byte BIG-ENDIAN length prefix, per the gRPC wire spec). Note the
# endianness contrast with core.protobuf's own fixed32/fixed64, which
# are little-endian per the PROTOBUF spec — this is a genuinely
# different wire format (gRPC's own framing, not a Protobuf field), so
# core.binary.leo's big-endian pack_u32/unpack_u32 is the CORRECT choice
# here, not a mismatch. ───────────────────────────────────────────────

public fn encode_grpc_message(payload: Array(Byte)) -> Array(Byte)
    Array(Byte): header = [0 as Byte]
    return header.concat(core.binary.pack_u32(payload.len())).concat(payload)

public type DecodedGrpcFrame(payload: Array(Byte), next_offset: Int)

# Returns Ok(None) when fewer bytes are buffered than a full frame needs
# (a real, expected case for a byte stream arriving in arbitrary-sized
# HTTP/2 DATA chunks — the caller's read loop should buffer more and
# retry, not treat this as an error) — Ok(Some(...)) for a genuine full
# frame, Err only for an actual protocol violation (e.g. a set
# compression flag, which this module doesn't support decompressing).
public fn decode_grpc_frame(data: Array(Byte), offset: Int) -> Result(Option(DecodedGrpcFrame))
    match offset + 5 > data.len()
        true => return Ok(None)
        false => ()
    Int: compressed = data.get(offset) as Int
    match compressed != 0
        true => return Err(GrpcWireError(message: "decode_grpc_frame: compressed gRPC messages not supported"))
        false => ()
    Int: len = core.binary.unpack_u32(data, offset + 1)
    Int: payload_start = offset + 5
    Int: payload_end = payload_start + len
    match payload_end > data.len()
        true => return Ok(None)
        false => ()
    return Ok(Some(DecodedGrpcFrame(data.copy(payload_start, payload_end), payload_end)))
