# gcp.secretmanager — Google Cloud Secret Manager REST client for Leonardo

Pure Leonardo, built on `net.http` + `core.json`. Two package modules,
plus the shared SDK auth module every GCP package uses:

- **`secret.leo`** (`gcp.secretmanager.secret`) — `Secret`/`SecretVersion`
  wire types plus their JSON marshaling (`decode_secret`/
  `decode_secret_version`/`encode_create_secret_body`/
  `encode_add_version_body`/`decode_access_payload`). Pure, no I/O — the
  same "wire framing, no transport" split `gcp.firestore.value`/
  `gcp.firestore.document` already establish.
- **`gcp.auth`** (`sdk/gcp/auth.leo`, shared with `gcp.firestore`/
  `gcp.pubsub` — not a package-local file) — `Credentials`: a static
  bearer token, one auto-fetched from the GCE/GKE metadata server, or one
  obtained via a service-account JSON key's JWT-bearer OAuth2 exchange
  (RS256, via `crypto.rsa`). This package's own `auth.leo` had the
  service-account-key mode FIRST; once a third GCP package needed the
  identical logic, all three were collapsed into this one shared module
  — see `sdk/gcp/auth.leo`'s own header comment.
- **`secretmanager.leo`** (`gcp.secretmanager.secretmanager`) — the
  actual client: secret `create`/`get`/`list`/`delete`, plus version
  lifecycle `add`/`access`/`get`/`list`/`enable`/`disable`/`destroy`.

## Usage

```leonardo
import gcp.auth as auth
import gcp.secretmanager.secretmanager as secretmanager

Credentials: creds = auth.static_token("...")   # or auth.metadata_server()
SecretManagerClient: c = secretmanager.new_client(
    "my-gcp-project", creds, secretmanager.PRODUCTION_API_BASE)

# Or, from a service-account JSON key file's own contents (works
# anywhere, no GCP compute needed):
match auth.service_account_key(key_file_contents)
    Ok(sa_creds: Credentials) => creds = sa_creds
    Err(e: AuthError) => print("bad service-account key: " + e.message)

match secretmanager.create_secret(c, "api-key")
    Ok(s: Secret) => print("created: " + s.name)
    Err(e: SecretManagerError) => print("failed: " + e.message)

Array(Byte): payload = core.bytes.from_string("sk-live-abc123")
match secretmanager.add_secret_version(c, "api-key", payload)
    Ok(v: SecretVersion) => print("added: " + v.name)
    Err(e: SecretManagerError) => print("failed: " + e.message)

match secretmanager.access_secret_version(c, "api-key", "latest")
    Ok(data: Array(Byte)) => print(core.bytes.to_string(data))
    Err(e: SecretManagerError) => print("failed: " + e.message)

# Pagination: page_size <= 0 means "server default"; pass the previous
# call's next_page_token to fetch the following page, "" for the first.
match secretmanager.list_secrets(c, 20, "")
    Ok(r: SecretListResult) => print((r.secrets.len() as String) + " secrets")
    Err(e: SecretManagerError) => print("failed: " + e.message)

# destroy is IRREVERSIBLE — the payload is gone for good, though the
# version's own metadata still exists afterward, in DESTROYED state.
match secretmanager.destroy_secret_version(c, "api-key", "1")
    Ok(v: SecretVersion) => print("destroyed: " + v.state)
    Err(e: SecretManagerError) => print("failed: " + e.message)

match secretmanager.delete_secret(c, "api-key")
    Ok(deleted: Bool) => print("deleted")
    Err(e: SecretManagerError) => print("failed: " + e.message)
```

## Scope (v1)

- **Secret CRUD + version lifecycle.** `create_secret`/`get_secret`/
  `list_secrets` (paginated)/`delete_secret` (deletes the Secret AND
  every one of its versions — there is no separate "metadata only"
  delete in the real API); `add_secret_version`/`get_secret_version`
  (metadata only)/`access_secret_version` (the actual payload bytes)/
  `list_secret_versions` (paginated)/`enable_secret_version`/
  `disable_secret_version`/`destroy_secret_version` (irreversible).
- **No labels/tags/ttl/rotation/CMEK/IAM policy bindings/`patch` partial
  updates**, and no replication-policy choice beyond the fixed
  `automatic` policy `create_secret` always sends (Secret Manager rejects
  a create with no replication policy at all — this isn't an arbitrary
  default, just the simplest valid one; a future user-managed,
  location-pinned policy has one place to extend, `secret.
  encode_create_secret_body`, not every call site). Same "documented,
  deliberate gaps" discipline every other package here already follows.
- **Three auth modes**, via the shared `gcp.auth` module (see above):
  static token (works anywhere), GCE/GKE metadata-server auto-fetch
  (only resolves from real GCP compute), and the service-account-JSON-key
  JWT-bearer flow (`auth.service_account_key(json_key)`) — works
  anywhere, no GCP compute needed, via `crypto.rsa`.
- **No local emulator.** Unlike Firestore (or Pub/Sub), Google ships no
  Secret Manager emulator (`gcloud emulators` offers `firestore`/
  `spanner`/`pubsub`/`bigtable`/`datastore`/`storage` — not Secret
  Manager) — see `docs/gcp-secretmanager-design.md` for what this means
  for this package's own test coverage.

See `docs/gcp-secretmanager-design.md` for the full design rationale.

## Testing

`secret_test.leo` (18 assertions) is hermetic — no network, fixed
wire-JSON vectors — run directly under the JIT runtime, no live Secret
Manager project needed. `gcp.auth` itself is tested once, centrally, in
`tests/sdk_gcp_auth_test.leo` (shared with every other package that
imports it), not duplicated here.

There is no `secretmanager_client_test.leo` counterpart to
`gcp.firestore.firestore_client_test.leo` yet: with no local emulator to
run against, a genuine end-to-end integration test needs a real GCP
project and real credentials, which isn't something this package can
bundle a repeatable, hermetic test script around the way
`runtime/demo_firestore_smoke.sh` does for Firestore. See
`docs/gcp-secretmanager-design.md`'s "Known limitation — no integration
test" section.
