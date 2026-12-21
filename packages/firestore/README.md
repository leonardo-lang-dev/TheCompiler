# gcp.firestore — Google Cloud Firestore REST client for Leonardo

Pure Leonardo, built on `net.http` + `core.json`. Four package modules,
plus the shared SDK auth module every GCP package uses:

- **`value.leo`** (`gcp.firestore.value`) — `FirestoreValue`, a tagged
  type covering every Firestore wire variant (null/boolean/integer/
  double/string/bytes/timestamp/reference/geoPoint/array/map), plus its
  JSON encode/decode. Pure marshaling, no I/O — mirrors
  `db.postgres.message`'s/`s3.sigv4`'s own "wire framing, no transport"
  split.
- **`document.leo`** (`gcp.firestore.document`) — `Document`, the
  name/fields/createTime/updateTime envelope around a field bag, plus
  path-building helpers (document-ID percent-encoding, collection/ID
  joining).
- **`gcp.auth`** (`sdk/gcp/auth.leo`, shared with `gcp.secretmanager`/
  `gcp.pubsub` — not a package-local file) — `Credentials`: a static
  bearer token, one auto-fetched from the GCE/GKE metadata server, or
  one exchanged from a service-account JSON key via JWT-bearer.
- **`query.leo`** (`gcp.firestore.query`) — `Query`: a `where`/`order_by`/
  `limit`/`offset`/cursor (`start_at`/`start_after`/`end_before`/
  `end_at`) builder, scoped to a top-level collection, a subcollection
  nested under a specific document, or a collection-group
  (`collection_group()`), plus its `StructuredQuery` JSON encoding, for
  `firestore.run_query`; `AggregationQuery`: `count`/`sum`/`avg` over a
  `Query`, plus its `StructuredAggregationQuery` JSON encoding, for
  `firestore.run_aggregation_query`.
- **`firestore.leo`** (`gcp.firestore.firestore`) — the actual client:
  `get`/`create`/`update`/`delete`/`list`/`run_query`/
  `run_aggregation_query`.

## Usage

```leonardo
import gcp.firestore.value as value
import gcp.firestore.document as document
import gcp.auth as auth
import gcp.firestore.firestore as firestore
import gcp.firestore.query as query

Credentials: creds = auth.static_token("...")   # or auth.metadata_server()
FirestoreClient: c = firestore.new_client(
    "my-gcp-project", "(default)", creds, firestore.PRODUCTION_API_BASE)

HashMap(String, FirestoreValue): fields = document.new_fields()
fields.set("name", value.fv_string("Ada Lovelace"))
fields.set("age", value.fv_int(36))

match firestore.create(c, "users", "ada", fields)
    Ok(doc: Document) => print("created: " + doc.name)
    Err(e: FirestoreError) => print("failed: " + e.message)

match firestore.get(c, "users", "ada")
    Ok(doc: Document) =>
        match doc.fields.get("name")
            Some(v: FirestoreValue) => print(v.as_string())
            None => ()
    Err(e: FirestoreError) => ()

# Structured query: `Query` is an explicitly-immutable value — where()/
# order_by()/limit() each return a NEW Query, so chain by nesting calls
# (Leonardo has no `self`, so there is no fluent q.where(...).limit(...)
# method-chaining syntax on an interface here). new_query's first argument
# is the PARENT document path ("" for a top-level collection).
Query: q = query.limit(
    query.order_by(
        query.where(query.new_query("", "users"), "age", ">=", value.fv_int(21)),
        "age", "asc"),
    10)
match firestore.run_query(c, q)
    Ok(docs: Array(Document)) => print((docs.len() as String) + " matched")
    Err(e: FirestoreError) => print("failed: " + e.message)

# Subcollection query: pass the PARENT DOCUMENT's path as new_query's
# first argument instead of "" — e.g. every order under user "ada"
# (users/ada/orders). collection_id is always a bare segment ("orders"),
# never the full path — Firestore's wire format rejects a "/"-joined
# collectionId outright.
Query: orders_q = query.new_query("users/ada", "orders")
match firestore.run_query(c, orders_q)
    Ok(docs: Array(Document)) => print((docs.len() as String) + " orders")
    Err(e: FirestoreError) => print("failed: " + e.message)

# Aggregation query: count()/sum()/avg() over a Query's own where/
# order_by/limit — same explicitly-immutable, nest-by-calling shape.
# Firestore has no GROUP BY, so the result is always exactly one row —
# read back by the alias given to each aggregation.
AggregationQuery: aq = query.avg(
    query.sum(
        query.count(query.new_aggregation_query(query.new_query("users/ada", "orders")), "n"),
        "total", "amount"),
    "average", "amount")
match firestore.run_aggregation_query(c, aq)
    Ok(result: HashMap(String, FirestoreValue)) =>
        match result.get("n")
            Some(v: FirestoreValue) => print("count: " + (v.as_int() as String))
            None => ()
    Err(e: FirestoreError) => print("failed: " + e.message)

# Collection-group query: collection_group() searches every "orders"
# collection at any depth, not just the one directly under parent_path —
# e.g. every user's own orders subcollection, database-wide, in one call.
# Combines with parent_path rather than replacing it: "" (the default)
# means "the whole database"; a specific document path narrows the
# search to that document's own subtree instead.
Query: cg_q = query.collection_group(query.new_query("", "orders"))
match firestore.run_query(c, cg_q)
    Ok(docs: Array(Document)) => print((docs.len() as String) + " orders across every user")
    Err(e: FirestoreError) => print("failed: " + e.message)

# Cursor-based pagination: run_query returns its whole result set in one
# call, so paging through a large one is done with start_after — take the
# LAST document's own order_by field values from the previous page and
# pass them to start_after for the next page's Query. start_at/end_at are
# INCLUSIVE of the given values; start_after/end_before are EXCLUSIVE.
Query: page1 = query.limit(query.order_by(query.new_query("", "users"), "age", "asc"), 20)
match firestore.run_query(c, page1)
    Ok(docs: Array(Document)) =>
        match docs.len() > 0
            true =>
                match docs.get(docs.len() - 1).fields.get("age")
                    Some(last_age: FirestoreValue) =>
                        Query: page2 = query.limit(query.start_after(query.order_by(query.new_query("", "users"), "age", "asc"), [last_age]), 20)
                        match firestore.run_query(c, page2)
                            Ok(more: Array(Document)) => print((more.len() as String) + " more")
                            Err(e: FirestoreError) => print("failed: " + e.message)
                    None => ()
            false => ()
    Err(e: FirestoreError) => print("failed: " + e.message)
```

