# gcp.pubsub — Google Cloud Pub/Sub REST client for Leonardo

Pure Leonardo, built on `net.http` + `core.json`. Three package
modules, plus the shared SDK auth module every GCP package uses:

- **`topic.leo`** (`gcp.pubsub.topic`) — `Topic`/`PubsubMessage` wire
  types plus their JSON marshaling (`encode_topic_body`/`decode_topic`,
  `encode_publish_body`/`decode_publish_response`, `decode_message`).
  Pure, no I/O.
- **`subscription.leo`** (`gcp.pubsub.subscription`) —
  `Subscription`/`ReceivedMessage`/`Snapshot`/`ExpirationPolicy`/
  `RetryPolicy`/`DeadLetterPolicy` wire types plus their JSON marshaling
  (`encode_subscription_body`/`decode_subscription`,
  `decode_pull_response`, `encode_create_snapshot_body`/
  `decode_snapshot`). Pure, no I/O.
- **`gcp.auth`** (`sdk/gcp/auth.leo`, shared with `gcp.firestore`/
  `gcp.secretmanager` — not a package-local file) — `Credentials`: a
  static bearer token, one auto-fetched from the GCE/GKE metadata
  server, or one exchanged from a service-account JSON key via
  JWT-bearer.
- **`pubsub.leo`** (`gcp.pubsub.pubsub`) — the actual client: topic/
  subscription/snapshot `create`/`get`/`delete`/`list`, `publish`,
  `pull`, `acknowledge`, `modify_ack_deadline`,
  `seek_to_time`/`seek_to_snapshot`.

## Usage

```leonardo
import gcp.auth as auth
import gcp.pubsub.topic as topic
import gcp.pubsub.subscription as subscription
import gcp.pubsub.pubsub as pubsub

Credentials: creds = auth.static_token("...")   # or auth.metadata_server(), or auth.service_account_key(...)
PubsubClient: c = pubsub.new_client(
    "my-gcp-project", creds, pubsub.PRODUCTION_API_BASE)

match pubsub.create_topic(c, "orders")
    Ok(t: Topic) => print("created: " + t.name)
    Err(e: PubsubError) => print("failed: " + e.message)

# A subscription only receives messages published AFTER it exists —
# create it before publishing, not after.
Subscription: sub_req = subscription.new_subscription(pubsub.topic_full_name("my-gcp-project", "orders"))
match pubsub.create_subscription(c, "orders-worker", sub_req)
    Ok(s: Subscription) => print("subscribed: " + s.name)
    Err(e: PubsubError) => print("failed: " + e.message)

PubsubMessage: msg = topic.new_message(core.bytes.from_string("order #123"))
match pubsub.publish(c, "orders", [msg])
    Ok(ids: Array(String)) => print("published: " + ids.get(0))
    Err(e: PubsubError) => print("failed: " + e.message)

match pubsub.pull(c, "orders-worker", 10)
    Ok(received: Array(ReceivedMessage)) =>
        Array(String): ack_ids = []
        Int: i = 0
        loop
            match i >= received.len()
                true => break
                false => ()
            ack_ids.append(received.get(i).ack_id)
            i = i + 1
        match ack_ids.len() > 0
            true => pubsub.acknowledge(c, "orders-worker", ack_ids)
            false => ()
    Err(e: PubsubError) => print("failed: " + e.message)
```

## Scope (v1)

- **Topic/subscription/snapshot CRUD + list**, `publish`, `pull` (always
  with `returnImmediately: true` — see `docs/gcp-pubsub-design.md`'s own
  "Found bug: `pull()` without `returnImmediately` hangs indefinitely"
  section for why this is a correctness requirement, not a stylistic
  choice, given this package has no `StreamingPull`), `acknowledge`,
  `modify_ack_deadline`, `seek` (by time or by snapshot). Every
  subscription is **pull-only** — no `PushConfig`.
- **No real-time `StreamingPull`.** Confirmed absent from Pub/Sub's own
  REST API Discovery document — gRPC-only, the identical underlying gap
  `docs/gcp-firestore-design.md`'s own "Real-time Listen" section
  already documents for Firestore. Backlogged, not attempted here — see
  `docs/gcp-pubsub-design.md` for the full investigation.
- **No push subscriptions, schema resource, export subscriptions
  (BigQuery/GCS/Bigtable), or IAM policy methods.** Same "documented,
  deliberate v1 gap" discipline `gcp.firestore`/`gcp.secretmanager`
  already follow — not oversights.
- **Three auth modes**, via the shared `gcp.auth` module (see above):
  static token (works anywhere), GCE/GKE metadata-server auto-fetch
  (only resolves from real GCP compute), and the service-account-JSON-key
  JWT-bearer flow — works anywhere, no GCP compute needed.
- **Has a local emulator** (unlike Secret Manager) —
  `gcloud beta emulators pubsub start`, so this package DOES have a real
  end-to-end integration test, the same way Firestore does.

See `docs/gcp-pubsub-design.md` for the full design rationale, including
two real bugs found building this package (the Discovery-doc summary
reporting the wrong HTTP verb for every `create` call, and `pull()`
hanging indefinitely without `returnImmediately`) and a confirmed,
precisely-located pre-existing compiler codegen gap (chaining a second
method call directly onto a cross-module generic interface's own
`.get(...)` result).

## Testing

`topic_test.leo` (16 assertions) and `subscription_test.leo` (25
assertions) are hermetic — no network, fixed wire-JSON vectors, run
directly under the JIT runtime. `pubsub_client_test.leo` (19 assertions)
is a real, non-mocked end-to-end integration test against the official
local Pub/Sub emulator, run via `runtime/demo_pubsub_smoke.sh` (mirrors
`runtime/demo_firestore_smoke.sh`'s own structure): create topic +
subscription, publish, pull with retry, acknowledge, modify-ack-deadline,
snapshot create/seek/delete, list, a genuine 404 NotFound, delete.
`gcp.auth` itself is tested once, centrally, in
`tests/sdk_gcp_auth_test.leo` (shared with every other package that
imports it), not duplicated here.
