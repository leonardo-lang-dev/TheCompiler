# Leonardo — CLI Reference

Three separate binaries/CLIs make up the Leonardo toolchain today:

| Binary | Role | Source |
|---|---|---|
| `leonardo-c` | Compiler + dev tooling + admin/deploy CLIs | `compiler/src/main.rs` |
| `leonardo` | Runtime loader — runs a compiled `.zip` package | `runtime/runner.c` |
| `leonardo-c deploy ...` | leonardo-tools — deployment tooling, written in Leonardo | `sdk/tools/deploy/cli.leo`, dispatched by `leonardo-c` |

`leonardo-c` never executes Leonardo code itself — every command that
needs to *run* something (`run`, `cluster`, `deploy`) compiles a package
on the fly and hands it to the `leonardo` runtime binary as a subprocess.
`leonardo-c build`/`check`/`compile`/etc. never touch the runtime at all.

---

## 1. `leonardo-c` — the compiler

```
leonardo-c <command> [args] [flags]
leonardo-c ?  |  --help  |  -h        show built-in usage
leonardo-c --version  |  -V           print "Leonardo v<version> <target>" on stdout, exit 0
                                     (target: "Linux x86-64 ELF", "Windows x86-64 PE");
                                     the runtime's `leonardo --version` prints
                                     "leonardo-runtime v<version> <target>"
leonardo-c --about                    the story of Leonardo, and why this language exists
leonardo-c <command> ... --lang it    messages in Italian (default: English)
```

**Language of the messages.** Diagnostics (errors, warnings, suggestions,
and the `Error`/`line`/`Suggestion` frame around them) are in English.
`--lang it`, or `--lang=it`, anywhere on the command line, prints them in
Italian, the language of Leonardo; so does `LEO_LANG=it`, which also
reaches `leonardo-lsp` through the editor's environment. The flag wins
over the variable, and any other value is refused. The error codes are
the same in both languages, so scripts should match on `[E0xx]`, never on
the text. `--about` follows the same choice. Until 0.5.1 every message was
in Italian only.

### 1.1 Core dev commands (one file argument, no flags)

| Command | Does |
|---|---|
| `leonardo-c run <file>` | Compile, package, and execute via the `leonardo` runtime (requires the file's module to export `fn run() -> Int`) |
| `leonardo-c check <file>` | Syntax + type-check only, no codegen |
| `leonardo-c compile <file>` | Compile a single file to LLVM IR (text dump) |
| `leonardo-c compile <file> --obj <out>` | Compile a single file to a native object for the machine running `leonardo-c` (ELF on Linux, COFF on Windows), with no link step: `-O2`, the default `--cpu` level. Added in 0.7 (milestone W1) to check the Windows compiler before packages can be linked into DLLs |
| `leonardo-c lex <file>` | Tokenize and print all tokens |
| `leonardo-c parse <file>` | Parse and print the AST |
| `leonardo-c debug <file>` | Dump typed info (pre-codegen internal state) |
| `leonardo-c symtable <file>` | Print the symbol table |
| `leonardo-c deps <file>` | Print the module dependency graph |
| `leonardo-c weights <file>` | Static cost report: compute vs. data-movement estimate per function |
| `leonardo-c parallel <file>` | Report which functions the compiler hoists into `leo_parallel_invoke` |

### 1.2 `leonardo-c build` — compile + package

```
leonardo-c build <folder|file...> [flags]
```

Takes either a single directory (recursively discovers every `.leo`
file under it) or an explicit list of files. Produces a `.zip` package
(module `.so`s + `manifest.json`) unless `--check` is given.

| Flag | Meaning |
|---|---|
| `--check` | Type-check only — skip codegen/native-compile/packaging (original `build` behavior) |
| `-o <path>` / `--output <path>` | Output zip path (default: `<label>.zip`) |
| `--emit-ir <dir>` | Also dump each module's generated LLVM IR text to `<dir>/<module>.ll` |
| `--driver` | Build a **driver** package (`kind: "driver"` in the manifest) — force-bundles `driver.loader`/`driver.contract`, validates the input exports a complete `driver.globalmemory` contract before packaging. Mutually exclusive with `--lib` |
| `--lib` | Build a **library** package (`kind: "lib"`) — no driver-specific bundling/validation. This is how `sdk/` compiles once into `sdk-lib/sdk.zip` instead of every consumer re-bundling its own copy |
| `--dep=<path.zip>` (repeatable) | Depend on an already-built package zip — every module name in *its* manifest is treated as externally provided (parsed/typechecked from source as usual, but not re-bundled). Two `--dep` zips providing the same module name is a build error |
| `--native-lib=<path>=<name>` (repeatable) | Supplies the actual bytes for an `extern "bundled:<name>"` dependency — embedded in the output zip under `native/<name>` |
| `--authenticode-pfx=<file>` / `--authenticode-cmd="... {file}"` / `--authenticode-timestamp=<url>` | With `--target=windows`: Authenticode-sign the package DLL (and any unsigned `bundled:` library) right after the link, before the manifest records its SHA-256, so Windows (Smart App Control) sees a signature when the runtime loads it. A `.pfx` is signed with `osslsigncode` (Linux/macOS) or `signtool.exe` (Windows), its password from `LEO_AUTHENTICODE_PASSWORD`; a command signs `{file}` in place (a cloud or token signer). Also read from `LEO_AUTHENTICODE_PFX`/`_CMD`/`_TIMESTAMP`. A failed signing step fails the build. See §1.5d and docs/windows/signing.md |
| `--no-pkgmgr` | Skips the automatic package-manager dependency resolution step (see §1.2b) that otherwise runs whenever `leonardo.toml` is found above the entry file(s). Internal — used only by the package manager's own recursive per-package builds; not needed for ordinary use |
| `--debug` / `-g` | gdb-friendly build: every default-modifier `fn` call compiles as a plain direct call instead of going through the scheduler's dispatch-pointer indirection, and the `leonardo` loader is told to load every module `.so` from a real on-disk temp file instead of a memfd (gdb can't attach through a memfd) — enables DWARF debugging. Also accepted by `leonardo-c run` (forwarded the same way). Distributed node placement is a no-op under this flag — every call stays in-process |
| `--suppress-interface-warning` | Silences W005/W006 (`==` on `type`/`interface` values); `--strict` wins over it. See §1.2a-bis |
| `--cpu=<level>` | x86-64 instruction set the package's code may use: `x86-64-v3` (**default**: AVX/AVX2/BMI2/FMA, Haswell and later), `x86-64-v2` (no AVX, for older or low-power CPUs), or `native` (the build machine's exact CPU, only for packages that stay on that machine). Recorded in the manifest as `"cpu"`; the `leonardo` loader refuses a package whose level the CPU can't run, with a clear error instead of an illegal-instruction crash. Also accepted by `leonardo-c run`, which defaults to `native` because its package runs on the same machine that built it. Before 0.4.2 every package was compiled for the build host's exact CPU and nothing recorded it. See docs/windows-x86-design.md D5.1 |
| `--target=linux\|windows` | The system the package is built for (default: the one `leonardo-c` runs on). Added in 0.7: `leonardo-c build --target=windows` on Linux cross-builds a Windows package, one DLL for the whole package linked against the runtime's import library, which the Windows `leonardo.exe` runs. A package built for each system from the same sources has the same identity under the compatibility key (§1.5b), so Linux and Windows nodes join one cluster. A dependency must be built for the same target (`--dep=`), or the build stops with an error naming it. See docs/windows-x86-design.md D5 |

