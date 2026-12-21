# KV store — a CRUD REST API backed by real S3 persistence

A small key-value HTTP API (`PUT`/`GET`/`DELETE /kv/{key}`, `GET /kv` to
list, `GET /health`) where every value is stored as one S3 object —
genuinely durable across process restarts, not an in-memory `HashMap`
wearing an S3 costume. `kill -9` the server and restart it: everything
already `PUT` is still there.

`s3` (`s3.sigv4`/`s3.s3` — AWS Signature V4 request signing plus a REST
client over `net.http`) is fetched via the package manager
(`docs/package-manager.md`) from
[`leonardo-lang-dev/packages`](https://github.com/leonardo-lang-dev/packages)
— a public monorepo of several independent Leonardo packages, of which
`s3/` is one (`path = "s3"` in `leonardo.toml` picks it out — see
`docs/package-manager.md` §2's "a git repo with multiple packages"). See
`examples/etl_pipeline/`'s own README for the identical pattern applied
to `db.postgres` (same repo, `path = "postgres"`).

`leonardo.lock` is already checked in here, resolved against a real run
of the fetch step below — you don't have to run it yourself just to
build/run this example. Re-run it only if you change `leonardo.toml` or
want to re-resolve a floating `rev` like `main` to its current commit
(`LEONARDO_FETCH_UPDATE=true`).

## Prerequisites

- This repo built: `cargo build` (compiler) and `make -C runtime` (SDK
  + runtime + package-manager zip) from the repo root.
- `moto_server` — a real local AWS-API-compatible mock, so nothing here
  ever touches a real AWS account: `pip3 install moto[server]`.
- Network access to github.com, if you do re-run the fetch step.

## Run it

The one-command version, which also starts `moto_server` for you and
proves persistence with a real `kill -9` + restart:

```bash
runtime/demo_kv_store.sh
```

Or by hand, from the repo root:

```bash
# 0. Anchor on the repo root so the paths below are correct regardless
#    of a `leonardo`/`leonardo-c` PATH install — substitute your own
#    build if you're not using this dev checkout's target/debug one.
ROOT="$(pwd)"
LOADER="$ROOT/runtime/leonardo"
COMPILER="$ROOT/target/debug/leonardo-c"

# 1. (Optional — leonardo.lock is already checked in.) Re-resolve s3 and
#    rewrite leonardo.lock. tools.pkgmgr.cli reads leonardo.toml from
#    the CURRENT directory — it must be examples/kv_store, not the repo
#    root — while the zip path argument is resolved relative to THAT
#    same directory, which is why both are given as absolute paths here.
cd "$ROOT/examples/kv_store"
"$LOADER" "$ROOT/runtime/pkgmgr/leonardo-fetch.zip" tools.pkgmgr.cli
cd "$ROOT"

# 2. Start the S3-compatible mock.
moto_server -p 5001 &

# 3. Build and run. `leonardo-c run`, not a separate `build` +
#    `leonardo <zip> <module>` — the latter compiles s3 as an
#    externally-provided `--dep=` package but never automatically loads
#    it back at runtime (the loader needs an explicit `--pkg=<dep-zip>`
#    for that, which `run` already threads through internally).
KV_S3_ENDPOINT=http://127.0.0.1:5001 KV_S3_BUCKET=leo-kv-store-demo \
    "$COMPILER" run examples/kv_store/main.leo
```

A dev checkout like this one doesn't have the flat `sdk/`/`sdk.zip`/
`leonardo`/`default-driver` layout a real install has — if step 1 fails
looking for those, see `runtime/demo_kv_store.sh`'s `LEO_HOME` shim (it
assembles one from this checkout's own build output before running the
identical fetch step) and set `LEO_HOME` the same way. Step 3 can
build/run from any directory, since `leonardo-c build`/`run` walk up
from the entry file looking for `leonardo.toml` — only step 1's own
"must be the current directory" rule is this strict.

Env vars, all optional: `PORT` (default `8091`), `KV_S3_ENDPOINT`
(default `http://127.0.0.1:5001`), `KV_S3_BUCKET` (default
`leo-kv-store` — created automatically at startup if it doesn't already
exist; a pre-existing bucket, e.g. from a prior run, is left alone),
`KV_S3_ACCESS_KEY`/`KV_S3_SECRET_KEY` (default dummy `testkey`/
`testsecret` — moto never checks these), `KV_S3_REGION` (default
`us-east-1`).

## Try it

```bash
curl http://127.0.0.1:8091/health
# {"status":"ok"}

curl -X PUT -d '{"value":"hello world"}' http://127.0.0.1:8091/kv/greeting
# {"key":"greeting","stored":true}

curl http://127.0.0.1:8091/kv/greeting
# {"key":"greeting","value":"hello world"}

curl http://127.0.0.1:8091/kv
# {"keys":["greeting"]}

curl -X DELETE http://127.0.0.1:8091/kv/greeting
# {"key":"greeting","deleted":true}

curl http://127.0.0.1:8091/kv/greeting
# {"error":"no such key"}  (HTTP 404)
```

## Troubleshooting

- **`declares dependencies but no leonardo.lock was found next to it`**
  — the checked-in `leonardo.lock` is missing or was deleted; run step 1
  above to regenerate it.
- **package manager exits non-zero fetching `s3`** — almost always
  network access to github.com; confirm with `git ls-remote
  https://github.com/leonardo-lang-dev/packages`.
- **connection refused on port 5001** — `moto_server` isn't running, or
  `KV_S3_ENDPOINT` points somewhere else.
