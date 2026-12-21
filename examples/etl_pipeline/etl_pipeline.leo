# examples/etl_pipeline/etl_pipeline.leo — the second of the batch of
# "real programs" written specifically to find compiler/runtime bugs by
# writing genuine applications rather than one SDK module at a time
# (docs/status.md, "we discover bugs when we write programs" — see
# examples/chat_room_server.leo, demo #1, for Bug #1/#2 found that way).
#
# A real ETL pipeline: pull raw records from a CSV file, transform them
# through several stages (parse+validate, enrich) with `Result`-based
# error handling that routes malformed rows to a reject log instead of
# aborting the run, then load the survivors into a real local PostgreSQL
# server and verify the load with a real SELECT count(*).
#
# `db.postgres.postgres` is a real fetched dependency, not in-tree code —
# this directory's own `leonardo.toml` declares it (see that file: a git
# dependency on https://github.com/leonardo-lang-dev/packages, `path =
# "postgres"` picking out this one package from that public monorepo —
# see docs/package-manager.md §2's "a git repo with multiple packages"),
# and `runtime/demo_etl_pipeline.sh` runs the actual package-manager flow
# (docs/package-manager.md): `leonardo pkgmgr/leonardo-fetch.zip
# tools.pkgmgr.cli` from this directory resolves+compiles it into
# `leonardo.lock`, then `leonardo-c run` picks it up automatically. This
# is deliberately the reference example for that flow — every other
# example that needs an external package (examples/kv_store, `s3` from
# the same monorepo, `path = "s3"`) is wired the identical way.
#
# Stresses, deliberately, combinations the existing examples/tests don't
# exercise together: a `Stream(String)`/`Cursor(String)` source stage
# reading a real file (not a hardcoded `push` sequence like every
# existing stream test), `Result(Int)`/`Result(Float)` propagation
# through a multi-step parse chain (`String as Int`/`String as Float`'s
# own fallible casts, docs/cast-table.md), and
# `type`-record accumulation into `Array(T)` across a `loop` (the exact
# family Bug #1/#2 above were found in — written the natural way here,
# not specifically to retrigger either fix, but real coverage of both
# is a welcome side effect).
#
# Run:
#   runtime/demo_etl_pipeline.sh
# (fetches db.postgres via the package manager and starts/creates a
# throwaway local PostgreSQL role+database — see that script for the
# exact setup). Can also be run manually once `leonardo.lock` exists
# (run the fetch step in the header comment above first): `leonardo-c
# run examples/etl_pipeline/etl_pipeline.leo` from the repo root (CSV
# path below is repo-root-relative).
module examples.etl_pipeline

import core.strings
import core.bytes
import io.console
import os.fs
import os.process
import db.postgres.postgres as pg

fn env_or(name: String, fallback: String) -> String
    match os.process.env(name)
        Some(v: String) => return v
        None => return fallback

# ── Domain types ─────────────────────────────────────────────────────────

type Reading(id: Int, device_id: String, ts: Int, reading_type: String, value: Float)
type EnrichedReading(reading: Reading, value_scaled: Float, is_anomaly: Bool)

# ── Stage 2+3 helpers: parse+validate, then enrich ──────────────────────

fn parse_row(line: String) -> Result(Reading)
    Array(String): fields = core.strings.split(line, ",")
    match fields.len() == 5
        false => return Err("expected 5 fields, got " + (fields.len() as String) + ": " + line)
        true => ()

    String: id_s = core.strings.trim(fields.get(0))
    String: device_id = core.strings.trim(fields.get(1))
    String: ts_s = core.strings.trim(fields.get(2))
    String: reading_type = core.strings.trim(fields.get(3))
    String: value_s = core.strings.trim(fields.get(4))

    match id_s as Int
        Err(bad: String) => return Err("bad id '" + id_s + "': " + bad)
        Ok(id: Int) =>
            match ts_s as Int
                Err(bad: String) => return Err("bad ts '" + ts_s + "': " + bad)
                Ok(ts: Int) =>
                    match value_s as Float
                        Err(bad: String) => return Err("bad value '" + value_s + "': " + bad)
                        Ok(value: Float) =>
                            return Ok(Reading(id: id, device_id: device_id, ts: ts, reading_type: reading_type, value: value))

fn threshold_for(reading_type: String) -> Float
    match reading_type == "temperature"
        true => return 35.0
        false => ()
    match reading_type == "humidity"
        true => return 90.0
        false => ()
    match reading_type == "pressure"
        true => return 1050.0
        false => ()
    return 1000000.0

fn unit_scale_for(reading_type: String) -> Float
    match reading_type == "pressure"
        true => return 0.01
        false => ()
    return 1.0

fn enrich(r: Reading) -> EnrichedReading
    Float: threshold = threshold_for(r.reading_type)
    Bool: anomaly = r.value > threshold
    Float: scaled = r.value * unit_scale_for(r.reading_type)
    return EnrichedReading(reading: r, value_scaled: scaled, is_anomaly: anomaly)

# ── Stage 1: source stream — reads the real CSV file once, pushes each
# non-header, non-blank data line. Genuine Stream(String)/Cursor(String)
# usage (not a hardcoded push sequence): the loop/match/push/close shape
# is exactly docs/leonardo-spec.md's own module-level stream example,
# just with a real file behind it instead of `read_market()`. ──────────

