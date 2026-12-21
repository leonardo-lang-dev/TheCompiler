# net.http2_frame — HTTP/2 binary framing (RFC 9113 §4-§6).
#
# Pure byte<->struct marshaling only — no socket I/O (net.http2, the
# connection layer built on top of this, owns reading exactly `length`
# bytes off a TcpConnection/TlsConnection once the 9-byte frame header
# reveals how many; that loop needs the connection abstraction this
# module deliberately has no dependency on).
#
# Scope: DATA, HEADERS, CONTINUATION, SETTINGS, WINDOW_UPDATE,
# RST_STREAM, GOAWAY, PING — every frame type an HTTP/2 request/response
# exchange needs. PRIORITY and PUSH_PROMISE are deliberately not built:
# RFC 9113 §5.3.2 itself now discourages PRIORITY ("senders MUST NOT
# emit... "), and PUSH_PROMISE is disabled or unsupported by every major
# browser today. Both are still valid to RECEIVE from a legacy peer —
# net.http2's connection layer skips any unrecognized/unimplemented
# frame type using the length this module already decoded, RFC 9113
# §4.1's own required behavior for extension/unknown frame types either
# way.
module net.http2_frame

import core.binary

type Http2Error(message: String)

# ── Frame type + flag constants (RFC 9113 §6, §11.2) ──────────────────────

public const Int: FRAME_DATA = 0
public const Int: FRAME_HEADERS = 1
public const Int: FRAME_PRIORITY = 2
public const Int: FRAME_RST_STREAM = 3
public const Int: FRAME_SETTINGS = 4
public const Int: FRAME_PUSH_PROMISE = 5
public const Int: FRAME_PING = 6
public const Int: FRAME_GOAWAY = 7
public const Int: FRAME_WINDOW_UPDATE = 8
public const Int: FRAME_CONTINUATION = 9

# Bit values shared across frame types that use them — the flags byte's
# meaning is always frame-type-scoped (e.g. bit 0x1 is END_STREAM on
# DATA/HEADERS but ACK on SETTINGS/PING), never global.
public const Int: FLAG_END_STREAM = 1
public const Int: FLAG_ACK = 1
public const Int: FLAG_END_HEADERS = 4
public const Int: FLAG_PADDED = 8
public const Int: FLAG_PRIORITY = 32

# RFC 9113 §6.5.2 SETTINGS identifiers.
public const Int: SETTINGS_HEADER_TABLE_SIZE = 1
public const Int: SETTINGS_ENABLE_PUSH = 2
public const Int: SETTINGS_MAX_CONCURRENT_STREAMS = 3
public const Int: SETTINGS_INITIAL_WINDOW_SIZE = 4
public const Int: SETTINGS_MAX_FRAME_SIZE = 5
public const Int: SETTINGS_MAX_HEADER_LIST_SIZE = 6

# RFC 9113 §7 error codes (the ones this SDK's server actually emits).
public const Int: ERR_NO_ERROR = 0
public const Int: ERR_PROTOCOL_ERROR = 1
public const Int: ERR_INTERNAL_ERROR = 2
public const Int: ERR_FLOW_CONTROL_ERROR = 3
public const Int: ERR_FRAME_SIZE_ERROR = 6
public const Int: ERR_COMPRESSION_ERROR = 9

public const Int: DEFAULT_MAX_FRAME_SIZE = 16384
public const Int: MAX_FRAME_SIZE_UPPER_BOUND = 16777215

# ── Frame header (RFC 9113 §4.1): 9 bytes, length(24)+type(8)+flags(8)+R(1)+stream_id(31) ──

type FrameHeader(length: Int, frame_type: Int, flags: Int, stream_id: Int)

public fn pack_frame_header(h: FrameHeader) -> Array(Byte)
    Array(Byte): out = core.binary.pack_u24(h.length)
    out.append(h.frame_type as Byte)
    out.append(h.flags as Byte)
    return out.concat(core.binary.pack_u32(h.stream_id & 2147483647))

type DecodedFrameHeader(header: FrameHeader, next_offset: Int)

public fn unpack_frame_header(data: Array(Byte), offset: Int) -> Result(DecodedFrameHeader)
    match offset + 9 > data.len()
        true => return Err(Http2Error("truncated frame header"))
        false => ()
    Int: length = core.binary.unpack_u24(data, offset)
    Int: frame_type = data.get(offset + 3) as Int
    Int: flags = data.get(offset + 4) as Int
    # Top bit of the stream-id word is reserved — RFC 9113 §4.1 requires
    # it be ignored on receipt, never treated as protocol-error.
    Int: stream_id = core.binary.unpack_u32(data, offset + 5) & 2147483647
    return Ok(DecodedFrameHeader(FrameHeader(length, frame_type, flags, stream_id), offset + 9))

# A complete frame: header plus exactly `header.length` payload bytes —
# net.http2's read loop is what actually collects those from the wire
# (reads the fixed 9-byte header first, then exactly `length` more).
public fn pack_frame(frame_type: Int, flags: Int, stream_id: Int, payload: Array(Byte)) -> Array(Byte)
    FrameHeader: h = FrameHeader(payload.len(), frame_type, flags, stream_id)
    Array(Byte): out = pack_frame_header(h)
    return out.concat(payload)

