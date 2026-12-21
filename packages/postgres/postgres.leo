# db.postgres.postgres — connection + query API on top of db.postgres.message's
# wire framing.
#
# Query protocol scope: every query goes through the Extended Query
# Protocol (Parse/Bind/Describe/Execute/Sync with an unnamed prepared
# statement and an unnamed portal), parameterized or not — never Simple
# Query ('Q'). This halves the protocol surface (one request-side code
# path instead of two) and, more importantly, means there is no string-
# interpolation code path that could tempt a caller into building unsafe
# SQL: every query goes through real parameter binding, even a zero-param
# one. Cost: no multi-statement scripts in a single call (Parse takes
# exactly one statement) — accepted v1 tradeoff.
#
# Type mapping: text format only, both directions (bound parameters sent
# as text, result columns requested and received as text). A row's
# values come back as Array(Option(String)) — None for SQL NULL — not a
# tagged-union "any value" type (Any has no legitimate use here per this
# SDK's own W002/W003 audit). Callers convert with the ordinary cast
# operators.
#
# Connection unification: PgConnection holds two closures (send/recv)
# bound once at connect time to either a TcpConnection's or a
# TlsConnection's own methods — mirrors net.http2.leo's own
# recv_exact(recv: fn(Int) -> Array(Byte), n: Int) transport-agnostic
# closure precedent, chosen here because the auth-negotiation state
# machine (StartupMessage -> AuthenticationXXX loop -> ReadyForQuery) is
# long and stateful enough that duplicating it wholesale for two
# transports would be a real maintenance liability.
#
# v1 scope (see README.md for the full list): sslmode=disable only.
# Postgres's SSL negotiation (SSLRequest sent on a PLAIN socket, then
# upgrading THAT SAME socket to TLS in place if the server replies 'S')
# needs a "wrap an already-connected TcpConnection in TLS" primitive
# net.tls does not expose today (it only dials fresh TLS connections
# itself) — sslmode=prefer/require honestly report this as unsupported
# rather than silently connecting in plaintext or pretending to
# negotiate TLS.
module db.postgres.postgres

import core.bytes
import net.tcp
import net.tls
import crypto.scram
import db.postgres.message as message

public type PgConfig(host: String, port: Int, user: String, password: String, database: String, sslmode: String, application_name: String)
public type PgRow(columns: Array(String), values: Array(Option(String)))
type PgResult(rows: Array(PgRow), command_tag: String, rows_affected: Int)
type PgError(message: String)
public type PgConnection(send: fn(Array(Byte)) -> Int, recv: fn(Int) -> Array(Byte), tcp: Option(TcpConnection), tls: Option(TlsConnection))

public sync fn connect(config: PgConfig) -> Result(PgConnection)
    match config.sslmode
        "disable" => return connect_plain(config)
        _ => return Err(PgError(message: "sslmode '" + config.sslmode + "' is not supported yet: TLS requires upgrading an already-connected TCP socket in place, which net.tls does not expose today — only sslmode=disable works"))

sync fn connect_plain(config: PgConfig) -> Result(PgConnection)
    match net.tcp.connect(config.host, config.port)
        Err(e: NetError) => return Err(PgError(message: "TCP connect failed: " + e.message))
        Ok(conn: TcpConnection) =>
            PgConnection: pg = PgConnection(
                send: fn(b) => conn.send_bytes(b),
                recv: fn(n) => conn.recv_bytes(n),
                tcp: Some(conn),
                tls: None)
            return do_startup(pg, config)

# ── Startup + authentication ─────────────────────────────────────────────

sync fn do_startup(pg: PgConnection, config: PgConfig) -> Result(PgConnection)
    Array(StartupParam): params = [
        StartupParam(key: "user", value: config.user),
        StartupParam(key: "database", value: config.database),
        StartupParam(key: "application_name", value: config.application_name),
        StartupParam(key: "client_encoding", value: "UTF8")]
    Array(Byte): startup = message.build_startup_message(params)
    pg.send(startup)

    match do_auth(pg, config)
        Err(e: PgError) => return Err(e)
        Ok(ok: Bool) => ()

    match drain_until_ready(pg)
        Err(e: PgError) => return Err(e)
        Ok(ok: Bool) => return Ok(pg)

type BackendMsg(tag: Int, body: Array(Byte))

sync fn recv_exact(recv: fn(Int) -> Array(Byte), n: Int) -> Array(Byte)
    Array(Byte): result = []
    loop
        match result.len() >= n
            true => break
            false => ()
        Array(Byte): chunk = recv(n - result.len())
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    return result

