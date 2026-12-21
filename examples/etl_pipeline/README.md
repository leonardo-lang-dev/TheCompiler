# ETL pipeline — CSV → parse/validate → enrich → PostgreSQL

A real ETL pipeline, not a toy: a `Stream(String)`/`Cursor(String)` stage
reads `etl_pipeline_data.csv` line by line, a parse+validate stage turns
each line into a `Reading` or routes it to a reject log (`Result`-based
error handling — malformed rows never abort the run), an enrich stage
computes a scaled value and flags anomalies, and the survivors are
loaded into a real local PostgreSQL server with a `SELECT count(*)`
verifying the load afterward.

This is also the reference example for depending on an external
Leonardo package the real way: `db.postgres` (SCRAM-SHA-256 auth,
parameterized queries, the Extended Query Protocol) is fetched via the
package manager (`docs/package-manager.md`) from
[`leonardo-lang-dev/packages`](https://github.com/leonardo-lang-dev/packages)
— a public monorepo of several independent Leonardo packages, of which
`postgres/` is one (`path = "postgres"` in `leonardo.toml` picks it out
— see `docs/package-manager.md` §2's "a git repo with multiple
packages"). `examples/kv_store/` is wired the identical way for `s3`
(same repo, `path = "s3"`).

`leonardo.lock` is already checked in here, resolved against a real run
of the fetch step below — you don't have to run it yourself just to
build/run this example. Re-run it only if you change `leonardo.toml`
(a different `rev`, say) or want to re-resolve a floating `rev` like
`main` to its current commit (`LEONARDO_FETCH_UPDATE=true`).

## Prerequisites

- This repo built: `cargo build` (compiler) and `make -C runtime` (SDK
  + runtime + package-manager zip) from the repo root.
- A local PostgreSQL server (`pg_isready`/`psql` on `PATH`), password
  encryption `scram-sha-256` — Postgres 16's own default.
- Network access to github.com, if you do re-run the fetch step.

## Run it

The one-command version, which also stands up a throwaway Postgres
role/database for you:

```bash
runtime/demo_etl_pipeline.sh
```

Or by hand, from the repo root:

```bash
# 0. Anchor on the repo root so the paths below are correct regardless
#    of a `leonardo`/`leonardo-c` PATH install — substitute your own
#    build if you're not using this dev checkout's target/debug one.
ROOT="$(pwd)"
LOADER="$ROOT/runtime/leonardo"
COMPILER="$ROOT/target/debug/leonardo-c"

# 1. (Optional — leonardo.lock is already checked in.) Re-resolve
#    db_postgres and rewrite leonardo.lock. tools.pkgmgr.cli reads
#    leonardo.toml from the CURRENT directory — it must be
#    examples/etl_pipeline, not the repo root — while the zip path
#    argument is resolved relative to THAT same directory, which is why
#    both are given as absolute paths here.
cd "$ROOT/examples/etl_pipeline"
"$LOADER" "$ROOT/runtime/pkgmgr/leonardo-fetch.zip" tools.pkgmgr.cli
cd "$ROOT"

# 2. Have a database ready (skip if you already have one):
sudo -u postgres psql -c "CREATE ROLE leo_etl_demo LOGIN PASSWORD 'leo_etl_demo_pw';"
sudo -u postgres psql -c "CREATE DATABASE leo_etl_demo OWNER leo_etl_demo;"

# 3. Build and run. `leonardo-c run`, not a separate `build` +
#    `leonardo <zip> <module>` — the latter compiles db_postgres as an
#    externally-provided `--dep=` package but never automatically loads
#    it back at runtime (the loader needs an explicit `--pkg=<dep-zip>`
#    for that, which `run` already threads through internally).
ETL_PG_HOST=127.0.0.1 ETL_PG_USER=leo_etl_demo \
ETL_PG_PASSWORD=leo_etl_demo_pw ETL_PG_DB=leo_etl_demo \
    "$COMPILER" run examples/etl_pipeline/etl_pipeline.leo
```

A dev checkout like this one doesn't have the flat `sdk/`/`sdk.zip`/
`leonardo`/`default-driver` layout a real install has — if step 1 fails
looking for those, see `runtime/demo_etl_pipeline.sh`'s `LEO_HOME`
shim (it assembles one from this checkout's own build output before
running the identical fetch step) and set `LEO_HOME` the same way.
Step 3 can build/run from any directory, since `leonardo-c build`/`run`
walk up from the entry file looking for `leonardo.toml` — only step 1's
own "must be the current directory" rule is this strict.

Every env var above has a default (`127.0.0.1` / `leo_etl_demo` /
`leo_etl_demo_pw` / `leo_etl_demo`, matching the throwaway role/db
above) — set them to point at any other reachable server instead.
`ETL_CSV_PATH` (default `examples/etl_pipeline/etl_pipeline_data.csv`)
overrides the source file.

## Expected output

Verified against a real run, with the checked-in `etl_pipeline_data.csv`
(12 data rows, 3 deliberately malformed — a missing field, a non-numeric
timestamp, a non-numeric value):

```
=== ETL pipeline demo: CSV -> parse/validate -> enrich -> PostgreSQL ===
read 12 data row(s), parsed 9 ok, rejected 3
  reject: expected 5 fields, got 4: 8,bad-row-missing-field,1700000008,temperature
  reject: bad ts 'not-a-timestamp': not-a-timestamp
  reject: bad value 'not-a-number': not-a-number
loaded 9 row(s) into etl_readings
verified: etl_readings now has 9 row(s)
=== ETL pipeline demo: OK ===
```

(Row counts change if `etl_pipeline_data.csv` or `ETL_CSV_PATH` does.)

## Troubleshooting

- **`declares dependencies but no leonardo.lock was found next to it`**
  — the checked-in `leonardo.lock` is missing or was deleted; run step 1
  above to regenerate it.
- **package manager exits non-zero fetching `db_postgres`** — almost
  always network access to github.com; confirm with `git ls-remote
  https://github.com/leonardo-lang-dev/packages`.
- **`postgres connect failed`** — check the `ETL_PG_*` env vars against
  whatever role/database actually exists, and that
  `password_encryption=scram-sha-256` (this client speaks SCRAM-SHA-256
  only — no `md5`, no `trust`).