## Scope (v1)

- **Single-document CRUD + list + structured queries + aggregation
  queries.** `run_query` supports `where` filters (any of `==`, `!=`,
  `<`, `<=`, `>`, `>=`, `array-contains`, `array-contains-any`, `in`,
  `not-in`, ANDed together — Firestore itself has no OR), `order_by`,
  `limit`, `offset`, and cursor-based pagination
  (`start_at`/`start_after`/`end_before`/`end_at` — Firestore's own
  recommended alternative to `offset` for paging through a large result
  set, since `offset` still costs the server O(offset) work reading and
  discarding the skipped documents), against a top-level collection, a
  subcollection nested under a specific document
  (`query.new_query(parent_path, collection_id)` — pass `""` for a
  top-level collection, or e.g. `"users/u1"` for the subcollection nested
  under that document), or a COLLECTION-GROUP query
  (`query.collection_group(q)` — every collection sharing `collection_id`
  at any depth, combined with `parent_path` rather than replacing it: `""`
  searches the whole database, a specific document path narrows the
  search to that document's own subtree). `run_aggregation_query` supports
  `count()`/`sum(field)`/`avg(field)` (any combination, over the same
  `where`-filtered/subcollection-scoped/collection-group `Query`) —
  Firestore has no GROUP BY, so the result is always exactly one row,
  keyed by each aggregation's own caller-chosen alias. No transactions,
  no batch ops (`batchGet`/`batchWrite`).
- **No real-time `Listen`.** Confirmed, not just suspected — Google's own
  API Discovery doc says this method is only available via gRPC or
  WebChannel, never REST, and a direct request to `.../documents:listen`
  against the local emulator 404s outright. gRPC would need three things
  Leonardo has none of today: an HTTP/2 CLIENT (`net.http2` is
  server-side only), a Protobuf wire-format codec (none exists anywhere
  in this SDK), and Firestore's own `.proto` message schemas hand-coded
  on top. Backlogged — see `docs/gcp-firestore-design.md`'s "Real-time
  Listen — confirmed hard blocker, backlog" section for the full
  investigation.
- **Three auth modes**, via the shared `gcp.auth` module (see above):
  static token (works anywhere), GCE/GKE metadata-server auto-fetch
  (only resolves from real GCP compute — see `gcp.auth`'s own header
  comment), and the service-account-JSON-key JWT-bearer flow
  (`auth.service_account_key`, works anywhere, no GCP compute needed).

These are the same category of documented, deliberate v1 gaps as
`s3.s3`'s own "no multipart upload, no presigned URLs" note and
`db.postgres.postgres.leo`'s own `sslmode=disable`-only note — not
oversights. See `docs/gcp-firestore-design.md` for the full design
rationale, including a compiler bug this package's own `value.leo`
surfaced and that is now fixed at the source (documented there in
detail, not repeated here).

## Testing

`value_test.leo` (38 assertions), `document_test.leo` (18 assertions),
and `query_test.leo` (49 assertions, including 7 for aggregation-query
encoding, 8 for collection-group-query encoding, and 11 for
cursor/offset encoding) are hermetic — no network, fixed wire-JSON
vectors, run directly under the JIT runtime. `gcp.auth` itself is
tested once, centrally, in `tests/sdk_gcp_auth_test.leo` (8 assertions,
shared with every other package that imports it) rather than
per-package — hermetic in the sense that it needs no test double: the
static-token and service-account-key-JSON-validation paths need no
network at all, the service-account-key JWT-bearer path is a real,
non-mocked round trip against Google's production token endpoint, and
the metadata-server path is exercised against its real, documented
off-GCP failure mode (`metadata.google.internal` genuinely doesn't
resolve outside GCP compute) rather than mocked.

`firestore_client_test.leo` is a real end-to-end integration test — no
mocking, run against a genuinely running Firestore emulator (the
official `gcloud emulators firestore start`, part of the Google Cloud
SDK). See `runtime/demo_firestore_smoke.sh`, which starts the emulator
if it isn't already running, builds, and runs the full test:

```
runtime/demo_firestore_smoke.sh
```