sync fn read_backend_message(pg: PgConnection) -> Result(BackendMsg)
    Array(Byte): header = recv_exact(pg.recv, 5)
    match header.len() != 5
        true => return Err(PgError(message: "connection closed while reading message header"))
        false => ()
    BackendMessageHeader: hdr = message.parse_backend_message_header(header)
    Int: body_len = hdr.length - 4
    match body_len == 0
        true => return Ok(BackendMsg(tag: hdr.tag, body: []))
        false => ()
    Array(Byte): body = recv_exact(pg.recv, body_len)
    match body.len() != body_len
        true => return Err(PgError(message: "connection closed while reading message body"))
        false => return Ok(BackendMsg(tag: hdr.tag, body: body))

fn error_from_body(body: Array(Byte)) -> PgError
    ErrorFields: ef = message.parse_error_response(body)
    return PgError(message: ef.severity + ": " + ef.message + " (" + ef.code + ")")

sync fn do_auth(pg: PgConnection, config: PgConfig) -> Result(Bool)
    match read_backend_message(pg)
        Err(e: PgError) => return Err(e)
        Ok(msg: BackendMsg) =>
            match msg.tag == message.BE_ERROR_RESPONSE
                true => return Err(error_from_body(msg.body))
                false => ()
            match msg.tag != message.BE_AUTHENTICATION
                true => return Err(PgError(message: "expected an Authentication message, got tag " + (msg.tag as String)))
                false =>
                    AuthMessage: auth = message.parse_authentication_message(msg.body)
                    match auth.code
                        0 => return Ok(true)
                        3 => return do_cleartext_auth(pg, config)
                        10 => return do_sasl_auth(pg, config)
                        _ => return Err(PgError(message: "unsupported authentication method: " + (auth.code as String)))

sync fn do_cleartext_auth(pg: PgConnection, config: PgConfig) -> Result(Bool)
    Array(Byte): pw_msg = message.build_password_message(core.bytes.from_string(config.password))
    pg.send(pw_msg)
    return expect_auth_ok(pg)

sync fn expect_auth_ok(pg: PgConnection) -> Result(Bool)
    match read_backend_message(pg)
        Err(e: PgError) => return Err(e)
        Ok(msg: BackendMsg) =>
            match msg.tag == message.BE_ERROR_RESPONSE
                true => return Err(error_from_body(msg.body))
                false => ()
            match msg.tag != message.BE_AUTHENTICATION
                true => return Err(PgError(message: "expected AuthenticationOk, got tag " + (msg.tag as String)))
                false =>
                    AuthMessage: auth = message.parse_authentication_message(msg.body)
                    match auth.code == message.AUTH_OK
                        true => return Ok(true)
                        false => return Err(PgError(message: "authentication failed"))

sync fn do_sasl_auth(pg: PgConnection, config: PgConfig) -> Result(Bool)
    ScramClientFirst: first = crypto.scram.client_first_message(config.user)
    Array(Byte): initial = message.build_sasl_initial_response("SCRAM-SHA-256", first.message)
    pg.send(initial)
    return sasl_continue(pg, config, first)

sync fn sasl_continue(pg: PgConnection, config: PgConfig, first: ScramClientFirst) -> Result(Bool)
    match read_backend_message(pg)
        Err(e: PgError) => return Err(e)
        Ok(msg: BackendMsg) =>
            match msg.tag == message.BE_ERROR_RESPONSE
                true => return Err(error_from_body(msg.body))
                false => ()
            match msg.tag != message.BE_AUTHENTICATION
                true => return Err(PgError(message: "expected AuthenticationSASLContinue, got tag " + (msg.tag as String)))
                false =>
                    AuthMessage: cont = message.parse_authentication_message(msg.body)
                    match cont.code != message.AUTH_SASL_CONTINUE
                        true => return Err(PgError(message: "expected AuthenticationSASLContinue"))
                        false => return sasl_finish_client(pg, config, first, cont.data)

sync fn sasl_finish_client(pg: PgConnection, config: PgConfig, first: ScramClientFirst, server_first_raw: Array(Byte)) -> Result(Bool)
    match crypto.scram.parse_server_first_message(server_first_raw)
        Err(e: ScramError) => return Err(PgError(message: "SCRAM server-first-message parse error: " + e.message))
        Ok(server_first: ScramServerFirst) =>
            ScramClientFinal: final = crypto.scram.compute_client_final(config.password, first, server_first_raw, server_first)
            Array(Byte): resp = message.build_password_message(final.message)
            pg.send(resp)
            return sasl_verify_server(pg, final)