# ── DATA / HEADERS padding (RFC 9113 §6.1, §6.2) ──────────────────────────
#
# Only ever needed on the DECODE side: this SDK's own encoder never
# pads or prioritizes its own outgoing frames (both are optional sender
# features, never required of a compliant server) — see
# parse_headers_payload's own comment for why that keeps the encoder
# simpler without sacrificing interop.

fn strip_padding(payload: Array(Byte), flags: Int) -> Result(Array(Byte))
    match (flags & FLAG_PADDED) == 0
        true => return Ok(payload)
        false => ()
    match payload.len() < 1
        true => return Err(Http2Error("PADDED flag set but payload is empty"))
        false => ()
    Int: pad_len = payload.get(0) as Int
    match pad_len + 1 > payload.len()
        true => return Err(Http2Error("padding length exceeds payload size"))
        false => ()
    return Ok(payload.copy(1, payload.len() - pad_len))

public fn parse_data_payload(payload: Array(Byte), flags: Int) -> Result(Array(Byte))
    return strip_padding(payload, flags)

# Returns the header block fragment only — padding already stripped,
# and the optional 5-byte stream-dependency+weight prefix (present when
# FLAG_PRIORITY is set) skipped too, since RFC 9113 §5.3.2 permits (and
# most modern implementations do) ignoring priority signaling entirely.
public fn parse_headers_payload(payload: Array(Byte), flags: Int) -> Result(Array(Byte))
    Array(Byte): unpadded = strip_padding(payload, flags) bail
    match (flags & FLAG_PRIORITY) == FLAG_PRIORITY
        true =>
            match unpadded.len() < 5
                true => return Err(Http2Error("PRIORITY flag set but payload too short"))
                false => ()
            return Ok(unpadded.copy(5, unpadded.len()))
        false =>
            return Ok(unpadded)

# ── SETTINGS (RFC 9113 §6.5): a sequence of (16-bit id, 32-bit value) pairs ──

public type Setting(id: Int, value: Int)

public fn pack_settings_payload(settings: Array(Setting)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= settings.len()
            true => break
            false => ()
        Setting: s = settings.get(i)
        out = out.concat(core.binary.pack_u16(s.id))
        out = out.concat(core.binary.pack_u32(s.value))
        i = i + 1
    return out

public fn decode_settings_payload(data: Array(Byte)) -> Result(Array(Setting))
    match data.len() % 6 != 0
        true => return Err(Http2Error("SETTINGS payload length is not a multiple of 6"))
        false => ()
    Array(Setting): out = []
    Int: pos = 0
    loop
        match pos >= data.len()
            true => break
            false => ()
        Int: id = core.binary.unpack_u16(data, pos)
        Int: value = core.binary.unpack_u32(data, pos + 2)
        out.append(Setting(id, value))
        pos = pos + 6
    return Ok(out)

# ── WINDOW_UPDATE (RFC 9113 §6.9): 32-bit increment, top bit reserved ─────

public fn pack_window_update_payload(increment: Int) -> Array(Byte)
    return core.binary.pack_u32(increment & 2147483647)

public fn decode_window_update_payload(data: Array(Byte)) -> Result(Int)
    match data.len() != 4
        true => return Err(Http2Error("WINDOW_UPDATE payload must be exactly 4 bytes"))
        false => ()
    return Ok(core.binary.unpack_u32(data, 0) & 2147483647)

# ── RST_STREAM (RFC 9113 §6.4): 32-bit error code ─────────────────────────

public fn pack_rst_stream_payload(error_code: Int) -> Array(Byte)
    return core.binary.pack_u32(error_code)

public fn decode_rst_stream_payload(data: Array(Byte)) -> Result(Int)
    match data.len() != 4
        true => return Err(Http2Error("RST_STREAM payload must be exactly 4 bytes"))
        false => ()
    return Ok(core.binary.unpack_u32(data, 0))

# ── GOAWAY (RFC 9113 §6.8): last_stream_id(31) + error_code(32) + debug data ──

public type GoAway(last_stream_id: Int, error_code: Int, debug_data: Array(Byte))

public fn pack_goaway_payload(g: GoAway) -> Array(Byte)
    Array(Byte): out = core.binary.pack_u32(g.last_stream_id & 2147483647)
    out = out.concat(core.binary.pack_u32(g.error_code))
    return out.concat(g.debug_data)

public fn decode_goaway_payload(data: Array(Byte)) -> Result(GoAway)
    match data.len() < 8
        true => return Err(Http2Error("GOAWAY payload shorter than the mandatory 8 bytes"))
        false => ()
    Int: last_stream_id = core.binary.unpack_u32(data, 0) & 2147483647
    Int: error_code = core.binary.unpack_u32(data, 4)
    Array(Byte): debug_data = data.copy(8, data.len())
    return Ok(GoAway(last_stream_id, error_code, debug_data))

# ── PING (RFC 9113 §6.7): exactly 8 opaque bytes, echoed back verbatim ────

public fn validate_ping_payload(data: Array(Byte)) -> Result(Array(Byte))
    match data.len() != 8
        true => return Err(Http2Error("PING payload must be exactly 8 bytes"))
        false => ()
    return Ok(data)
