# core.protobuf — a minimal Protocol Buffers binary wire-format codec,
# written in pure Leonardo. Built for gcp.pubsub's StreamingPull (Pub/Sub's
# real-time receive method is gRPC-only — see docs/gcp-pubsub-design.md's
# own "StreamingPull" section), general-purpose enough for any future
# hand-coded protobuf message.
#
# Scope: varint (LEB128), fixed32/fixed64 (little-endian — NOT the same
# byte order as core.binary.leo's pack_u32/pack_u64, which are big-endian
# network byte order; do not mix the two up, they serve different wire
# formats even though both produce 4/8-byte integers), length-delimited
# (string/bytes/embedded messages), and tag (field_number/wire_type)
# encode+decode. No `.proto` parser, no code generation, no support for
# groups (wire types 3/4 — deprecated in protobuf itself, unused by any
# modern message including Pub/Sub's) — hand-write each message's own
# encode/decode against a schema pulled from the real `.proto` source
# (see gcp.pubsub's own wire-schema module for the pattern), the same
# "hand-coded, not generated" approach docs/gcp-firestore-design.md's own
# "Real-time Listen" investigation already anticipated for this exact
# gap.
#
# `encode_varint` takes only non-negative values — every field this SDK
# needs a varint for (message counts, ack deadlines, delivery attempts,
# Timestamp seconds/nanos) is always non-negative in practice. Real
# protobuf's own negative-int64 encoding (always exactly 10 bytes,
# sign-extended two's complement) is out of scope here, not silently
# mishandled: Leonardo's `>>` is an ARITHMETIC shift (sign-extending),
# so a naive "loop until value == 0" never terminates for a negative
# input — this is a real, deliberate precondition, not an oversight.
module core.protobuf

import core.bytes

public const Int: WIRE_VARINT = 0
public const Int: WIRE_FIXED64 = 1
public const Int: WIRE_LENGTH_DELIMITED = 2
public const Int: WIRE_FIXED32 = 5

public type ProtoError(message: String)

# ── Varint (LEB128) ──────────────────────────────────────────────────────

