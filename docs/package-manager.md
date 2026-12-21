# Leonardo Package Manager — `leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli`

**Audience:** application developers who want to depend on a Leonardo
package that lives outside their own project (a separate git repo), or
who want to publish one for others to depend on.
**Not this doc:** the SDK's own standard library (see `docs/sdk-guide.md`
— you don't fetch anything to use `core.strings`/`net.tcp`/etc., those
ship with the compiler), the CLI flag reference (see
`docs/cli-reference.md` §1.2/§1.2b for the terse version of everything
below), the implementation itself and the bugs found building it (see
`docs/status.md`, "Package manager").

Note the name: **there is no `leonardo-c fetch` subcommand, and no
wrapper script either.** The package manager is a real, ordinary
Leonardo program, prebuilt into a `.zip` package exactly like any other
Leonardo package — running it is a single, direct `leonardo <zip>
<module>` command. See §3.

Every example on this page is real syntax, checked against the current
compiler.

---

## Table of Contents

1. [The 30-second version](#1-the-30-second-version)
2. [`leonardo.toml` — the manifest](#2-leonardotoml--the-manifest)
3. [Running the package manager](#3-running-the-package-manager)
4. [`leonardo.lock` — the lockfile](#4-leonardolock--the-lockfile)
5. [Importing a fetched package](#5-importing-a-fetched-package)
6. [Publishing a package](#6-publishing-a-package)
7. [Module naming — avoiding collisions](#7-module-naming--avoiding-collisions)
8. [Transitive dependencies](#8-transitive-dependencies)
9. [Dependency conflicts (there is no version solver)](#9-dependency-conflicts-there-is-no-version-solver)
10. [The package cache](#10-the-package-cache)
11. [What this is NOT (v1 scope)](#11-what-this-is-not-v1-scope)
12. [Troubleshooting](#12-troubleshooting)

---

## 1. The 30-second version

```bash
# in your project root, next to your own .leo files
cat > leonardo.toml <<'EOF'
[package]
name = "my.app"
version = "0.1.0"

[dependencies]
db_postgres = { git = "https://github.com/someorg/leo-postgres", rev = "v0.1.0" }
EOF

leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli   # resolves, clones, compiles, writes leonardo.lock
leonardo-c run app.leo                                # build/run pick up leonardo.lock automatically
```

(`pkgmgr/leonardo-fetch.zip` is relative to wherever it lives next to the
`leonardo` binary — an install root, or this repo's own `runtime/` in a
dev checkout. See §3.)

Commit `leonardo.lock` to version control. Nobody else who checks out
your project needs to run this differently — the same command in their
own checkout reuses the pins already in the lockfile instead of
re-resolving `rev` from scratch (see §3).

## 2. `leonardo.toml` — the manifest

Lives in your project root (the same directory you run the package
manager / `leonardo-c run` from — there is no `--manifest-path` escape
hatch in v1, see §11).

```toml
[package]
name = "my.app"
version = "0.1.0"

[dependencies]
db_postgres = { git = "https://github.com/someorg/leo-postgres", rev = "v0.1.0" }
s3          = { git = "git@github.com:someorg/leo-s3.git",       rev = "main" }
utils       = { git = "https://github.com/someorg/leo-utils",    rev = "a1b2c3d4e5f6..." }
```

- `[package]` — your own project's identity. `name` is free-form
  (informational only today — see §7 for the convention that keeps it
  from colliding with someone else's module names once you publish).
- `[dependencies]` — one entry per package you depend on. The key on the
  left (`db_postgres`, `s3`, `utils`) is **just a label** — it has no
  relationship to the Leonardo module path(s) the dependency actually
  declares (see §5). Pick whatever name is convenient to read in this
  file.
- `git` — any URL `git clone` accepts: `https://...`, `git@host:org/
  repo.git` (SCP-like), or a local filesystem path (handy for
  developing a dependency and your app side by side before it's pushed
  anywhere — see §10's note on local paths).
- `rev` — a tag, a branch name, or a full commit SHA. Whatever it
  resolves to when you run the package manager gets pinned as an exact
  commit in `leonardo.lock` (§4) — later builds never silently move,
  even if the branch does.
- `path` — optional, empty by default. See the next subsection.

### A git repo with multiple packages

By default, a dependency's own repo root IS the package root: that's
where its `leonardo.toml`/`.leo` files live, and what gets handed to the
compiler. Some repos instead hold *several* independent Leonardo
packages side by side, each in its own subdirectory with its own
`leonardo.toml` — e.g. a `packages` repo with `postgres/`, `s3/`,
`firestore/` as siblings, each independently `git clone`-able as a unit
but published from one repo for convenience. `path` picks out which
subdirectory is the actual package root for that dependency:

```toml
[dependencies]
db_postgres = { git = "https://github.com/someorg/packages", rev = "main", path = "postgres" }
s3          = { git = "https://github.com/someorg/packages", rev = "main", path = "s3" }
```

Both entries here share one `git clone` of `someorg/packages` (cloning
is per repo+commit, not per dependency — a second package from a repo
already cloned for a different dependency never re-clones), but compile
independently: `db_postgres`'s own file discovery, cross-module
typecheck, and compiled output are scoped to `postgres/` only, `s3`'s to
`s3/` only — `postgres/`'s source is never handed to `s3`'s compile step
or vice versa, and the two never collide on the same cached `.lib.zip`
(§10 covers exactly how the cache key accounts for `path`). If the
subdirectory itself has its own `leonardo.toml` with `[dependencies]` of
its own, those get resolved transitively too (§8), exactly like a
path-less dependency's own `leonardo.toml` already does — `path` only
changes WHERE the package's manifest/source is found within the clone,
nothing else about how it's resolved or compiled.

## 3. Running the package manager

```
leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli
LEONARDO_FETCH_UPDATE=true leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli
```

`tools.pkgmgr.cli` is a real Leonardo program (`sdk/tools/pkgmgr/cli.leo`)
with an ordinary `public fn run() -> Int` entry point — prebuilt once
(`runtime/Makefile`'s `pkgmgr/leonardo-fetch.zip` target, `--lib`, same
treatment as `sdk.zip`/the default driver zip) rather than recompiled
from source on every run. `leonardo <zip> <module>` is the exact same
runtime-loader command you'd use to run any other compiled Leonardo
package — nothing in `compiler/src/main.rs` knows the package manager
exists as a concept.

A package run this way has no argv of its own, so configuration travels
via env vars instead (same reason `sdk/cluster/admin_cli.leo`/
`sdk/tools/deploy/cli.leo` do this too):

| Env var | Meaning |
|---|---|
| `LEONARDO_FETCH_UPDATE` | `"true"` re-resolves every `rev` (including a floating branch/tag) instead of reusing an existing `leonardo.lock` entry. Anything else (including unset) is the ordinary, cache-reusing default |
| `LEONARDO_FETCH_LEONARDOC_BIN` | Path to the `leonardo-c` binary used to compile each resolved dependency. Defaults to plain `leonardo-c` on `$PATH` — only needs setting when `leonardo-c` isn't on `$PATH` (a dev checkout's `target/debug/leonardo-c`, say) |

For every entry in `[dependencies]`, running it:

1. Resolves `rev` to an exact commit (a full 40-hex SHA is used as-is; a
   tag/branch is resolved via `git ls-remote`, preferring a peeled tag
   object if there is one).
2. Clones that commit into the local package cache (§10) if it isn't
   already there.
3. If the dependency has its own `leonardo.toml`, reads it and repeats
   this whole process for *its* dependencies too (§8).
4. Compiles the dependency as an ordinary library package (`leonardo-c
   build --lib`, invoked as a subprocess), caching the compiled zip
   alongside the source.
5. Writes `leonardo.lock` (§4) recording every resolved package.

Without `LEONARDO_FETCH_UPDATE=true`, an existing `leonardo.lock` entry
for a given `(name, git, rev)` triple is reused as-is — a branch you
pinned to `main` six months ago won't quietly move out from under you
just because you ran this again. Set it when you actually want to
re-resolve floating refs to whatever they point at right now.

It prints what it resolved and whether each package was compiled fresh
or reused from cache:

```
Resolved 2 package(s):
  db_postgres  git+https://github.com/someorg/leo-postgres @ 27077447a318
  s3           git+git@github.com:someorg/leo-s3.git @ 191d914adf1f

Compiling db_postgres...
(cached)  s3 — already compiled
Wrote leonardo.lock
```

## 4. `leonardo.lock` — the lockfile

Auto-generated. **Commit it** — it's what makes a build reproducible for
anyone else who clones your project and runs the package manager
themselves.

```toml
# This file is @generated by `leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli`.
# Do not edit by hand — re-run it (or with --update, via
# LEONARDO_FETCH_UPDATE=true) instead. Commit it to version control so every
# build resolves the exact same dependency commits.

version = 1

[[package]]
name = "db_postgres"
source = "git+https://github.com/someorg/leo-postgres"
rev = "v0.1.0"
resolved_commit = "27077447a3185d4bcdc6b0a47885402b9d28b771"
```

A `path` line appears only for a monorepo-of-packages dependency (§2's
"a git repo with multiple packages") — omitted entirely for the common
case, so every lockfile predating that feature stays byte-for-byte
unchanged:

```toml
[[package]]
name = "s3"
source = "git+https://github.com/someorg/packages"
rev = "main"
resolved_commit = "d3feb9e65362d5130ecae8c1cca54211783c9784"
path = "s3"
```

`leonardo-c build`/`leonardo-c run` read this file automatically once it
exists (no flag needed) to find each dependency's compiled package in
the cache and link against it. If it's missing or stale relative to
`leonardo.toml`, they'll tell you to run the package manager rather than
guessing.

## 5. Importing a fetched package

Import and call by the dependency's **actual Leonardo module path** —
not by the `[dependencies]` key you gave it in `leonardo.toml`. Those
are unrelated; the key is just a label for humans reading the manifest.

```leonardo
module my.app

import db.postgres.message
import s3.sigv4
import io.console

sync fn run() -> Int
    Array(Byte): req = db.postgres.message.build_ssl_request()
    String: encoded = s3.sigv4.uri_encode("a b", false)
    io.console.println("ssl_request_len=" + (req.len() as String))
    return 0
```

Every cross-module call in Leonardo is fully qualified by the imported
module's own dotted path — the same as calling `core.strings.trim(s)`
after `import core.strings`. There is no "import as a short local name"
form.

## 6. Publishing a package

There's no registry to push to — a Leonardo package is just a git repo
with a `leonardo.toml` at its root (`[dependencies]` only if it has its
own), so publishing is exactly "push the repo somewhere reachable by
`git clone`" (GitHub, GitLab, a self-hosted server, even a bare repo on
a shared filesystem). Tag releases (`git tag v0.1.0`) so consumers can
pin `rev` to something stable rather than a moving branch.

There is no requirement that the repo build as an `app` — a package
meant to be depended on should expose `public` interfaces/functions and
never define its own `fn run()` unless it's also meant to be run
standalone.

## 7. Module naming — avoiding collisions

Leonardo's module namespace is **flat and global** across everything
loaded into one program — your app, the SDK, and every fetched
dependency all share it. There is no per-package prefix or scoping
mechanism (unlike, say, npm's `@scope/name` or Cargo's crate names,
which are namespaces separate from the code's own internal module
paths). Two unrelated packages both declaring `module json.parser` will
collide the moment something depends on both — the loader rejects it
outright rather than picking one silently (`load_package`'s duplicate-
module check).

**There is no compiler-enforced fix for this in v1** — resolving it
properly is a real registry/namespacing feature, out of scope for this
package manager's first version (see §11). The mitigation is a
**convention, not an enforced rule**: give every module you intend to
publish a name prefixed by something that's actually yours — a reverse
domain you control, or your own git hosting org/username:

```leonardo
module com.github.alice.myparser.core
```

rather than the generic:

```leonardo
module parser.core
```

This costs nothing at write time and makes an accidental collision with
someone else's package astronomically less likely. It is not checked or
enforced anywhere — nothing stops you from ignoring it, but nothing
helps you either if you do and it later collides.

## 8. Transitive dependencies

If a package you depend on has its own `leonardo.toml`, the package
manager walks into it automatically and resolves its dependencies too —
you don't need to (and shouldn't) re-declare them in your own
`leonardo.toml`. The whole graph gets flattened into one `leonardo.lock`
at your project root, and every resolved package is compiled once, in
dependency order (a package that itself depends on another locked
package waits for that package's compile to finish first).

A package only ever gets the source of *packages it actually declares as
a dependency* handed to its own compile step — an unrelated sibling
dependency's source is never bundled in, so two dependencies that don't
know about each other never collide just because your app happens to
use both.

## 9. Dependency conflicts (there is no version solver)

If two different paths through the dependency graph want the same
package name pinned to two *different* commits, this stops with a hard
error instead of guessing which one "wins":

```
Error: dependency name conflict — 'utils' resolves to two different commits:
  a1b2c3d4e5f6... (already resolved)
  9f8e7d6c5b4a... (via https://github.com/someorg/leo-utils, a dependency of 's3')

  Leonardo's package manager has no version solver (see docs/roadmap.md) —
  pin 'utils' explicitly to the same rev in every manifest that depends on it.
```

There is no semver-range resolution, no "pick the newer one" heuristic,
and no override/precedence rule where one side wins by default — by
design (see the collaborative design discussion in `docs/status.md`).
It's a plain equality check on the resolved commit: whichever `(name,
git, rev)` gets resolved first is recorded, and every later occurrence
of that name — top-level or transitive — must resolve to the exact same
commit or this fails. If you don't control the transitive side, find
out which commit it actually needs (its own `leonardo.toml`, or the
error message's own printed SHA) and declare that *same* `rev` for the
name in your own top-level `leonardo.toml`.

## 10. The package cache

Everything the package manager clones and compiles lives under:

- `$LEONARDO_PKG_CACHE` if set, else
- `$HOME/.leonardo/pkg-cache`

Layout: `<cache>/git/<source-key>/<commit>/` (checked-out source) and
`<cache>/git/<source-key>/<commit>.lib.zip` (compiled package), keyed by
a normalized form of the git URL plus the exact resolved commit — so the
same commit fetched via two different URL spellings (`https://` vs
`git@`) still shares one cache entry only if the URLs themselves
normalize to the same host/org/repo; genuinely different URLs (a fork,
a mirror) get separate cache entries even at the same commit.

A monorepo-of-packages dependency (§2's `path`) shares the SAME checked-
out source directory as every other package fetched from that repo+
commit — one `git clone` regardless of how many of its packages get
used — but each gets its OWN compiled zip, named
`<cache>/git/<source-key>/<commit>--<path>.lib.zip` (`/` in `path`
becomes `_`), so two sibling packages from one repo never collide on the
same `.lib.zip` and overwrite each other. A path-less dependency keeps
the plain `<commit>.lib.zip` name shown above — untouched by this.

A `git = "<local filesystem path>"` dependency is cached the same way,
keyed by a hash of the path string itself — there is no `realpath`
canonicalization today, so two different relative spellings of the same
local directory are treated as different dependencies. This only
matters for local-path dependencies during development; every real
published dependency is a real git remote, unaffected by this.

Safe to delete the whole cache directory at any time — the next run just
re-clones/re-compiles anything a `leonardo.lock` still references.

## 11. What this is NOT (v1 scope)

Deliberate scope decisions, not oversights:

- **No central registry or index.** Discovery is "someone gives you a
  git URL" — there's no search command, no published-package listing
  anywhere.
- **No cryptographic signing/verification of fetched code.** Trust is
  git-commit-pinning only: you're trusting whoever controls the repo at
  the URL you wrote down, the same trust model as `git submodule` or a
  bare `go get` of a URL. This is a real security tradeoff a production
  deployment should weigh, not a temporary omission that's about to
  close — see §9/§11 discussion in `docs/status.md` for the reasoning.
- **No version ranges / semver solver.** See §9 — exact pins only, hard
  error on conflict.
- **No `--manifest-path`.** It always looks for `leonardo.toml` in the
  current directory; `build`/`run` walk up from the entry file to find
  one, but there's no way to point either at an arbitrary path
  elsewhere.
- **No workspace mode for YOUR OWN project** — `path` (§2) lets a
  *dependency* live in a subdirectory of its repo, and nested
  `leonardo.toml` files give you transitive resolution (§8), but there's
  no concept of "this repo is itself a workspace of multiple apps/
  packages sharing one lockfile" the way Cargo workspaces or npm/yarn
  workspaces do for your own top-level project.

## 12. Troubleshooting

**`no leonardo.toml found in the current directory`**
Only looks in `cwd` — run it from your project root, not a subdirectory.

**`... requires module 'tools.pkgmgr.cli' (declared external)` / package
fails to load**
`pkgmgr/leonardo-fetch.zip` needs `sdk.zip` (and the default driver zip)
loaded alongside it — `leonardo`'s own default dependency list handles
this automatically as long as `sdk.zip`/`default-driver/` sit next to
the `leonardo` binary (true for any real install or a checkout with
`make -C runtime` already run). See `docs/cli-reference.md` §2.1 for the
full package-dependency-resolution model if this needs debugging.

**`... declares dependencies but no leonardo.lock was found next to it —
run the package manager first`**
`build`/`run` found a `leonardo.toml` with dependencies but no matching
`leonardo.lock`. Run the package manager once (§3).

**`... is in leonardo.lock but not in the local cache — run the package
manager first`**
Your `leonardo.lock` references a package the cache doesn't currently
have (a fresh checkout, a deleted cache, a different machine). Re-run
the package manager — it reuses the lockfile's existing pins, so this
won't silently re-resolve floating branches.

**`dependency name conflict — '<name>' resolves to two different
commits`**
See §9 — pin the conflicting name to the same `rev` everywhere it's
declared.

**A module from a fetched package reports "not found" even though
fetching succeeded**
Double-check you're importing/calling by the dependency's actual module
path (§5), not the `[dependencies]` key from `leonardo.toml` — those are
independent names.