sync fn sasl_verify_server(pg: PgConnection, final: ScramClientFinal) -> Result(Bool)
    match read_backend_message(pg)
        Err(e: PgError) => return Err(e)
        Ok(msg: BackendMsg) =>
            match msg.tag == message.BE_ERROR_RESPONSE
                true => return Err(error_from_body(msg.body))
                false => ()
            match msg.tag != message.BE_AUTHENTICATION
                true => return Err(PgError(message: "expected AuthenticationSASLFinal, got tag " + (msg.tag as String)))
                false =>
                    AuthMessage: fin = message.parse_authentication_message(msg.body)
                    match fin.code != message.AUTH_SASL_FINAL
                        true => return Err(PgError(message: "expected AuthenticationSASLFinal"))
                        false =>
                            match crypto.scram.verify_server_final(final.expected_server_signature, fin.data)
                                Err(e: ScramError) => return Err(PgError(message: "SCRAM server-final-message parse error: " + e.message))
                                Ok(valid: Bool) =>
                                    match valid
                                        false => return Err(PgError(message: "server SCRAM signature verification failed — possible MITM"))
                                        true => return expect_auth_ok(pg)

sync fn drain_until_ready(pg: PgConnection) -> Result(Bool)
    loop
        match read_backend_message(pg)
            Err(e: PgError) => return Err(e)
            Ok(msg: BackendMsg) =>
                match msg.tag == message.BE_READY_FOR_QUERY
                    true => return Ok(true)
                    false =>
                        match msg.tag == message.BE_ERROR_RESPONSE
                            true => return Err(error_from_body(msg.body))
                            false => ()
    return Err(PgError(message: "unreachable"))

# ── Query execution ───────────────────────────────────────────────────────

public sync fn query(conn: PgConnection, sql: String) -> Result(PgResult)
    return query_params(conn, sql, [])

public sync fn query_params(conn: PgConnection, sql: String, params: Array(Option(String))) -> Result(PgResult)
    Array(Byte): parse_msg = message.build_parse(sql, params.len())
    Array(Byte): bind_msg = message.build_bind(params)
    Array(Byte): describe_msg = message.build_describe_portal()
    Array(Byte): execute_msg = message.build_execute()
    Array(Byte): sync_msg = message.build_sync()

    conn.send(parse_msg)
    conn.send(bind_msg)
    conn.send(describe_msg)
    conn.send(execute_msg)
    conn.send(sync_msg)

    return read_query_response(conn)

fn extract_column_names(columns: Array(ColumnDescription)) -> Array(String)
    Array(String): names = []
    Int: i = 0
    Int: n = columns.len()
    loop
        match i >= n
            true => break
            false =>
                names.append(columns.get(i).name)
                i = i + 1
    return names

sync fn drain_to_ready(pg: PgConnection) -> ()
    loop
        match read_backend_message(pg)
            Err(e: PgError) => return ()
            Ok(msg: BackendMsg) =>
                match msg.tag == message.BE_READY_FOR_QUERY
                    true => return ()
                    false => ()
    return ()

sync fn read_query_response(pg: PgConnection) -> Result(PgResult)
    Array(String): columns = []
    Array(PgRow): rows = []
    String: command_tag = ""
    Int: rows_affected = 0
    loop
        match read_backend_message(pg)
            Err(e: PgError) => return Err(e)
            Ok(msg: BackendMsg) =>
                match msg.tag == message.BE_READY_FOR_QUERY
                    true => return Ok(PgResult(rows: rows, command_tag: command_tag, rows_affected: rows_affected))
                    false =>
                        match msg.tag == message.BE_ERROR_RESPONSE
                            true =>
                                PgError: err = error_from_body(msg.body)
                                drain_to_ready(pg)
                                return Err(err)
                            false =>
                                match msg.tag == message.BE_ROW_DESCRIPTION
                                    true =>
                                        RowDescriptionMsg: rd = message.parse_row_description(msg.body)
                                        columns = extract_column_names(rd.columns)
                                    false =>
                                        match msg.tag == message.BE_DATA_ROW
                                            true =>
                                                DataRowMsg: dr = message.parse_data_row(msg.body)
                                                rows.append(PgRow(columns: columns, values: dr.values))
                                            false =>
                                                match msg.tag == message.BE_COMMAND_COMPLETE
                                                    true =>
                                                        CommandCompleteMsg: cc = message.parse_command_complete(msg.body)
                                                        command_tag = cc.tag
                                                        rows_affected = cc.rows_affected
                                                    false => ()
    return Err(PgError(message: "unreachable"))

# ── Close ──────────────────────────────────────────────────────────────────

public sync fn close(conn: PgConnection) -> ()
    Array(Byte): term = message.build_terminate()
    conn.send(term)
    match conn.tcp
        Some(t: TcpConnection) =>
            t.close()
        None => ()
    match conn.tls
        Some(t: TlsConnection) =>
            t.close()
        None => ()
    return ()
