# message_test.leo — db.postgres.message wire-framing round trips.
# Hermetic, no real socket — mirrors sdk/net/http2_frame.leo's own unit
# test shape. Byte offsets for RowDescription/DataRow field layouts are
# hand-verified against the PostgreSQL protocol docs
# (https://www.postgresql.org/docs/current/protocol-message-formats.html),
# not just round-tripped against this module's own build_* functions
# where a real server payload's shape can be constructed directly.
module tests.postgres_message_test

import core.testing
import core.bytes
import db.postgres.message as message

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── read_cstring is private; exercised indirectly through parse_* below ──

    # ── message envelope ────────────────────────────────────────────────
    Array(Byte): tagged = message.build_password_message(core.bytes.from_string("hi"))
    t.assert_eq_int("tagged message: 1 (tag) + 4 (length) + 2 (body)", tagged.len(), 7)
    t.assert_eq_int("tag byte is 'p' (112)", tagged.get(0) as Int, 112)
    BackendMessageHeader: hdr = message.parse_backend_message_header(tagged.copy(0, 5))
    t.assert_eq_int("length field is body.len() + 4", hdr.length, 6)

    # ── StartupMessage ───────────────────────────────────────────────────
    Array(StartupParam): params = [StartupParam(key: "user", value: "alice"), StartupParam(key: "database", value: "db1")]
    Array(Byte): startup = message.build_startup_message(params)
    Int: startup_len = unpack_u32_bytes(startup)
    t.assert_eq_int("StartupMessage self-inclusive length matches actual byte count", startup_len, startup.len())
    t.assert_true("StartupMessage contains 'user'", contains_bytes(startup, core.bytes.from_string("user")))
    t.assert_true("StartupMessage contains 'alice'", contains_bytes(startup, core.bytes.from_string("alice")))

    # ── SSLRequest ────────────────────────────────────────────────────────
    Array(Byte): sslreq = message.build_ssl_request()
    t.assert_eq_int("SSLRequest is exactly 8 bytes", sslreq.len(), 8)

    # ── AuthenticationOk / AuthenticationSASL ────────────────────────────
    AuthMessage: auth_ok = message.parse_authentication_message(pack_u32_bytes(0))
    t.assert_eq_int("AuthenticationOk code", auth_ok.code, message.AUTH_OK)

    AuthMessage: auth_sasl = message.parse_authentication_message(pack_u32_bytes(10))
    t.assert_eq_int("AuthenticationSASL code", auth_sasl.code, message.AUTH_SASL)

    # ── ParameterStatus ───────────────────────────────────────────────────
    Array(Byte): ps_body = []
    ps_body = ps_body.concat(core.bytes.from_string("server_version"))
    ps_body.append(0 as Byte)
    ps_body = ps_body.concat(core.bytes.from_string("16.0"))
    ps_body.append(0 as Byte)
    ParameterStatusMsg: ps = message.parse_parameter_status(ps_body)
    t.assert_eq_string("ParameterStatus name", ps.name, "server_version")
    t.assert_eq_string("ParameterStatus value", ps.value, "16.0")

    # ── ReadyForQuery ─────────────────────────────────────────────────────
    ReadyForQueryMsg: rfq = message.parse_ready_for_query([73 as Byte])
    t.assert_eq_int("ReadyForQuery status 'I' (idle)", rfq.status, 73)

    # ── RowDescription: one column "id", type OID 23 (int4) ─────────────
    Array(Byte): rd_body = []
    rd_body = rd_body.concat(pack_u16_bytes(1))
    rd_body = rd_body.concat(core.bytes.from_string("id"))
    rd_body.append(0 as Byte)
    rd_body = rd_body.concat(pack_u32_bytes(0))    # table OID
    rd_body = rd_body.concat(pack_u16_bytes(0))    # column attr number
    rd_body = rd_body.concat(pack_u32_bytes(23))   # type OID (int4)
    rd_body = rd_body.concat(pack_u16_bytes(4))    # type size
    rd_body = rd_body.concat(pack_u32_bytes(4294967295))   # type modifier -1
    rd_body = rd_body.concat(pack_u16_bytes(0))    # format code (text)
    RowDescriptionMsg: rd = message.parse_row_description(rd_body)
    t.assert_eq_int("RowDescription: 1 column", rd.columns.len(), 1)
    t.assert_eq_string("RowDescription: column name", rd.columns.get(0).name, "id")
    t.assert_eq_int("RowDescription: column type OID", rd.columns.get(0).type_oid, 23)

    # ── DataRow: one column "42", one column NULL ────────────────────────
    Array(Byte): dr_body = []
    dr_body = dr_body.concat(pack_u16_bytes(2))
    dr_body = dr_body.concat(pack_u32_bytes(2))
    dr_body = dr_body.concat(core.bytes.from_string("42"))
    dr_body = dr_body.concat(pack_u32_bytes(4294967295))   # NULL
    DataRowMsg: dr = message.parse_data_row(dr_body)
    t.assert_eq_int("DataRow: 2 values", dr.values.len(), 2)
    match dr.values.get(0)
        Some(v: String) => t.assert_eq_string("DataRow: first value", v, "42")
        None => t.assert_true("DataRow: first value should not be NULL", false)
    match dr.values.get(1)
        Some(v: String) => t.assert_true("DataRow: second value should be NULL", false)
        None => t.assert_true("DataRow: second value correctly NULL", true)

    # ── CommandComplete ───────────────────────────────────────────────────
    Array(Byte): cc_select = core.bytes.from_string("SELECT 3")
    cc_select.append(0 as Byte)
    CommandCompleteMsg: cc1 = message.parse_command_complete(cc_select)
    t.assert_eq_string("CommandComplete tag (SELECT)", cc1.tag, "SELECT 3")
    t.assert_eq_int("CommandComplete rows_affected (SELECT)", cc1.rows_affected, 3)

    Array(Byte): cc_begin = core.bytes.from_string("BEGIN")
    cc_begin.append(0 as Byte)
    CommandCompleteMsg: cc2 = message.parse_command_complete(cc_begin)
    t.assert_eq_string("CommandComplete tag (BEGIN)", cc2.tag, "BEGIN")
    t.assert_eq_int("CommandComplete rows_affected (BEGIN, no count)", cc2.rows_affected, 0)

    # ── ErrorResponse ─────────────────────────────────────────────────────
    Array(Byte): err_body = []
    err_body.append(83 as Byte)   # 'S' severity
    err_body = err_body.concat(core.bytes.from_string("ERROR"))
    err_body.append(0 as Byte)
    err_body.append(67 as Byte)   # 'C' code
    err_body = err_body.concat(core.bytes.from_string("42601"))
    err_body.append(0 as Byte)
    err_body.append(77 as Byte)   # 'M' message
    err_body = err_body.concat(core.bytes.from_string("syntax error"))
    err_body.append(0 as Byte)
    err_body.append(72 as Byte)   # 'H' hint (unrecognized field, must be skipped, not misparsed)
    err_body = err_body.concat(core.bytes.from_string("check your SQL"))
    err_body.append(0 as Byte)
    err_body.append(0 as Byte)    # terminator
    ErrorFields: ef = message.parse_error_response(err_body)
    t.assert_eq_string("ErrorResponse severity", ef.severity, "ERROR")
    t.assert_eq_string("ErrorResponse SQLSTATE code", ef.code, "42601")
    t.assert_eq_string("ErrorResponse message", ef.message, "syntax error")

    # ── Frontend builders: shape/tag checks ──────────────────────────────
    Array(Byte): parse_msg = message.build_parse("SELECT 1", 0)
    t.assert_eq_int("Parse tag", parse_msg.get(0) as Int, 80)

    Array(Byte): bind_msg = message.build_bind([Some("hello"), None])
    t.assert_eq_int("Bind tag", bind_msg.get(0) as Int, 66)
    t.assert_true("Bind message contains bound value", contains_bytes(bind_msg, core.bytes.from_string("hello")))

    Array(Byte): describe_msg = message.build_describe_portal()
    t.assert_eq_int("Describe tag", describe_msg.get(0) as Int, 68)

    Array(Byte): execute_msg = message.build_execute()
    t.assert_eq_int("Execute tag", execute_msg.get(0) as Int, 69)

    Array(Byte): sync_msg = message.build_sync()
    t.assert_eq_int("Sync tag", sync_msg.get(0) as Int, 83)
    t.assert_eq_int("Sync message is exactly 5 bytes (tag+length, empty body)", sync_msg.len(), 5)

    Array(Byte): terminate_msg = message.build_terminate()
    t.assert_eq_int("Terminate tag", terminate_msg.get(0) as Int, 88)

    t.print_summary("db.postgres.message (PostgreSQL protocol v3 wire framing)")
    return t.failed

