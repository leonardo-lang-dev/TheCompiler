# db.postgres.message — PostgreSQL frontend/backend protocol v3 wire
# framing (https://www.postgresql.org/docs/current/protocol-message-formats.html).
# Pure marshaling, no socket I/O at all — mirrors sdk/net/http2_frame.leo's
# own shape exactly. Built on core.binary's existing big-endian pack/
# unpack primitives.
#
# Scope (v1, see packages/postgres/README.md for the full list): only the
# messages the Extended Query Protocol flow needs. No COPY protocol
# messages, no NotificationResponse (LISTEN/NOTIFY), no Simple Query
# protocol ('Q') — db.postgres.postgres uses Parse/Bind/Describe/Execute/
# Sync for every query, parameterized or not (see that module's own doc
# comment for why).
module db.postgres.message

import core.binary
import core.bytes
import core.strings

# ── Null-terminated strings ─────────────────────────────────────────────
#
# Postgres's wire format is full of these, and "\0" string literals are
# unusable in this runtime — a "\0" literal silently has length 0
# (confirmed: sdk/net/http_server.leo's own is_safe_relative_path doc
# comment, "a '\0' string literal has length 0 in this runtime... found
# while building this"). read_cstring below byte-scans the raw
# Array(Byte) for a literal 0, never routes through a String round-trip
# with an embedded NUL.
type CStringResult(value: String, next_offset: Int)

fn read_cstring(data: Array(Byte), offset: Int) -> CStringResult
    Int: i = offset
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false =>
                match (data.get(i) as Int) == 0
                    true => break
                    false =>
                        i = i + 1
    String: value = core.bytes.to_string(data.copy(offset, i))
    return CStringResult(value: value, next_offset: i + 1)

# ── Generic message envelope ────────────────────────────────────────────

# Every backend message except the very first byte of a connection is
# `tag (1 byte) + length (Int32, self-inclusive of the length field but
# NOT the tag byte) + body (length - 4 bytes)`. The caller (db.postgres.
# postgres, which owns the actual socket reads) reads the fixed 5-byte
# header first via this, then reads exactly `length - 4` more bytes and
# hands them to the matching parse_* function below.
public type BackendMessageHeader(tag: Int, length: Int)

public fn parse_backend_message_header(header: Array(Byte)) -> BackendMessageHeader
    Int: tag = header.get(0) as Int
    Int: length = core.binary.unpack_u32(header, 1)
    return BackendMessageHeader(tag: tag, length: length)