stream csv_lines(String)
    String: path = env_or("ETL_CSV_PATH", "examples/etl_pipeline/etl_pipeline_data.csv")
    match os.fs.open_read(path)
        Err(e: IOError) =>
            close
        Ok(f: File) =>
            Array(Byte): data = f.read_all()
            f.close()
            String: text = core.bytes.to_string(data)
            Array(String): all_lines = core.strings.lines(text)
            Int: i = 0
            Int: n = all_lines.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match i == 0
                    true => ()
                    false =>
                        String: line = core.strings.trim(all_lines.get(i))
                        match core.strings.is_empty(line)
                            true => ()
                            false => push line
                i = i + 1
            close

# ── Stage 4: load into PostgreSQL, then verify with a real SELECT ───────

fn opt_str(v: Option(String)) -> String
    match v
        Some(s: String) => return s
        None => return "<null>"

fn load_and_verify(conn: PgConnection, batch: Array(EnrichedReading)) -> Int
    match pg.query(conn, "DROP TABLE IF EXISTS etl_readings")
        Err(e: PgError) =>
            io.console.eprintln("DROP TABLE failed: " + e.message)
            return 1
        Ok(r: PgResult) => ()

    match pg.query(conn, "CREATE TABLE etl_readings (id INTEGER PRIMARY KEY, device_id TEXT NOT NULL, ts BIGINT NOT NULL, reading_type TEXT NOT NULL, value DOUBLE PRECISION NOT NULL, value_scaled DOUBLE PRECISION NOT NULL, is_anomaly BOOLEAN NOT NULL)")
        Err(e: PgError) =>
            io.console.eprintln("CREATE TABLE failed: " + e.message)
            return 1
        Ok(r: PgResult) => ()

    Int: loaded = 0
    Int: i = 0
    loop
        match i >= batch.len()
            true => break
            false => ()
        EnrichedReading: e = batch.get(i)
        match pg.query_params(conn,
            "INSERT INTO etl_readings (id, device_id, ts, reading_type, value, value_scaled, is_anomaly) VALUES ($1, $2, $3, $4, $5, $6, $7)",
            [Some(e.reading.id as String), Some(e.reading.device_id), Some(e.reading.ts as String), Some(e.reading.reading_type), Some(e.reading.value as String), Some(e.value_scaled as String), Some(e.is_anomaly as String)])
            Err(err: PgError) =>
                io.console.eprintln("insert failed for id " + (e.reading.id as String) + ": " + err.message)
            Ok(r: PgResult) =>
                loaded = loaded + r.rows_affected
        i = i + 1

    io.console.println("loaded " + (loaded as String) + " row(s) into etl_readings")

    match pg.query(conn, "SELECT count(*) FROM etl_readings")
        Err(e: PgError) =>
            io.console.eprintln("verify SELECT failed: " + e.message)
            pg.close(conn)
            return 1
        Ok(r: PgResult) =>
            String: count_s = opt_str(r.rows.get(0).values.get(0))
            io.console.println("verified: etl_readings now has " + count_s + " row(s)")
            pg.close(conn)
            match count_s == (loaded as String)
                true =>
                    io.console.println("=== ETL pipeline demo: OK ===")
                    return 0
                false =>
                    io.console.eprintln("MISMATCH: loaded " + (loaded as String) + " but table reports " + count_s)
                    return 1

# ── Entry point: run the whole pipeline, source through sink ───────────

public fn run() -> Int
    io.console.println("=== ETL pipeline demo: CSV -> parse/validate -> enrich -> PostgreSQL ===")

    Cursor(String): lines_cur = csv_lines.subscribe()
    start stream csv_lines

    Int: read_count = 0
    Int: parsed_ok = 0
    Array(String): rejects = []
    Array(EnrichedReading): batch = []

    loop
        match lines_cur.read()
            None => break
            Some(line: String) =>
                read_count = read_count + 1
                match parse_row(line)
                    Err(msg: String) =>
                        rejects = rejects + [msg]
                    Ok(r: Reading) =>
                        parsed_ok = parsed_ok + 1
                        batch = batch + [enrich(r)]

    io.console.println("read " + (read_count as String) + " data row(s), parsed " + (parsed_ok as String) + " ok, rejected " + (rejects.len() as String))

    Int: ri = 0
    loop
        match ri >= rejects.len()
            true => break
            false => ()
        io.console.println("  reject: " + rejects.get(ri))
        ri = ri + 1

    PgConfig: cfg = PgConfig(
        host: env_or("ETL_PG_HOST", "127.0.0.1"),
        port: 5432,
        user: env_or("ETL_PG_USER", "leo_etl_demo"),
        password: env_or("ETL_PG_PASSWORD", "leo_etl_demo_pw"),
        database: env_or("ETL_PG_DB", "leo_etl_demo"),
        sslmode: "disable",
        application_name: "leo_etl_pipeline_demo")

    match pg.connect(cfg)
        Err(e: PgError) =>
            io.console.eprintln("postgres connect failed: " + e.message)
            return 1
        Ok(conn: PgConnection) =>
            return load_and_verify(conn, batch)
