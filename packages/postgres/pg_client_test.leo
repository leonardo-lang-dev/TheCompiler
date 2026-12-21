# pg_client_test.leo — db.postgres.postgres against a REAL local
# PostgreSQL 16 server (not hermetic, unlike message_test.leo). Requires
# runtime/demo_postgres_smoke.sh's throwaway role/database
# (leo_pg_test/leo_pg_test_pw/leo_pg_test on 127.0.0.1:5432,
# scram-sha-256 over TCP) to already exist — this file does not create or
# drop them itself, only the table it works with.
#
# Exercises the real wire protocol end to end: SCRAM-SHA-256 auth (the
# server's pg_hba.conf forces scram-sha-256 for any 127.0.0.1 TCP
# connection), CREATE TABLE/INSERT/SELECT round-trip, parameterized
# queries ($1-style placeholders via the Extended Query Protocol's real
# Bind message, not string interpolation), NULL handling (Option(String)
# both directions), the error path (ErrorResponse parsing + Sync/
# ReadyForQuery resynchronization — the connection must stay usable
# after a failed query), a real transaction (BEGIN/ROLLBACK and BEGIN/
# COMMIT), and a wrong-password auth failure.
module tests.pg_client_test

import core.testing
import core.strings
import db.postgres.postgres as pg

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    PgConfig: cfg = PgConfig(
        host: "127.0.0.1",
        port: 5432,
        user: "leo_pg_test",
        password: "leo_pg_test_pw",
        database: "leo_pg_test",
        sslmode: "disable",
        application_name: "leonardo_pg_client_test")

    match pg.connect(cfg)
        Err(e: PgError) =>
            t.assert_true("connect() with valid SCRAM-SHA-256 credentials must succeed (got: " + e.message + ")", false)
        Ok(conn: PgConnection) =>
            run_with_connection(t, conn)

    # ── Wrong-password auth failure ──────────────────────────────────────
    # Separate connection attempt: the SCRAM client-final's signature
    # verification (or the server's own AuthenticationSASLContinue
    # rejection) must fail cleanly as a Result, never hang or crash.
    PgConfig: bad_cfg = PgConfig(
        host: "127.0.0.1",
        port: 5432,
        user: "leo_pg_test",
        password: "definitely_the_wrong_password",
        database: "leo_pg_test",
        sslmode: "disable",
        application_name: "leonardo_pg_client_test")
    match pg.connect(bad_cfg)
        Ok(conn: PgConnection) =>
            t.assert_true("connect() with a wrong password must fail, not succeed", false)
            pg.close(conn)
        Err(e: PgError) =>
            t.assert_true("wrong-password error message is non-empty", e.message.len() > 0)

    t.print_summary("db.postgres.postgres (real PostgreSQL 16 integration)")
    return t.failed