public sync fn encode_varint(value: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: v = value
    loop
        match v < 128
            true =>
                out.append(v as Byte)
                break
            false =>
                out.append(((v & 127) | 128) as Byte)
                v = v >> 7
    return out

public type DecodedVarint(value: Int, next_offset: Int)

public sync fn decode_varint(data: Array(Byte), offset: Int) -> Result(DecodedVarint)
    Int: value = 0
    Int: shift = 0
    Int: pos = offset
    loop
        match pos >= data.len()
            true => return Err(ProtoError(message: "decode_varint: truncated input"))
            false => ()
        Int: b = data.get(pos) as Int
        value = value | ((b & 127) << shift)
        pos = pos + 1
        match (b & 128) == 0
            true => return Ok(DecodedVarint(value, pos))
            false => ()
        shift = shift + 7
        match shift >= 64
            true => return Err(ProtoError(message: "decode_varint: varint too long (over 64 bits)"))
            false => ()

# ── Zigzag varint (protobuf's "sint64" convention) ───────────────────────
# encode_varint/decode_varint above are non-negative-only by this
# module's own design (see the header comment) — this is the companion
# that DOES handle negative values, by mapping small-magnitude signed
# values (both positive and negative) onto small-magnitude unsigned
# varints rather than sign-extending to a full 10-byte varint. This is
# the SAME wire convention the compiler's `callable`/`.__pb_wire` bridge
# already uses at the C level for every `Int`-typed parameter/return
# value (`leo_pb_encode_svarint`/`leo_pb_decode_svarint`,
# runtime/pb_ops.c) — exposed here so hand-written Leonardo code (the
# REST gateway's JSON<->Protobuf translation, docs/rest-callable-
# design.md §6, which has no compiler-generated codec to lean on the way
# gRPC's `.__pb_invoke_request`/`.__pb_wire` do) can produce/consume
# wire-compatible bytes for those same `Int` fields — not a duplicate
# concept, the one place outside the compiler that needs to match its
# exact wire format.
#
# zigzag_encode(n) = n>=0 ? 2n : -2n-1; zigzag_decode is its exact
# inverse. Equivalent to the bit-trick form runtime/pb_ops.c uses
# ((v << 1) ^ (v >> 63) for encode, (raw >> 1) ^ -(raw & 1) for decode)
# but written arithmetically here rather than relying on `>>`'s
# sign-extension behavior for a negative left operand.
public sync fn encode_svarint(value: Int) -> Array(Byte)
    Int: zigzag = when
        value >= 0 => value * 2
        _ => (value * -2) - 1
    return encode_varint(zigzag)

public sync fn decode_svarint(data: Array(Byte), offset: Int) -> Result(DecodedVarint)
    DecodedVarint: dv = decode_varint(data, offset) bail fn(e: ProtoError) => e
    Int: value = when
        dv.value % 2 == 0 => dv.value / 2
        _ => ((dv.value + 1) / 2) * -1
    return Ok(DecodedVarint(value, dv.next_offset))

public sync fn encode_svarint_field(field_number: Int, value: Int) -> Array(Byte)
    return encode_tag(field_number, WIRE_VARINT).concat(encode_svarint(value))

# ── Tag: (field_number << 3) | wire_type, itself a varint ───────────────

public sync fn encode_tag(field_number: Int, wire_type: Int) -> Array(Byte)
    return encode_varint((field_number << 3) | wire_type)

public type DecodedTag(field_number: Int, wire_type: Int, next_offset: Int)

public sync fn decode_tag(data: Array(Byte), offset: Int) -> Result(DecodedTag)
    DecodedVarint: dv = decode_varint(data, offset) bail fn(e: ProtoError) => e
    return Ok(DecodedTag(dv.value >> 3, dv.value & 7, dv.next_offset))

# ── fixed32 / fixed64 — LITTLE-endian, per the protobuf spec (unlike
# core.binary.leo's own pack_u32/pack_u64, which are big-endian network
# byte order for a completely different set of wire formats — see this
# module's own header comment). ──────────────────────────────────────────

public sync fn encode_fixed32(value: Int) -> Array(Byte)
    Array(Byte): out = []
    out.append((value & 255) as Byte)
    out.append(((value >> 8) & 255) as Byte)
    out.append(((value >> 16) & 255) as Byte)
    out.append(((value >> 24) & 255) as Byte)
    return out

public type DecodedFixed32(value: Int, next_offset: Int)

public sync fn decode_fixed32(data: Array(Byte), offset: Int) -> Result(DecodedFixed32)
    match offset + 4 > data.len()
        true => return Err(ProtoError(message: "decode_fixed32: truncated input"))
        false => ()
    Int: b0 = data.get(offset) as Int
    Int: b1 = data.get(offset + 1) as Int
    Int: b2 = data.get(offset + 2) as Int
    Int: b3 = data.get(offset + 3) as Int
    Int: value = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    return Ok(DecodedFixed32(value, offset + 4))

public sync fn encode_fixed64(value: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= 8
            true => break
            false =>
                out.append(((value >> (i * 8)) & 255) as Byte)
                i = i + 1
    return out

public type DecodedFixed64(value: Int, next_offset: Int)

public sync fn decode_fixed64(data: Array(Byte), offset: Int) -> Result(DecodedFixed64)
    match offset + 8 > data.len()
        true => return Err(ProtoError(message: "decode_fixed64: truncated input"))
        false => ()
    Int: value = 0
    Int: i = 7
    loop
        match i < 0
            true => break
            false =>
                value = (value << 8) | (data.get(offset + i) as Int)
                i = i - 1
    return Ok(DecodedFixed64(value, offset + 8))

# ── Length-delimited: varint(len) + payload bytes ────────────────────────

public sync fn encode_length_delimited(payload: Array(Byte)) -> Array(Byte)
    return encode_varint(payload.len()).concat(payload)

public type DecodedBytes(value: Array(Byte), next_offset: Int)

public sync fn decode_length_delimited(data: Array(Byte), offset: Int) -> Result(DecodedBytes)
    DecodedVarint: len_dv = decode_varint(data, offset) bail fn(e: ProtoError) => e
    Int: end = len_dv.next_offset + len_dv.value
    match end > data.len() or len_dv.value < 0
        true => return Err(ProtoError(message: "decode_length_delimited: length exceeds remaining input"))
        false => ()
    return Ok(DecodedBytes(data.copy(len_dv.next_offset, end), end))

# ── Whole-field convenience wrappers (tag + payload in one call) ─────────

public sync fn encode_varint_field(field_number: Int, value: Int) -> Array(Byte)
    return encode_tag(field_number, WIRE_VARINT).concat(encode_varint(value))

public sync fn encode_bool_field(field_number: Int, value: Bool) -> Array(Byte)
    Int: v = when
        value => 1
        _ => 0
    return encode_varint_field(field_number, v)

public sync fn encode_bytes_field(field_number: Int, value: Array(Byte)) -> Array(Byte)
    return encode_tag(field_number, WIRE_LENGTH_DELIMITED).concat(encode_length_delimited(value))

public sync fn encode_string_field(field_number: Int, value: String) -> Array(Byte)
    return encode_bytes_field(field_number, core.bytes.from_string(value))

# Embeds an already-encoded sub-message's bytes as a length-delimited
# field — protobuf's own "embedded message" wire representation is
# identical to a plain bytes field, just with message-typed content
# instead of arbitrary bytes.
public sync fn encode_message_field(field_number: Int, encoded_submessage: Array(Byte)) -> Array(Byte)
    return encode_bytes_field(field_number, encoded_submessage)

# ── Skip an unknown/unhandled field's payload during decode — forward
# compatibility: a hand-coded message schema only decodes the fields it
# actually needs (see gcp.pubsub's own wire-schema module), and any other
# field present on the wire must still be skipped correctly to find the
# NEXT field's tag, not treated as a decode error. ────────────────────────

public sync fn skip_field(data: Array(Byte), offset: Int, wire_type: Int) -> Result(Int)
    match wire_type
        0 =>
            DecodedVarint: dv = decode_varint(data, offset) bail fn(e: ProtoError) => e
            return Ok(dv.next_offset)
        1 =>
            match offset + 8 > data.len()
                true => return Err(ProtoError(message: "skip_field: truncated fixed64"))
                false => return Ok(offset + 8)
        2 =>
            DecodedBytes: db = decode_length_delimited(data, offset) bail fn(e: ProtoError) => e
            return Ok(db.next_offset)
        5 =>
            match offset + 4 > data.len()
                true => return Err(ProtoError(message: "skip_field: truncated fixed32"))
                false => return Ok(offset + 4)
        _ => return Err(ProtoError(message: "skip_field: unsupported wire type " + (wire_type as String) + " (groups, wire types 3/4, are not supported — deprecated in protobuf itself)"))