Package `kind` values: `"app"` (default), `"driver"`, `"lib"`. A `"driver"`/`"lib"` package can be depended on via `--dep=`; an `"app"` package is always terminal.

### 1.2b `check --effects` — which functions touch the world

```
leonardo-c check <file> --effects
leonardo-c check <file> --effects=all
leonardo-c check <file> --effects=do-blocks
```

`--effects=do-blocks` lists every `do` block of the entry module and
whether it can block the thread through anything it calls (`does not
block`, `blocks` with the path, or `unknown` with what the analysis
couldn't see into) — the check behind E041, which rejects the definite
cases.

Prints, after the usual checks, one line per default `fn` and interface
method of the entry module: whether it can touch the world (do I/O of any
kind, read the clock or randomness, use a `global`/`static` variable, a
driver, a stream, or an unknown C function), and if so the path to the
first thing that does. `--effects=all` also lists `sync`/`local`
functions. The analysis is strict: it may say "touches" wrongly, never
"pure" wrongly; console output (`io.console`'s print functions) is the one
exemption. Used by fault recovery to decide what the runtime may start
again on its own after a node is lost — see
`docs/fault-recovery-guide.md` §3 and `docs/checkpoint-design.md` §7.

```
shop.price   pure
shop.apply   pure, unless the function passed as f touches the world
shop.now     touches the world, can be interrupted   shop.now → runtime.core.ffi.Time.leo_time_monotonic_millis
```

"can be interrupted" marks a default-modifier function that touches the
world: a call to it can produce `shop.now.Interrupted`, which a caller
handles with an arm (`docs/fault-recovery-guide.md` §4). A `sync` or
`local` function that touches the world runs on the caller's node and
is shown without it. The LSP hover shows the same text.

`--effects` and `--effects=all` then add a section listing where an
interrupted call would abort the task (`docs/checkpoint-design.md` §6.4):
calls to a function that touches the world whose `Interrupted` outcome
has no arm and no `Result` to travel in. The list comes from the code
generator itself, so it matches what the compiled program does. It is a
report only: it has no diagnostic code, `--strict` ignores it, and it
never changes the exit status. A `Result` stored in a variable and
consumed later (`match r` in a function that doesn't return `Result`) can
also abort, but isn't listed, because the call it came from isn't known
at that point.

```
aborts if interrupted (no arm, no Result to travel in):
  shop.leo:42  shop.main → shop.charge
```

### 1.2a `--strict` — promote `Any`-related warnings to errors

```
leonardo-c check <file> --strict
leonardo-c compile <file> --strict
leonardo-c run <file> --strict
leonardo-c build <folder|file...> --strict
```

By default the compiler flags every use of `Any` it considers risky
(CLAUDE.md's "Warning non-fatali sull'uso di `Any`" — `Any` is meant
only for unstructured boundary data like TCP/HTTP/file, never as a
generics substitute) but never blocks compilation over it:

- **W002** — an `Any` written explicitly by the developer (parameter,
  variable, return type, cast, typed pattern) — `compiler/src/any_lint.rs`.
- **W003** — the type checker (or codegen's own independent inference)
  couldn't determine a more precise type and fell back to `Any` on its
  own — `TypeChecker::warn_any_inferred` / `CodeGen::warn_any_inferred`.

`--strict` turns the mere presence of either into a compile failure —
same warning text, `Warning [W0XX]` (`Attenzione [W0XX]` with `--lang
it`), followed by a `--strict:`
summary line and a non-zero exit — recognized by `check`, `compile`,
`run`, and `build`. Scope differs slightly by command: `check`/`compile`/
`run` only enforce it against the entry file (never the SDK modules it
transitively imports — those aren't yours to fix); `build` enforces it
against exactly the files/folder you named on the command line (again,
never SDK dependencies auto-discovered to resolve cross-module calls).
Without `--strict`, nothing about this changes from today's behavior —
the warnings still print, compilation still succeeds.

This is not yet the full `--strict` mode CLAUDE.md originally sketched
(a whole-program "any ambiguity anywhere is an error" switch) — it's
scoped to the two warning classes that already exist and are already
precisely located (W002/W003). Broader ambiguity classes, if any turn
up, are future work.

**W009** — a `callable` whose errors answer the generic 500 (gRPC
UNKNOWN), because the compiler can't prove that every `Err` leaving it is
of one type with a `message: String` (docs/driver-model.md §12.4):
- **What it says:** the function, its line, and the first place the
  analysis gave up, with the reason (another module's function or a
  method, a parameter, two error types, a helper whose own errors aren't
  known, ...).
- **Where:** it comes from codegen, so `compile`, `build` and `run` print
  it, for the same files as W002/W003; `check`, `build --check` and the
  LSP don't run codegen and don't.
- **`--strict`** makes it an error; a `build` that fails on it leaves no
  package.
- **Before 0.7.5** the fallback was silent.

A further warning class, **W004**, concerns `--debug` builds only, and
is printed only by them (`build --debug`, `run --debug`):
- **What it says:** in a `--debug` build, a call to a `sync`/`local`
  function of another module is a plain direct call, so a hot-deploy of
  that module doesn't reach it (docs/hot-deployment-design.md §9.3).
- **Its form:** one warning for the whole build, with the number of such
  calls, grouped by the callee's module, and up to three call sites per
  module.
- **Ordinary builds:** they compile the same call to a guarded branch
  that a hot-deploy retargets, so W004 isn't printed.
- **`check`, `compile` and the LSP** build nothing in debug mode and never
  print it.
- **`--strict`** never promotes it.
- **Before 0.5.0** it printed one paragraph per call in every build, most
  of them saying that nothing was wrong.

**What a `--debug` build lets gdb see** (and VS Code, which drives gdb the
same way, `editor/vscode-leonardo`):
- **Breakpoints by `file:line`** in module functions, interface methods,
  the methods of a generic interface declared in the same module
  (`Holder_Int.take`), module-level and inline streams (`ticks`,
  `extras.evens`, on the producer's own thread).
- **The call stack with parameters:** `inner (depth=2)`,
  `Counter.bump (self={...}, by=3)`.
- **Values:** locals, parameters, match bindings (`Some(at)`, `Ok(n: Int)`,
  a `k =>` arm), and in an interface method its fields by their bare name
  and `self`.
- **Readable values, with the pretty-printers** (`source
  runtime/debug/leonardo_gdb.py`, in an install `debug/leonardo_gdb.py`;
  the VS Code extension loads them): `Array(Int) of 3 = {5, 7, 9}`,
  `Some("hey")`, `None`, a String's text, a record's or interface's fields.
- **Not covered:**
  - the code agents lower to (no DWARF: its lines aren't the module's);
  - the methods of a generic interface or the specializations of a
    generic function from another module (their lines are that module's
    file);
  - a lambda's or inline stream's captured variables;
  - an `Err`'s payload, shown raw, since `Result(T)` tracks no error type.

`tests/run_debug_tests.sh` checks it: every test program builds with
`--debug`, and two real gdb sessions run over it
(`runtime/demo_debug_session_test.sh`, `runtime/demo_debug_dwarf_test.sh`).

### 1.2a-bis `==` on `type`/`interface` values — W005, W006, `--suppress-interface-warning`

```
leonardo-c check <file> --suppress-interface-warning
leonardo-c build <folder|file...> --suppress-interface-warning
```

`==`/`!=` on `type`/`interface` values compares their getters
(docs/leonardo-spec.md "Equality", docs/equality-design.md). The checker
knows the two getter sets at compile time and reports:

- **E057** (error) — nothing to compare: the left type has no getter, or
  the two types have none in common (same name and same type).
- **W005** — the getter sets differ: `a == b` is always false (a getter of
  `a`'s type is missing in `b`'s), or the comparison is directional (`b`'s
  type has getters `a`'s doesn't). Also raised by a `== expr` match arm.
- **W006** — a `get_x` was skipped because it computes instead of returning
  its field `x`.
- **E058** (error) — a `match` level with a `== expr` arm has no `_`/name
  arm to take the other values.
- **E011** — `==` between types with no equality (`Result`, `fn`,
  `Stream`, ...) or of different types.

W005/W006 print at the same four commands (`check`, `compile`, `run`,
`build`) and entry-file scope as W002/W003. `--suppress-interface-warning`
silences them. `--strict` turns them into errors and **wins** over
`--suppress-interface-warning` when both are given: a warning can't be
suppressed and fatal at once, and `--strict` is the stronger request. Kept
on their own accumulator (`TypeChecker::interface_warnings`,
`CompilationUnit::interface_warnings`).

### 1.2b The package manager — `leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli`

```
leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli
LEONARDO_FETCH_UPDATE=true leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli
```

Resolves `leonardo.toml` (must be in the current directory) into
`leonardo.lock`: for every `[dependencies]` entry (`name = { git =
"<url>", rev = "<tag/branch/sha>" }`), clones the exact commit `rev`
resolves to into the local package cache (`$LEONARDO_PKG_CACHE`, or
`$HOME/.leonardo/pkg-cache`) if not already there, walks into that
dependency's OWN `leonardo.toml` (if it has one) to resolve transitive
dependencies the same way, then compiles every resolved package as an
ordinary `kind: "lib"` package. Direct git URLs only, no central index;
commit pinning only, no signing; no version solver — a package name
resolving to two different commits across the graph is a hard error the
developer must resolve by pinning both sides to the same `rev`.

**Not a `leonardo-c` subcommand, and not a wrapper script either** —
`tools.pkgmgr.cli` is a real Leonardo program (`sdk/tools/pkgmgr/cli.leo`),
prebuilt once into `pkgmgr/leonardo-fetch.zip` (`runtime/Makefile`'s
`pkgmgr/leonardo-fetch.zip` target — same treatment as `sdk.zip`/the
default driver zip: `--lib`, `sdk-lib/sdk.zip` as a build-order
prerequisite so SDK modules it imports are treated as externally
provided rather than re-bundled). Running it is a single, direct
`leonardo <zip> <module>` command, exactly like running any other
compiled Leonardo package — nothing in `compiler/src/main.rs` knows the
package manager exists as a concept, and nothing gets recompiled from
source on each invocation. All of the real logic (git subprocess calls
via `os.process`, transitive resolution, conflict detection, recursive
`leonardo-c build --lib --no-pkgmgr` invocations per package) lives in
`sdk/tools/pkgmgr/cli.leo` itself.

Config travels via env vars, since a package run this way has no argv of
its own to receive flags through (same reason `sdk/cluster/admin_cli.leo`/
`sdk/tools/deploy/cli.leo` use env vars):

| Env var | Meaning |
|---|---|
| `LEONARDO_FETCH_UPDATE` | `"true"` re-resolves every `rev` (including a floating branch/tag) instead of reusing an existing `leonardo.lock` entry; anything else (including unset) is the ordinary, cache-reusing default |
| `LEONARDO_FETCH_LEONARDOC_BIN` | Path to the `leonardo-c` binary used for each resolved package's compile step. Defaults to plain `leonardo-c` on `$PATH` if unset — only needs setting explicitly when `leonardo-c` isn't on `$PATH` (e.g. a dev checkout's `target/debug/leonardo-c`) |

See `docs/status.md`'s "Package manager" entry for the full design
rationale and the bugs found getting a real end-to-end run working, and
**`docs/package-manager.md` for a full usage walkthrough** (manifest
format, publishing, module-naming convention, conflict resolution, cache
layout, troubleshooting).

`leonardo-c build`/`leonardo-c run` automatically pick up a project's
`leonardo.lock` (once `fetch` has written one) — no separate flag
needed; this is a no-op for any project without a `leonardo.toml`.

### 1.2c Code-generation tooling — `proto` / `rest-yaml` / `rest-stub` / `rest-client`

```
leonardo-c proto <file.leo> [-o <out.proto>]
leonardo-c rest-yaml <file.leo> [-o <out.yaml>]
leonardo-c rest-stub <routes.yaml> [-o <stub.leo>]
leonardo-c rest-client <routes.yaml> [-o <out.ts>]
```

All four read compile-time metadata a `.leo` file already produces
for its `callable` fns and re-render it as a different artifact —
none of them add a new schema concept, they're text emitters (or, for
`rest-stub`/`rest-client`, a text emitter running in reverse off the
YAML `rest-yaml` itself emits). `-o` writes the given path; omitted,
the result prints to stdout.

- **`proto <file.leo>`** (docs/grpc-callable-design.md §8) — emits a
  proto3 `.proto` schema for every `callable` fn in `file.leo` that
  falls inside the gRPC Protobuf bridge's v1 scope (§11.2 of
  docs/driver-model.md); an out-of-scope entry is skipped with an
  informational note on stderr rather than emitted as an RPC
  `driver.rpc_gateway` could only ever answer `UNIMPLEMENTED` for.
- **`rest-yaml <file.leo>`** (task #254, docs/rest-callable-design.md
  §8) — static source scan for `.rest_route(RestRoute(...))`
  declarations (§12.1 of docs/driver-model.md), cross-referenced with
  each target fn's own parameter names/types, emitted as YAML.
  Extends `net.rest`'s pre-existing `path`/`verb`/`handler` schema
  additively with `is_regex`/`params: [{name, type}]`/`returns: <type>`
  (task #269 — one `Result(...)` layer already unwrapped) — all three
  omitted when they'd just be the default (`false`/empty/absent), so a
  plain literal route with no path params renders identically to a
  pre-task-253 file. Errors (non-zero exit) if the file declares no
  `.rest_route(...)` entries at all.
- **`rest-stub <routes.yaml>`** (task #255) — the reverse: reads a
  route YAML — tolerating the ORIGINAL param-less/`is_regex`-less
  schema (`examples/rest_routes.yaml`), defaulting each `{name}`
  path-template segment to a `String` param when no explicit `params:`
  list is given (a regex route's own named capture groups are NOT
  extracted this way — a documented, real gap, not a silent wrong
  answer: such a route just gets a zero-param stub) — and emits a Leo
  module: one `callable public fn <handler>(<params>) -> Result(
  JsonValue)` skeleton per DISTINCT handler (multiple YAML entries
  sharing one handler — the same fn reachable under two verbs — merge
  into that fn's own multiple `.rest_route(...)` statements, its
  routes' first-declared position per §2 of the design doc), body
  `return Err(RestError(501, "not implemented"))`. The generated
  module's own path is a placeholder (`generated.rest_stub`) the
  developer is expected to rename. `rest-stub(rest-yaml(source))`
  round-trips into a compilable skeleton matching the original
  declarations — validated by `tests/run_rest_yaml_test.sh`.
- **`rest-client <routes.yaml>`** (task #269, docs/rest-callable-
  design.md §8a) — the other reverse direction: emits a typed
  TypeScript `fetch` client, one `async function <handler>(baseUrl,
  ...pathParams, body?): Promise<T>` per distinct handler, using the
  YAML's `returns:` field for `T` (falls back to `unknown` when
  absent). `Array(Byte)` maps to a base64 `string`, matching `driver.
  rest_gateway.leo`'s own JSON wire shape exactly, not a naive
  `number[]`. Targets TypeScript rather than Leo deliberately — the
  external caller a REST API exists for doesn't have Leonardo
  installed. Validated by `runtime/rest_client_ts_test.sh`, which
  actually RUNS the generated client with `node
  --experimental-strip-types` against a real server, not just checks
  its generated text.

### 1.3 `leonardo-c cluster` — cluster admin CLI

```
leonardo-c cluster <list|shutdown|inspect|hot-deploy> [arg] --node=host:port [--ca=<path>] [--cert=<path>] [--key=<path>]
```

Talks to a running `--cluster=enabled` node over the same mTLS
`cluster.rpc` wire protocol every other cluster operation uses — this
command compiles and runs `sdk/cluster/admin_cli.leo` on the fly through
the `leonardo` runtime, rather than reimplementing the admin RPC client
in Rust.

| Subcommand | `[arg]` | Effect |
|---|---|---|
| `list` | — | Lists the target node's own id + every known peer (host, port, RTT, capacity) |
| `shutdown` | `self` \| `all` (default `self`) | Requests graceful shutdown of just the target node, or the whole cluster |
| `inspect` | metric name (default: all) | Prints one of `peer_count`, `token_count`, `task_count` — or all three if omitted |
| `hot-deploy` | path to the new app package `.zip` | Loads the package additively into the target node and retargets `default fn` dispatch for changed/added modules (docs/hot-deployment-design.md §8.4 — never `dlclose`s the old build) |

`--node=host:port` is required; `--ca`/`--cert`/`--key` default to empty (only needed if the target node enforces mTLS, which it does by default in production configs).

`hot-deploy`'s `[arg]` is a path on the **target node's own disk**, not
a path on the machine running `leonardo-c` — the wire message carries a
path string, not the package's bytes (`cluster.rpc`'s per-message cap
is 65536 bytes, far too small for a real application package). Getting
the new `.zip` onto that path (scp, a shared volume, a fetch-by-URL
step) is left to the deploy tool. See docs/hot-deployment-design.md §8
for the full design and current v1 scope (hot-ADD with permanent
retention — the old build's `.so` stays loaded and mapped for the rest
of the process's life; only `default fn` traffic is retargeted;
`callable`/REST-route/`global`/module-level-`stream` modules refuse the
whole apply rather than partially applying).

### 1.4 `leonardo-c deploy` — leonardo-tools CLI

```
leonardo-c deploy <action> [subaction] [arg] [--flag=value ...]
```

Compiles and runs `sdk/tools/deploy/cli.leo` on the fly, the same
compile-and-run pattern `cluster` uses — leonardo-tools is written in
Leonardo, not Rust (see §3 below for what's real vs. stubbed).

| Action | Subaction | Flags | Backing module |
|---|---|---|---|
| `build <file>` | — | `--binary=` `--base-registry=` `--base-repo=` `--base-tag=` | `tools.deploy.builder.build_container` (real, native — local dry run: pulls the base image and assembles the new layer + rebased config/manifest in memory, no push) |
| `sign <file>` | — | `--key=` `--registry=` `--repo=` `--token=` | `tools.deploy.signer.sign_image` (real, native Ed25519 — no `cosign`) |
| `push <file>` | — | `--registry=` `--repo=` `--tag=` `--token=` | `tools.deploy.builder.push_container` (real, native Docker Registry API v2 client — no docker daemon) |
| `cluster init` | — | `--name=` `--seed=` | `tools.deploy.cluster.init_cluster` (stub) |
| `cluster status` | — | `--cluster=` | `tools.deploy.cluster.cluster_status` (stub) |
| `cluster join` | — | `--cluster=` `--node=` | not implemented (no backing RPC verb defined) |
| `cluster leave` | — | `--node=` | `tools.deploy.cluster.remove_node` (stub) |
| `update <file>` | — | `--cluster=` `--strategy=` | `tools.deploy.updater.rolling_update` (stub) |
| `rollback` | — | `--cluster=` `--version=` | `tools.deploy.updater.rollback` (stub) |
| `model download` | — | `--source=` `--id=` `--volume=` | `tools.model.downloader.ensure_model` (real orchestration, stub byte-fetch) |
| `model status` | — | `--volume=` | `tools.model.registry.model_ready` (real) |
| `health` | — | `--cluster=` | `tools.deploy.health.readiness`/`cluster_metrics` (real) |
| `metrics` | — | `--cluster=` | `tools.deploy.health.cluster_metrics` (real) |
| `logs` | — | `--cluster=` `--node=` | not implemented |

Every `--flag=value` on the command line is forwarded generically as an
env var (`LEONARDO_DEPLOY_<FLAG>`, uppercased) to the compiled Leonardo
CLI — there's no fixed flag set on the Rust side the way `cluster` has;
the deploy CLI's vocabulary varies per action.

### 1.5 Package signing — `keygen`/`sign`/`verify`

Production packages (app, driver, **and** `sdk.zip`) should be signed;
dev/test never needs to be — signing is a separate, opt-in step, never
required to build or run a package. This is distinct from `deploy sign`
(§1.4), which signs a *container image* — both now use the same built-in
Ed25519 primitive, but `deploy sign` signs the pushed image manifest as an
OCI 1.1 artifact, while these three commands sign the Leonardo *package
zip* itself (no external binary needed to sign, and none needed to verify
at load time either — see §2.4).

```
leonardo-c keygen -o <prefix>
leonardo-c sign <package.zip> --key=<priv-key-file> [-o <output.zip>]
leonardo-c verify <package.zip> --trust-key=<pub-key-file>
```

| Command | Does |
|---|---|
| `keygen -o <prefix>` | Writes `<prefix>.priv` and `<prefix>.pub` — raw 32-byte Ed25519 keys (not PEM). Refuses to overwrite either file if it already exists |
| `sign <zip> --key=<priv>` | Signs the package's raw `manifest.json` bytes, embedding the signature as a new `manifest.sig` zip entry. Defaults to overwriting `<zip>` in place (via a temp file + rename); `-o <output>` writes elsewhere instead |
| `verify <zip> --trust-key=<pub>` | Standalone verification outside the runtime (for a release pipeline, before shipping). Prints `VALID`/`INVALID`/`UNSIGNED` and exits 0 only on `VALID` |

`sign`ing a package that's already signed replaces the prior
`manifest.sig` rather than adding a second one. Signing never touches
any other zip entry — module `.so`s, `manifest.json` itself, and any
`native/<name>` entries are copied through byte-for-byte.

### 1.5b The compatibility key — `compat-key`

```
leonardo-c compat-key        (also --compat-key)
leonardo --compat-key        (the runtime)
```

Each prints, on stdout, the compatibility key it was built with
(`compat/key`, docs/driver-model.md §3.3b). Packages carry an HMAC of
their sources under the compiler's key, which the runtime checks against
its own: the two must print the same key for the runtime to load what the
compiler builds. Not a secret: a check you can do by hand.

### 1.5c A node's secrets — `secrets keygen`/`pubkey`/`seal`/`open`

A node's secrets (an AI driver's API keys, the REST gateway's bearer key)
are kept in one JSON file sealed to a key pair, never on the command
line: the sealed file can be copied and deployed with the settings, only
the key file must be protected. A node opens it at start with
`--secrets=<file> --secrets-key=<key-file>` (§2.2c).

```
leonardo-c secrets keygen --out=<key-file> [--force]
leonardo-c secrets pubkey --key=<key-file>
leonardo-c secrets seal --to=<public-key or key-file> <plain.json> -o <sealed-file>
leonardo-c secrets open --key=<key-file> <sealed-file>
```

| Command | Does |
|---|---|
| `keygen --out=<key-file>` | Writes a new P-256 key pair to `<key-file>` with mode 0600 and prints its public key. Refuses to replace an existing key file (a new key can't open what the old one sealed) unless `--force` |
| `pubkey --key=<key-file>` | Prints the key's public key |
| `seal --to=<pub> <plain.json> -o <file>` | Seals a JSON object (a section per driver) to the public key: `--to=` is the public key itself, or a file holding it or the whole key. Refuses content that isn't a JSON object |
| `open --key=<key-file> <file>` | Prints the plain JSON, to check or edit a file; fails on a file sealed to another key or changed since it was sealed |

The plain content has a section per driver:

```json
{"ai": {"models": {"gemma-4": {"api_key": "..."}}},
 "rest": {"auth_key": "..."}}
```

The scheme is ECIES on P-256 with HKDF-SHA256 and AES-256-GCM
(`crypto.sealed`); the crypto runs as the Leonardo program
`runtime/secrets-tool/leonardo-secrets.zip` (built by `make -C runtime`),
which `leonardo-c` starts with the runtime. To rotate: seal a new file
and restart the nodes.

### 1.5d Windows code signing — `authenticode sign`/`verify`

```
leonardo-c authenticode sign <file.exe | file.dll>... (--authenticode-pfx=<file> | --authenticode-cmd="... {file}") [--authenticode-timestamp=<url>]
leonardo-c authenticode verify <package.zip | file.dll | file.exe> [--ca=<root certificates>]
```

`verify` lists every Windows executable or DLL in a package (or the one
file): ✓ signed and verified (naming the signer), ✗ unsigned or not
verifying; exit 1 if any is ✗. `--ca=` verifies against other roots than
the system's (osslsigncode), for a test certificate. `sign` signs loose
files with the same options and environment as `build --authenticode-...`
(a release's own binaries). Authenticode tells Windows who published the
code; the Ed25519 package signature (§1.5) tells the Leonardo runtime. The
developer's guide, with certificate routes and examples, is
docs/windows/signing.md.

### 1.6 Environment variables

| Var | Effect |
|---|---|
| `LEONARDO_LOG` | Path for the `leonardo` runtime's debug log (default: `./leonardo-debug.log`) |
| `LEO_LANG` | `it` for Italian compiler and LSP messages, `en` (the default) for English. `--lang` overrides it. |
| `LEO_HOME` | Explicit override for locating `sdk/`, the default driver zip, and `sdk-lib/sdk.zip` — tried first, before the usual cwd-relative/walk-up-from-entry-file/next-to-binary lookup tiers. Not used if unset, empty, or the directory doesn't actually exist there. Set this when the SDK/runtime aren't in their default relative locations — e.g. a split/side-by-side install, switching between SDK builds, or an extracted `distribution/build-linux-x64.sh` package laid out elsewhere: `LEO_HOME=/path/to/extracted/leonardo-linux-x64` |

---

## 2. `leonardo` — the runtime loader

```
leonardo <package.zip> <module_name> [flags]
```

Verifies every module's SHA256, loads its `.so`, resolves symbols, and
calls `<module_name>.run()`. Normally invoked *for you* by `leonardo-c
run`/`cluster`/`deploy` — but it's a standalone binary and can be
invoked directly (e.g. in a container `ENTRYPOINT`, per the deployment
spec's `CMD ["run", "/app/myapp.zip"]`).

**Stopping a node.** On Linux, `SIGTERM` ends the process through a thread
of the runtime's own: it flushes stdout and stderr, writes the handle
census when `LEO_HANDLE_CENSUS` is set, and exits with status 143, the
status the shell reports for a process the signal killed (since 0.7;
before, the signal's default action killed the process without flushing
anything). The libraries' exit handlers don't run while other threads
still work: what a node must keep is on disk or in a peer. Commands a
program starts can be stopped with `SIGTERM` as usual. `SIGKILL` still
ends the process at once. Windows has no `SIGTERM`.

### 2.1 Package dependency resolution

By default, every `leonardo` invocation loads an ordered dependency
list — `[sdk-lib/sdk.zip, default-driver/runtime-drivers.zip]` (paths
resolved relative to the running binary) — **before** the target app
package. A package bundling a module name already provided by an
earlier-loaded package is a hard load error (no silent de-duplication);
a package referencing an `external_modules` name nothing earlier
provides is likewise a hard error.

| Flag | Meaning |
|---|---|
| `--pkg=<path.zip>` (repeatable) | Gives the **complete** ordered dependency list explicitly — no implicit defaults merged in. Loaded in the order given, before the app package |
| `--global-driver=<path.zip>` | Sugar: keep the default SDK zip, override just the driver slot. Mutually exclusive with `--pkg=` |

Exactly one loaded dependency package must have `kind: "driver"` in its
manifest; `kind: "app"` is rejected as a dependency (app packages are
always terminal, never depended on).

### 2.2 Cluster bootstrap flags

Present when the compiled package declares a `global` variable (which
force-bundles `driver.loader`) or is run via `leonardo-c run
--cluster=enabled`:

| Flag | Default | Meaning |
|---|---|---|
| `--cluster=enabled` | off | Turns on cluster bootstrap — starts `cluster.bootstrap.run()` on a background thread |
| `--ca=<path>` | `""` | mTLS CA certificate |
| `--cert=<path>` | `""` | mTLS node certificate |
| `--key=<path>` | `""` | mTLS node key |
| `--my-host=<host>` | `127.0.0.1` | The address THIS node advertises to peers (in its own join request, and in the gossip config it hands to whichever seed it dials). Must be set to a reachable address when nodes run on separate containers/hosts — the default is only correct for same-host processes; a node telling its peer "call me back at 127.0.0.1" is telling it to call itself |
| `--node-id=<id>` | OS hostname, else `"leonardo-node"` | This node's identity |
| `--cluster-id=<id>` | `"default"` | Cluster name — mismatched cluster ids reject the join |
| `--rpc-port=<port>` | `58600` | `cluster.rpc` listen port |
| `--obs-port=<port>` | `0` (disabled) | `cluster.observability` HTTP listen port (`/health/live`, `/health/ready`, `/metrics`, `/peers`, `/tasks`) |
| `--gossip-node=<host:port>` | none | Seed node to join on startup |
| `--gossip-node2=<host:port>` | none | Second seed (lets a 3-node star topology reach full mesh — see `runner.c`'s own comment on why the gossip ticker alone can't) |
| `--gossip-interval-ms=<ms>` | `3000` | Gossip tick interval |
| `--stack-size=<MB>` | `256` | Overrides the default pthread stack size every scheduler worker thread is created with. Virtual-memory-only (mmap'd, lazily committed) so it costs no real RAM until used — lowering it trades headroom for a real risk: any worker can stack-overflow on deep recursion instead of never being able to. Must be a positive integer or the runtime refuses to start |

Unrecognized flags are silently ignored (forward-compatible with a
newer `leonardo-c` talking to an older runtime).

### 2.2c A node's secrets: `--secrets=`, `--secrets-key=`

| Flag | Default | Meaning |
|---|---|---|
| `--secrets=<file>` | none | The node's sealed secrets file (§1.5c) |
| `--secrets-key=<key-file>` | none | The key that opens it. The two go together |

The node opens the file once, before any driver starts
(`driver.secrets.open`), and keeps each section in its own memory, never
replicated or sent to another node; a driver reads its own section
(`leo_secrets_section("ai")`). A missing or unreadable file, the wrong
key, or a file changed since it was sealed stops the node, with a message
naming the file and never a secret. A key file other users can read
(group or other permission bits) is a warning suggesting `chmod 600`; the
node starts.

The REST gateway's bearer key comes from the `rest` section
(`{"auth_key": "..."}`). `--rest-auth-key=<key>` still works, with a
warning that a command line is visible to other users of the machine;
beside a sealed `rest.auth_key` it is ignored, with a warning.

### 2.2b Deploy-time authorization: `--enable-<name>`

Independent of cluster bootstrap — a generic mechanism, not specific to
gRPC. Off by default; a package that has, say, `driver.rpc_gateway`
compiled in and an app that calls `listen()` unconditionally still
serves nothing on a run without the matching `--enable-` flag.

| Flag | Default | Meaning |
|---|---|---|
| `--enable-rpc` | off | Authorizes `driver.rpc_gateway.listen()` to actually bind a socket (docs/driver-model.md §11.9). Without it, `listen()` returns `Err(...)` immediately — no TLS listener is ever created. |

Generic under the hood: any `--enable-<name>` is recorded (`runtime/
scheduler.c`'s `leo_runtime_flag_enable`/`leo_runtime_flag_enabled`),
queryable from Leonardo via `extern sync fn leo_runtime_flag_enabled
(name: *CChar) -> Int` — a future REST gateway's own `listen()`
reuses the identical mechanism with `--enable-rest`, no new C surface.

### 2.3 Observability HTTP endpoints

When `--obs-port=` is set (or `cluster.observability.bind()`/
`serve_background()` is called directly from Leonardo code), the
runtime exposes:

| Endpoint | Returns |
|---|---|
| `GET /health/live` | `{"alive":true}` — always 200 once the process answers |
| `GET /health/ready` | `{"ready":true\|false}` — `true` once the node has at least one known peer |
| `GET /metrics` | `peer_count`, `token_count`, `task_count` |
| `GET /peers` | Array of known peers (node_id, host, port, rtt_ms, capacity, last_seen_ms) |
| `GET /tasks` | Array of active tasks (task_id, peer_id, last_heartbeat_ms) |

### 2.4 Production signature enforcement

Off by default — dev/test (`leonardo-c run`, ad-hoc/unsigned zips) needs
no changes at all. When turned on, it applies to **every** package this
invocation loads: the app zip and every entry in the dependency list
(`sdk.zip`, the driver zip, anything from `--pkg=`) — signing "just the
app" is not sufficient once this is set, matching the deployment
requirement that production packages (including SDK and driver zips) be
signed, not just the top-level one.

| Flag | Meaning |
|---|---|
| `--require-signature` | Refuse to load any package that has no `manifest.sig`, or whose `manifest.sig` doesn't verify against `--trust-key=`. Requires `--trust-key=` — starting with one but not the other is a fail-fast startup error, before any package is touched |
| `--trust-key=<path>` | Raw 32-byte Ed25519 public key file (from `leonardo-c keygen`) every loaded package's signature is checked against |

Verification is a native OpenSSL EVP call (`runtime/package_verify.c`,
`libcrypto` already linked for TLS) — not a `cosign`/`openssl` subprocess
— because this check runs on every single node startup in production,
not as a one-time build step; a subprocess spawn per load would be a
needless cost and a needless dependency (no external binary has to be
installed on a production node just to start the Leonardo runtime).
Sign with `leonardo-c sign` (§1.5) at build/release time instead.

### 2.5 Runtime environment variables — remote calls

Each is read once, when the runtime starts. The four `LEO_LEASE_*`
settings must be the same on every node of a cluster: a node whose
values differ is refused when it joins, with "lease settings mismatch:
joiner has …, this node has …" as the reason, and stays out of the
cluster (E9), as a node with another application or driver signature is.

| Var | Default | Effect |
|---|---|---|
| `LEO_REMOTE_TIMEOUT_MS` | `5000` | The minimum wait, in milliseconds, before a call the scheduler sent to a peer can be declared lost. It is only a minimum: past it, the call is lost only once gossip has dropped the node running it, so a slow call on a live node keeps waiting. What happens then is in `docs/fault-recovery-guide.md` §7–§8 and §10. A value that isn't a positive integer is ignored. The explicit `remote_call` builtin doesn't read it: it takes its own `timeout_ms` argument. |
| `LEO_TLS_HANDSHAKE_MS` | `5000` | The bound, in milliseconds, on the TLS handshake of a node-to-node connection (`net.tls.connect`). It also bounds each gossip round as a whole (connect, handshake and answer). A peer that refuses or fails the connection is dropped at once, and the calls running on it are declared lost; a peer whose rounds time out is dropped only after three in a row (since 0.7: before, one timeout was enough), since a busy node is not a gone one. Raise it on nodes too loaded to complete a handshake in time (the test harnesses use 60000 under valgrind). A value that isn't a positive integer is ignored. |

| `LEO_TLS_HANDSHAKE_MS` | `5000` | The bound, in milliseconds, on the TLS handshake of a node-to-node connection (`net.tls.connect`). A connect that fails is a failed RPC. For gossip, a round that times out counts toward the peer's eviction, which takes 3 such rounds in a row (a refused connection evicts at once); an evicted peer's calls are declared lost. Raise it on nodes too loaded to complete a handshake in time (the test harnesses use 60000 under valgrind). A value that isn't a positive integer is ignored. |
| `LEO_AI_HEALTH_MS` | `5000` | On an AI node running the driver over HTTP (`ai-driver-http.zip`): how often, in milliseconds, its health loop probes the model endpoints marked down, bringing one back and announcing its model again when it answers (docs/ai-http-driver-design.md HD-5). A value that isn't a positive integer is ignored. |
| `LEO_JOURNAL_TTL_MS` | `600000` | How long, in milliseconds, the journal keeps a remote task's entries and directory records when no `DONE` arrives for it (a lost call, or a `DONE` that didn't get through), and the executor its placement memo. The journal driver sweeps about once a second. A value that isn't a positive integer is ignored (`docs/checkpoint-epic-d.md` D-D7). |
| `LEO_JOURNAL_RESULT_MAX` | `65536` | The largest result, in bytes, the journal keeps with a completed task that touches the world. A larger result is recorded as completed without its bytes. `0` keeps none. |
| `LEO_LEASE_RENEW_MS` | `1000` | How often, in milliseconds, a node renews the lease it holds with each node that keeps a journal copy of one of its running tasks (`docs/checkpoint-epic-e.md` E-D1). 1 to 3600000; anything else is ignored. |
| `LEO_LEASE_MS` | `5000` | The lease duration, in milliseconds: how long a task may act after its journal copies last acknowledged its node, and how long a caller's decider waits after sealing a lost call before reading the journal (E-D2, E-D6). 1 to 3600000. |
| `LEO_LEASE_DRIFT_PCT` | `10` | The margin for clock-rate drift, as a percent of the lease, added on the replica's side and to the decider's wait. 0 to 1000. |
| `LEO_LEASE_CUTOFF_PCT` | `20` | An I/O call is refused once less than this percent of the lease remains, covering a stall between the check and the call (design §8.5 rule 3). 0 to 99. |
| `LEO_TEST_DROP_RESULT` | unset | **Test only.** A qualified function name (`app.charge`). On a node running that function for a remote caller, once the journal has flushed the completion, the answer is never sent: the task prints `RESULT dropped <task id>` and blocks, and the test kills the node. The caller sees a lost call whose result the journal holds (`tests/run_journal_test.sh`, `docs/checkpoint-epic-d.md` M3). Never set it in production. |
| `LEO_TEST_NO_TOKENS` | unset | **Test only.** When exactly `1`, this node issues no tokens, so no peer sends it work: a multi-node test can keep its caller out of the way (`tests/run_journal_test.sh`). Never set it in production. |
| `LEO_TEST_PARTITION_FILE` | unset | **Test only.** A file path. While the file exists, this node refuses every inbound cluster RPC and fails every outbound one, while its process and tasks keep running: a healthy node cut off from the network (`tests/run_lease_test.sh`, `tests/run_campaign.sh`, E-D9). Never set it in production. |
| `LEO_TEST_LAPSE_TOKENS` | unset | **Test only.** `<n>`: this node refuses the first n dispatches of each function in a row for their token, as it does a token that lapsed on the way. The caller must wait for a fresh one (`tests/agents/lapsed`). Never set it in production. |
| `LEO_TEST_CPU_BUSY` | unset | **Test only.** When exactly `1`, every core of this node reads busy to the capacity check, as on a machine whose CPU another process holds. `tests/agents/cpufull` starts its AI node this way: an AI node still grants agent tokens, whose capacity is the model's, not the CPU's. |
| `LEO_TEST_CPU_IDLE` | unset | **Test only.** When exactly `1`, every core reads free, so the node grants slot tokens however loaded the machine is. For tests that check where work lands (`tthird`'s tool node, the sessions suite's sess-b), which a busy machine would otherwise move. |
| `LEO_TEST_FORCE_REMOTE` | unset | **Test only.** When exactly `1`, every call that can be sent to a peer is sent whenever a cached token exists. It skips the CPU-load and cost gates that normally decide (`docs/distributed-scheduler-architecture.md` §14.5), so multi-process tests don't depend on host load (`tests/run_remote_failure_test.sh`). Never set it in production. |

---

## 3. leonardo-tools — `sdk/tools/*`

The deployment tooling described by the tooling/deployment design docs,
written in Leonardo and dispatched via `leonardo-c deploy` (§1.4). Not
all of it works yet — pieces backed by pure computation or an existing
SDK primitive are real; pieces needing a capability the SDK doesn't have
yet (a K8s API client, an X.509 CA operation) are stubs with a real
signature and an error naming exactly what's missing.

`os.process`'s argv-based subprocess primitive (`ProcessBuilder`,
`runtime/process_ops.c`) still exists and is still real, but `deploy
build`/`push`/`sign` no longer use it: those three now build, push, and
sign container images natively, with no `docker`/`cosign` subprocess of
any kind. The pipeline is pure Leonardo + a small amount of new FFI for
the two syscalls Leonardo genuinely cannot do itself — client-TLS connect
(`net.tls.connect_client`, system trust store + SNI + hostname
verification, `runtime/tls_ops.c`) and Ed25519 sign/keygen
(`crypto.signing`, `runtime/ed25519_ops.c`) — everything else (SHA-256
digests, the USTAR layer writer, the Registry API v2 client, image
assembly, the OCI 1.1 artifact signature) is Leonardo source, not C:

- `crypto.hashing.sha256` — pure-Leonardo FIPS 180-4 SHA-256, used for
  every digest this pipeline computes (blob refs, manifest refs,
  `diff_ids`).
- `core.tar` — pure-Leonardo USTAR writer (`TarEntry`/`write`) for this
  package's own new layer. Writer-only: pulled base-image layers are
  opaque content-addressed bytes, re-pushed byte-for-byte, never parsed
  as tar.
- `tools.deploy.registry` — Docker Registry API v2 client on top of
  `net.http`: anonymous/bearer-token auth challenge handling, manifest
  and blob GET (with SHA-256 verification against the requested digest),
  CDN blob-redirect following (`307`+`Location`, no auth header on the
  redirect target), monolithic blob PUT, manifest PUT.
- `tools.deploy.oci` — pulls a base image (manifest+config+every layer's
  bytes), builds this package's own layer via `core.tar`, and rebases
  the config/manifest JSON (string templating over the OCI-required
  fields only — `history`/`config` are optional and omitted) to append
  the new layer.
- `tools.deploy.builder` — `build_container` (local-only: pull base +
  assemble the new layer + rebase, no network write) and
  `push_container` (push every base layer, the new layer, the config,
  and the manifest via `tools.deploy.registry`).
- `tools.deploy.signer` — `sign_image` signs the pushed manifest's raw
  bytes (never a re-serialization) with `crypto.signing` (Ed25519),
  pushed as an OCI 1.1 artifact manifest (`subject` pointing at the
  signed manifest, `artifactType` set so it's filterable) — on a
  referrers-capable registry this auto-registers under
  `/v2/<repo>/referrers/<digest>` on push, no separate call needed, so
  registry UIs/`docker manifest`/`oras discover` see it as attached the
  same way a cosign/notation signature would. It's also pushed under a
  predictable fallback tag (`sha256-<hex>.sig`). `verify_image` re-
  fetches the current manifest fresh (so a changed image naturally
  fails a stale signature lookup) and looks up the signature via the
  referrers API first, falling back to the tag on anything short of a
  clean referrers hit — no referrers support, no matching entry, or a
  fetch failure all fall back the same way. `register_rekor`/
  `verify_rekor` are gone entirely — no cosign/Rekor interop is in scope.

Not live-pushed end to end in this environment (no registry credentials
available here), but every piece up to that boundary is validated against
real registries: `tests/registry_client_smoke.leo` reads a real manifest
+ config from `registry-1.docker.io`, `tests/oci_pull_smoke.leo` pulls a
real base image, and `tests/sdk_oci_test.leo`/`tests/sdk_tar_test.leo`
cross-validate the produced tar/JSON byte-for-byte against the system
`tar` binary and hand-checked field values.

| Module | Status | Notes |
|---|---|---|
| `tools.deploy.builder` | Real, native | `build_container`/`push_container` over `tools.deploy.oci`/`registry` — no `docker` CLI/daemon involved. Push is code-reviewed against real-registry protocol behavior confirmed in this session, not live-pushed (no credentials available here) |
| `tools.deploy.signer` | Real, native | `sign_image`/`verify_image` over `crypto.signing` (Ed25519) + `tools.deploy.registry` — no `cosign` binary involved. Same code-reviewed-not-live-pushed caveat as `builder` above |
| `tools.deploy.cluster` | Stub | needs `tools.deploy.config` wired to resolve a target node + mTLS creds before it can call `cluster.rpc.admin_list`/`admin_shutdown` |
| `tools.deploy.health` | Real | `readiness()`/`liveness()`/`cluster_metrics()` over `cluster.observability.is_ready()` + `cluster.state` |
| `tools.deploy.config` | Real | ConfigMap/Secret access — named getters over `os.process.env` |
| `tools.deploy.updater` | Stub | needs a manifest-introspection primitive (Symbol/Type Table diff is compiler-only today) + a K8s rollout client |
| `tools.deploy.scaler` | Real | `generate_hpa_manifest` — pure YAML templating |
| `tools.model.downloader` | Orchestration real, byte-fetch stubbed | lock/ready protocol works end to end with no network; `fetch_model_bytes` (huggingface/s3/registry/custom) is a separate, unbuilt pluggable-driver feature |
| `tools.model.registry` | Real | lock/ready marker files over `os.fs` |
| `tools.network.policy` | Real | `generate_network_policy` — pure YAML templating |
| `tools.network.mtls` | Stub | needs an X.509 CA-signing/offline-verify primitive (`net.tls` only wraps OpenSSL's connect/listen/accept path) |

The spec's `agent health_analyzer(...)` / `resident agent
cert_manager()` blocks aren't implementable yet at all — `agent` isn't a
real Leonardo construct (see the paused `ai.core.lib` design track) —
represented as plain `fn`s with a stable name/shape.

---

## 4. Build & test tooling

| Command | Does |
|---|---|
| `cargo build [--release]` (in `compiler/`) | Builds `leonardo-c` — debug output lands at `target/debug/leonardo-c` (what `runtime/Makefile`'s `LEONARDOC` variable points to by default) |
| `make -C runtime/` or `make -C runtime/ all` | Builds, in order: `leonardo` (runtime binary) → `sdk-lib/sdk.zip` (`leonardo-c build --lib` over every `sdk/**/*.leo` file, minus a few ephemeral entry-point modules) → `default-driver/runtime-drivers.zip` (`leonardo-c build --driver default-driver-src/globalmemory.leo`, which auto-depends on `sdk-lib/sdk.zip` internally) |
| `make -C runtime/ sdk-lib/sdk.zip` | Rebuild just the SDK library zip (needed after adding/editing any `sdk/**/*.leo` file) |
| `bash tests/run_all.sh` | Runs every `.leo` test file under `tests/` through `leonardo-c run`, reports PASS/FAIL per file |
| `bash tests/run_sdk_tests.sh` | Same, scoped to the `sdk_*_test.leo` files, with each file's own internal pass/fail counts |
| `bash runtime/rpc_smoke_test.sh` | Two-process `cluster.rpc` smoke test (server + client as separate OS processes, real mTLS handshake) |
| `bash runtime/gen_test_certs.sh <dir>` | Generates a throwaway CA + node cert/key pair for mTLS-dependent tests |
| `cargo test` (in `compiler/`) | Rust unit test suite for the compiler itself (lexer/parser/typeck/codegen/package) |