sync fn run_with_connection(t: TestReport, conn: PgConnection) -> ()
    # ── Schema setup ──────────────────────────────────────────────────────
    match pg.query(conn, "DROP TABLE IF EXISTS leo_pg_client_test_tbl")
        Err(e: PgError) => t.assert_true("DROP TABLE IF EXISTS must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()

    match pg.query(conn, "CREATE TABLE leo_pg_client_test_tbl (id INTEGER PRIMARY KEY, name TEXT NOT NULL, note TEXT)")
        Err(e: PgError) => t.assert_true("CREATE TABLE must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => t.assert_eq_string("CREATE TABLE command tag", r.command_tag, "CREATE TABLE")

    # ── Parameterized INSERT (real Bind, not string interpolation) ──────────
    match pg.query_params(conn, "INSERT INTO leo_pg_client_test_tbl (id, name, note) VALUES ($1, $2, $3)", [Some("1"), Some("alice"), None])
        Err(e: PgError) => t.assert_true("INSERT row 1 must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => t.assert_eq_int("INSERT row 1 rows_affected", r.rows_affected, 1)

    match pg.query_params(conn, "INSERT INTO leo_pg_client_test_tbl (id, name, note) VALUES ($1, $2, $3)", [Some("2"), Some("bob"), Some("hello")])
        Err(e: PgError) => t.assert_true("INSERT row 2 must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => t.assert_eq_int("INSERT row 2 rows_affected", r.rows_affected, 1)

    # ── SELECT round-trip + NULL handling ────────────────────────────────
    match pg.query(conn, "SELECT id, name, note FROM leo_pg_client_test_tbl ORDER BY id")
        Err(e: PgError) => t.assert_true("SELECT must succeed (" + e.message + ")", false)
        Ok(r: PgResult) =>
            t.assert_eq_int("SELECT returns 2 rows", r.rows.len(), 2)
            match r.rows.len() == 2
                true =>
                    PgRow: row0 = r.rows.get(0)
                    PgRow: row1 = r.rows.get(1)
                    t.assert_eq_string("row0.id", opt_str(row0.values.get(0)), "1")
                    t.assert_eq_string("row0.name", opt_str(row0.values.get(1)), "alice")
                    t.assert_true("row0.note is SQL NULL -> None", is_none(row0.values.get(2)))
                    t.assert_eq_string("row1.id", opt_str(row1.values.get(0)), "2")
                    t.assert_eq_string("row1.name", opt_str(row1.values.get(1)), "bob")
                    t.assert_eq_string("row1.note", opt_str(row1.values.get(2)), "hello")
                false => ()

    # ── Parameterized SELECT (WHERE id = $1) ─────────────────────────────
    match pg.query_params(conn, "SELECT name FROM leo_pg_client_test_tbl WHERE id = $1", [Some("2")])
        Err(e: PgError) => t.assert_true("parameterized SELECT must succeed (" + e.message + ")", false)
        Ok(r: PgResult) =>
            t.assert_eq_int("parameterized SELECT returns 1 row", r.rows.len(), 1)
            match r.rows.len() == 1
                true => t.assert_eq_string("parameterized SELECT value", opt_str(r.rows.get(0).values.get(0)), "bob")
                false => ()

    # ── Error path: query against a nonexistent table, then verify the ──────
    # connection is still usable afterward (Sync/ReadyForQuery resync).
    match pg.query(conn, "SELECT * FROM leo_pg_client_test_nonexistent_xyz")
        Ok(r: PgResult) => t.assert_true("query against a nonexistent table must return Err", false)
        Err(e: PgError) => t.assert_true("error message mentions the bad relation", found_substring(e.message, "leo_pg_client_test_nonexistent_xyz"))

    match pg.query(conn, "SELECT count(*) FROM leo_pg_client_test_tbl")
        Err(e: PgError) => t.assert_true("connection must still be usable after an ErrorResponse (" + e.message + ")", false)
        Ok(r: PgResult) => t.assert_eq_string("row count after error-path recovery", opt_str(r.rows.get(0).values.get(0)), "2")

    # ── Transaction: BEGIN/ROLLBACK must not persist ─────────────────────
    match pg.query(conn, "BEGIN")
        Err(e: PgError) => t.assert_true("BEGIN must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    match pg.query_params(conn, "INSERT INTO leo_pg_client_test_tbl (id, name, note) VALUES ($1, $2, $3)", [Some("3"), Some("carol"), None])
        Err(e: PgError) => t.assert_true("INSERT inside transaction must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    match pg.query(conn, "ROLLBACK")
        Err(e: PgError) => t.assert_true("ROLLBACK must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    match pg.query(conn, "SELECT count(*) FROM leo_pg_client_test_tbl WHERE id = 3")
        Err(e: PgError) => t.assert_true("post-rollback SELECT must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => t.assert_eq_string("row 3 must NOT exist after ROLLBACK", opt_str(r.rows.get(0).values.get(0)), "0")

    # ── Transaction: BEGIN/COMMIT must persist ───────────────────────────
    match pg.query(conn, "BEGIN")
        Err(e: PgError) => t.assert_true("BEGIN (2) must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    match pg.query_params(conn, "INSERT INTO leo_pg_client_test_tbl (id, name, note) VALUES ($1, $2, $3)", [Some("4"), Some("dave"), None])
        Err(e: PgError) => t.assert_true("INSERT inside transaction (2) must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    match pg.query(conn, "COMMIT")
        Err(e: PgError) => t.assert_true("COMMIT must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    match pg.query(conn, "SELECT count(*) FROM leo_pg_client_test_tbl WHERE id = 4")
        Err(e: PgError) => t.assert_true("post-commit SELECT must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => t.assert_eq_string("row 4 must exist after COMMIT", opt_str(r.rows.get(0).values.get(0)), "1")

    # ── Cleanup ────────────────────────────────────────────────────────────
    match pg.query(conn, "DROP TABLE leo_pg_client_test_tbl")
        Err(e: PgError) => t.assert_true("cleanup DROP TABLE must succeed (" + e.message + ")", false)
        Ok(r: PgResult) => ()
    pg.close(conn)
    return ()

fn opt_str(v: Option(String)) -> String
    match v
        Some(s: String) => return s
        None => return "<null>"

fn is_none(v: Option(String)) -> Bool
    match v
        Some(s: String) => return false
        None => return true

fn found_substring(haystack: String, needle: String) -> Bool
    match core.strings.index_of(haystack, needle)
        Some(i: Int) => return true
        None => return false