# Frontend message envelope: tag byte + Int32 length (self-inclusive,
# covers the length field itself plus body, never the tag byte) + body.
fn build_tagged_message(tag: Byte, body: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    out.append(tag)
    out = out.concat(core.binary.pack_u32(body.len() + 4))
    out = out.concat(body)
    return out

# ── Backend message tags ─────────────────────────────────────────────────

public const Int: BE_AUTHENTICATION = 82        # 'R'
public const Int: BE_PARAMETER_STATUS = 83      # 'S'
public const Int: BE_BACKEND_KEY_DATA = 75      # 'K'
public const Int: BE_READY_FOR_QUERY = 90       # 'Z'
public const Int: BE_ROW_DESCRIPTION = 84       # 'T'
public const Int: BE_DATA_ROW = 68              # 'D'
public const Int: BE_COMMAND_COMPLETE = 67      # 'C'
public const Int: BE_EMPTY_QUERY_RESPONSE = 73  # 'I'
public const Int: BE_ERROR_RESPONSE = 69        # 'E'
public const Int: BE_NOTICE_RESPONSE = 78       # 'N'
public const Int: BE_PARSE_COMPLETE = 49        # '1'
public const Int: BE_BIND_COMPLETE = 50         # '2'
public const Int: BE_NO_DATA = 110              # 'n'
public const Int: BE_PORTAL_SUSPENDED = 115     # 's'

public const Int: AUTH_OK = 0
public const Int: AUTH_CLEARTEXT = 3
public const Int: AUTH_MD5 = 5
public const Int: AUTH_SASL = 10
public const Int: AUTH_SASL_CONTINUE = 11
public const Int: AUTH_SASL_FINAL = 12

# ── AuthenticationXXX ────────────────────────────────────────────────────

public type AuthMessage(code: Int, data: Array(Byte))

public fn parse_authentication_message(body: Array(Byte)) -> AuthMessage
    Int: code = core.binary.unpack_u32(body, 0)
    Array(Byte): data = body.copy(4, body.len())
    return AuthMessage(code: code, data: data)

# ── ParameterStatus ───────────────────────────────────────────────────────

public type ParameterStatusMsg(name: String, value: String)

public fn parse_parameter_status(body: Array(Byte)) -> ParameterStatusMsg
    CStringResult: name_r = read_cstring(body, 0)
    CStringResult: value_r = read_cstring(body, name_r.next_offset)
    return ParameterStatusMsg(name: name_r.value, value: value_r.value)

# ── BackendKeyData ────────────────────────────────────────────────────────

type BackendKeyDataMsg(process_id: Int, secret_key: Int)

public fn parse_backend_key_data(body: Array(Byte)) -> BackendKeyDataMsg
    Int: process_id = core.binary.unpack_u32(body, 0)
    Int: secret_key = core.binary.unpack_u32(body, 4)
    return BackendKeyDataMsg(process_id: process_id, secret_key: secret_key)

# ── ReadyForQuery ─────────────────────────────────────────────────────────

public type ReadyForQueryMsg(status: Int)

public fn parse_ready_for_query(body: Array(Byte)) -> ReadyForQueryMsg
    return ReadyForQueryMsg(status: body.get(0) as Int)

# ── RowDescription ────────────────────────────────────────────────────────

# Each field: name (cstring), table OID (Int32), column attr number
# (Int16), type OID (Int32), type size (Int16), type modifier (Int32),
# format code (Int16) — 4+2+4+2+4+2 = 18 bytes after the name's own
# cstring bytes.
public type ColumnDescription(name: String, type_oid: Int)
public type RowDescriptionMsg(columns: Array(ColumnDescription))

public fn parse_row_description(body: Array(Byte)) -> RowDescriptionMsg
    Int: count = core.binary.unpack_u16(body, 0)
    Array(ColumnDescription): columns = []
    Int: offset = 2
    Int: i = 0
    loop
        match i >= count
            true => break
            false =>
                CStringResult: name_r = read_cstring(body, offset)
                Int: type_oid = core.binary.unpack_u32(body, name_r.next_offset + 6)
                columns.append(ColumnDescription(name: name_r.value, type_oid: type_oid))
                offset = name_r.next_offset + 18
                i = i + 1
    return RowDescriptionMsg(columns: columns)

# ── DataRow ────────────────────────────────────────────────────────────────

# Postgres's NULL sentinel is Int32 -1; unpack_u32 never sign-extends
# (Int is 64-bit internally), so -1 arrives here as 4294967295.
const Int: NULL_LENGTH_SENTINEL = 4294967295

public type DataRowMsg(values: Array(Option(String)))

public fn parse_data_row(body: Array(Byte)) -> DataRowMsg
    Int: count = core.binary.unpack_u16(body, 0)
    Array(Option(String)): values = []
    Int: offset = 2
    Int: i = 0
    loop
        match i >= count
            true => break
            false =>
                Int: len = core.binary.unpack_u32(body, offset)
                match len == NULL_LENGTH_SENTINEL
                    true =>
                        values.append(None)
                        offset = offset + 4
                    false =>
                        Array(Byte): raw = body.copy(offset + 4, offset + 4 + len)
                        values.append(Some(core.bytes.to_string(raw)))
                        offset = offset + 4 + len
                i = i + 1
    return DataRowMsg(values: values)

# ── CommandComplete ───────────────────────────────────────────────────────

public type CommandCompleteMsg(tag: String, rows_affected: Int)

public fn parse_command_complete(body: Array(Byte)) -> CommandCompleteMsg
    CStringResult: tag_r = read_cstring(body, 0)
    return CommandCompleteMsg(tag: tag_r.value, rows_affected: extract_rows_affected(tag_r.value))

# The command tag is e.g. "SELECT 3", "INSERT 0 1", "UPDATE 2", or
# "BEGIN"/"COMMIT" (no trailing count at all). Splits on space and
# parses the LAST token as an Int, defaulting to 0 when that fails
# (covers the no-count tags without a separate code path).
fn extract_rows_affected(tag: String) -> Int
    Array(String): parts = core.strings.split(tag, " ")
    match parts.len() == 0
        true => return 0
        false => ()
    String: last = parts.get(parts.len() - 1)
    return parse_int_or(last, 0)

fn parse_int_or(s: String, default_val: Int) -> Int
    Int: n = s.len()
    match n == 0
        true => return default_val
        false => ()
    Int: val = 0
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                Int: c = s.byte_at(i)
                match c < 48 or c > 57
                    true => return default_val
                    false =>
                        val = val * 10 + (c - 48)
                        i = i + 1
    return val

# ── ErrorResponse / NoticeResponse ───────────────────────────────────────

# A sequence of `field_type (1 byte) + value (cstring)` pairs, terminated
# by a zero byte. Only S (severity), C (SQLSTATE code), and M (message)
# are captured here (the fields any caller actually needs) —
# every other field code (detail, hint, position, ...) is skipped, not
# misparsed: the loop below advances past every field regardless of
# whether its code is one of the three captured.
public type ErrorFields(severity: String, code: String, message: String)

public fn parse_error_response(body: Array(Byte)) -> ErrorFields
    String: severity = ""
    String: code = ""
    String: message = ""
    Int: offset = 0
    Int: n = body.len()
    loop
        match offset >= n
            true => break
            false =>
                Int: field_type = body.get(offset) as Int
                match field_type == 0
                    true => break
                    false =>
                        CStringResult: r = read_cstring(body, offset + 1)
                        offset = r.next_offset
                        match field_type
                            83 =>
                                severity = r.value   # 'S'
                            67 =>
                                code = r.value        # 'C'
                            77 =>
                                message = r.value     # 'M'
                            _  => ()
    return ErrorFields(severity: severity, code: code, message: message)

# ── Frontend message builders ───────────────────────────────────────────

# StartupMessage: Int32 protocol version (3.0 = 0x00030000) followed by
# repeated "key\0value\0" pairs, terminated by a final zero byte. No tag
# byte (unlike every other frontend message) — it's the very first thing
# sent on a fresh connection, before the server knows what protocol
# version is even in use.
public type StartupParam(key: String, value: String)

public fn build_startup_message(params: Array(StartupParam)) -> Array(Byte)
    Array(Byte): body = core.binary.pack_u32(196608)   # protocol version 3.0
    Int: i = 0
    Int: n = params.len()
    loop
        match i >= n
            true => break
            false =>
                StartupParam: p = params.get(i)
                body = body.concat(core.bytes.from_string(p.key))
                body.append(0 as Byte)
                body = body.concat(core.bytes.from_string(p.value))
                body.append(0 as Byte)
                i = i + 1
    body.append(0 as Byte)
    Array(Byte): out = core.binary.pack_u32(body.len() + 4)
    out = out.concat(body)
    return out

# SSLRequest: Int32 length (always 8) + Int32 magic request code
# (80877103) — sent instead of StartupMessage when TLS is negotiated
# first. No tag byte either.
public fn build_ssl_request() -> Array(Byte)
    Array(Byte): out = core.binary.pack_u32(8)
    out = out.concat(core.binary.pack_u32(80877103))
    return out

# PasswordMessage ('p') — reused for cleartext password AND SCRAM's
# SASLInitialResponse/SASLResponse (all three are just "send these raw
# bytes back to the server as a 'p' message").
public fn build_password_message(payload: Array(Byte)) -> Array(Byte)
    return build_tagged_message(112 as Byte, payload)   # 'p'

# SASLInitialResponse: mechanism name (cstring) + Int32 response length
# + response bytes. Still wrapped in a 'p' PasswordMessage envelope.
public fn build_sasl_initial_response(mechanism: String, response: Array(Byte)) -> Array(Byte)
    Array(Byte): body = core.bytes.from_string(mechanism)
    body.append(0 as Byte)
    body = body.concat(core.binary.pack_u32(response.len()))
    body = body.concat(response)
    return build_tagged_message(112 as Byte, body)   # 'p'

# Parse ('P'): unnamed prepared statement, the SQL text, and
# `param_count` unspecified parameter type OIDs (0 = let the server
# infer). db.postgres.postgres always passes the real bound-parameter
# count here, even for a zero-param query (Extended Query Protocol for
# everything — see that module's own doc comment).
public fn build_parse(query: String, param_count: Int) -> Array(Byte)
    Array(Byte): body = []
    body.append(0 as Byte)   # unnamed statement
    body = body.concat(core.bytes.from_string(query))
    body.append(0 as Byte)
    body = body.concat(core.binary.pack_u16(param_count))
    Int: i = 0
    loop
        match i >= param_count
            true => break
            false =>
                body = body.concat(core.binary.pack_u32(0))   # unspecified OID
                i = i + 1
    return build_tagged_message(80 as Byte, body)   # 'P'

# Bind ('B'): unnamed portal, unnamed statement, one format code (0 =
# text) applying to every parameter, the parameter values themselves
# (NULL_LENGTH_SENTINEL for None), and one result format code (0 = text)
# applying to every result column.
public fn build_bind(params: Array(Option(String))) -> Array(Byte)
    Array(Byte): body = []
    body.append(0 as Byte)   # unnamed portal
    body.append(0 as Byte)   # unnamed statement
    body = body.concat(core.binary.pack_u16(1))
    body = body.concat(core.binary.pack_u16(0))
    body = body.concat(core.binary.pack_u16(params.len()))
    Int: i = 0
    Int: n = params.len()
    loop
        match i >= n
            true => break
            false =>
                match params.get(i)
                    None =>
                        body = body.concat(core.binary.pack_u32(NULL_LENGTH_SENTINEL))
                    Some(v: String) =>
                        Array(Byte): vb = core.bytes.from_string(v)
                        body = body.concat(core.binary.pack_u32(vb.len()))
                        body = body.concat(vb)
                i = i + 1
    body = body.concat(core.binary.pack_u16(1))
    body = body.concat(core.binary.pack_u16(0))
    return build_tagged_message(66 as Byte, body)   # 'B'

# Describe ('D'), describing the unnamed portal — this is what makes the
# server send RowDescription even for a parameterized query (without it,
# DataRow would arrive with no column-name information at all).
public fn build_describe_portal() -> Array(Byte)
    Array(Byte): body = []
    body.append(80 as Byte)   # 'P' = describe a portal (vs 'S' a prepared statement)
    body.append(0 as Byte)    # unnamed portal
    return build_tagged_message(68 as Byte, body)   # 'D'

# Execute ('E') on the unnamed portal, no row limit (0 = unlimited —
# db.postgres.postgres always drains to CommandComplete in one call).
public fn build_execute() -> Array(Byte)
    Array(Byte): body = []
    body.append(0 as Byte)   # unnamed portal
    body = body.concat(core.binary.pack_u32(0))   # no row limit
    return build_tagged_message(69 as Byte, body)   # 'E'

# Sync ('S') — empty body, flushes the extended-query pipeline and
# returns the connection to ReadyForQuery.
public fn build_sync() -> Array(Byte)
    return build_tagged_message(83 as Byte, [])   # 'S'

# Terminate ('X') — empty body, graceful connection close.
public fn build_terminate() -> Array(Byte)
    return build_tagged_message(88 as Byte, [])   # 'X'