# ── local helpers (this test's own, not exported by db.postgres.message) ──

fn pack_u16_bytes(n: Int) -> Array(Byte)
    Array(Byte): out = []
    out.append(((n >> 8) & 255) as Byte)
    out.append((n & 255) as Byte)
    return out

fn pack_u32_bytes(n: Int) -> Array(Byte)
    Array(Byte): out = []
    out.append(((n >> 24) & 255) as Byte)
    out.append(((n >> 16) & 255) as Byte)
    out.append(((n >> 8) & 255) as Byte)
    out.append((n & 255) as Byte)
    return out

fn unpack_u32_bytes(b: Array(Byte)) -> Int
    Int: b0 = b.get(0) as Int
    Int: b1 = b.get(1) as Int
    Int: b2 = b.get(2) as Int
    Int: b3 = b.get(3) as Int
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3

fn contains_bytes(haystack: Array(Byte), needle: Array(Byte)) -> Bool
    Int: hn = haystack.len()
    Int: nn = needle.len()
    match nn == 0
        true => return true
        false => ()
    Int: i = 0
    loop
        match i + nn > hn
            true => return false
            false => ()
        Bool: matched = true
        Int: j = 0
        loop
            match j >= nn
                true => break
                false =>
                    match haystack.get(i + j) != needle.get(j)
                        true =>
                            matched = false
                        false => ()
                    j = j + 1
        match matched
            true => return true
            false => ()
        i = i + 1
    return false
