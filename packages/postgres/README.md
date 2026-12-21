# db.postgres — PostgreSQL client for Leonardo

Pure Leonardo, built on `net.tcp`/`net.tls` + `crypto.scram`. Two modules:

- **`message.leo`** (`db.postgres.message`) — PostgreSQL frontend/backend
  protocol v3 wire framing
  (https://www.postgresql.org/docs/current/protocol-message-formats.html).
  Pure marshaling, no socket I/O at all.
- **`postgres.leo`** (`db.postgres.postgres`) — connection + query API on
  top of `message.leo`'s wire framing: `connect`/`connect_plain`
  (SCRAM-SHA-256 authentication via `crypto.scram`), parameterized
  queries, the Simple and Extended Query Protocol, transactions, `close`.

## Usage

```leonardo
import db.postgres.postgres as pg

PgConfig: config = PgConfig(host: "localhost", port: 5432, user: "myuser", password: "mypassword", database: "mydb", sslmode: "disable", application_name: "myapp")

match pg.connect(config)
    Ok(conn: PgConnection) =>
        match pg.query_params(conn, "SELECT id, name FROM users WHERE id = $1", [Some("1")])
            Ok(result: PgResult) => ()
            Err(e: PgError) => print("query failed: " + e.message)
    Err(e: PgError) => print("connect failed: " + e.message)
```

## Scope (v1)

- **`sslmode=disable` only** — plaintext TCP. `require`/`prefer` report an
  honest "not supported yet" error rather than silently connecting in the
  clear: TLS would need upgrading an already-connected TCP socket in
  place, which `net.tls` doesn't expose today.
- **SCRAM-SHA-256 authentication only** — no `md5`, no `trust`, no
  Kerberos/GSSAPI.
- **Simple + Extended Query Protocol**, no `COPY`, no LISTEN/NOTIFY.

These are documented, deliberate v1 gaps, not oversights — the same
category as `s3.s3`'s own scope notes.

## Testing

`message_test.leo` is hermetic — pure wire-framing round-trips, no
network. `pg_client_test.leo` is a real end-to-end integration test — no
mocking, run against a genuinely running PostgreSQL server. See
`runtime/demo_postgres_smoke.sh` in the main
[leonardo](https://github.com/gbuccini/leonardo) repo, which builds and
runs the full test against a local PostgreSQL instance.
