# rules_leonardo — building large Leonardo codebases with Bazel

`leonardo-c build` already compiles whole directories of `.leo` files
into a single `.zip` package, and already has a `--dep=<zip>` flag for
depending on another already-built package instead of recompiling its
code — the exact target-graph shape (`srcs`/`deps`, one compiled artifact
per target) Bazel needs. This ruleset is a thin wrapper around that
existing interface: it doesn't teach `leonardo-c` anything new, it just
gives Bazel visibility into targets it already knows how to build, so a
monorepo with many Leonardo packages/services gets Bazel's
dependency-graph-driven rebuild triggering (only rebuild targets whose
sources actually changed) and cross-language build orchestration.

## What this gives you (and what it doesn't)

Each `leonardo_library`/`leonardo_binary`/`leonardo_test` target compiles
to one `.zip` via one `leonardo-c build` action — the same granularity
`leonardo-c` itself already works at. That means:

- **Real value**: a large monorepo with many Leonardo targets only
  rebuilds the ones whose sources (or whose dependencies) actually
  changed, integrates into the same dependency graph as any other
  language's Bazel targets in the same repo, and can use Bazel's remote
  caching for whole-target artifacts.
- **Not provided**: fine-grained "one file changed inside a single huge
  Leonardo binary, only recompile that file" incrementality —
  `leonardo-c` doesn't expose a compilation unit smaller than "this
  target's whole `srcs` list" today, so neither does this ruleset. If
  that's the actual bottleneck, the fix is in the compiler's own
  compilation model, not in a build-system wrapper around it.

## Usage

First, make this repo (or wherever you vendor `bazel/leonardo/` from)
visible to your own WORKSPACE under some external-repo name — a
`local_repository` for a path on disk (what `examples/bazel_monorepo/`
below does, pointed at its parent directory), or an `http_archive`/`git_repository`
fetch for anything further away. The name you give it (`@leonardo` below)
is entirely up to you:

```python
# WORKSPACE
local_repository(
    name = "leonardo",  # or http_archive/git_repository — your call
    path = "/path/to/leonardo",
)

load("@leonardo//bazel/leonardo:repositories.bzl", "leonardo_register_toolchain")

leonardo_register_toolchain(
    dist_dir = "/path/to/extracted/leonardo-linux-x64",  # distribution/build-linux-x64.sh's output layout
)
```

```python
# some/package/BUILD.bazel
load("@leonardo//bazel/leonardo:defs.bzl", "leonardo_library")

leonardo_library(
    name = "greeter",
    srcs = glob(["*.leo"]),
    visibility = ["//visibility:public"],
)
```

```python
# some/app/BUILD.bazel
load("@leonardo//bazel/leonardo:defs.bzl", "leonardo_binary", "leonardo_test")

leonardo_binary(
    name = "app",
    srcs = ["main.leo"],
    deps = ["//some/package:greeter"],
    module_name = "some.app.main",  # must match main.leo's `module` declaration
)

leonardo_test(
    name = "app_test",
    srcs = ["main_test.leo"],
    deps = ["//some/package:greeter"],
    module_name = "some.app.main_test",
)
```

```
bazel build //some/app
bazel run   //some/app
bazel test  //some/app:app_test
```

See `examples/bazel_monorepo/` (a self-contained nested Bazel workspace,
two `leonardo_library` targets plus one `leonardo_binary`/`leonardo_test`
depending on both) for a validated, runnable end-to-end example — from
its own directory:

```
cd examples/bazel_monorepo
bazel run //app
```

## How it works

- **Toolchain**: `leonardo_toolchain_repository` (`toolchain.bzl`) wraps
  an extracted Leonardo distribution directory as a Bazel-visible
  external repository (a `filegroup` of every file in it), local-path
  only today — an `http_archive`-fetching variant pointed at a released
  `leonardo-linux-x64.tar.gz` is the natural next step once real releases
  exist, with the same consumption API on the `defs.bzl` side either way.
- **`LEO_HOME`**: every action sets it (to the toolchain's own directory
  inside the sandbox). This is exactly the mechanism `LEO_HOME` was built
  for (see `docs/status.md`) — Bazel's sandboxed execution never
  guarantees `leonardo-c`/`leonardo` sit next to their assets the way the
  un-sandboxed binary-relative lookups assume, and `LEO_HOME` sidesteps
  that entirely rather than depending on Bazel happening to preserve a
  particular relative layout.
- **Dependency source + `--dep=`, both**: `--dep=<zip>` alone only tells
  `leonardo-c` to skip *re-bundling* an externally-provided module's
  compiled code into this target's own output — it still needs that
  module's `.leo` *source* on the command line to parse/typecheck this
  target's calls into it (the exact two-part mechanism the SDK itself
  already uses: the `sdk/` source tree for imports, `sdk.zip` via
  `--dep=` to avoid re-bundling it into every program). `LeonardoInfo`
  (the provider every rule returns) carries both a target's own `.zip`
  and its transitive `.leo` sources for this reason.
- **`--pkg=` at run time is all-or-nothing**: the `leonardo` runtime's
  default `[sdk.zip, driver.zip]` dependency list is only applied when
  no `--pkg=` is given at all — supplying any `--pkg=` (as
  `leonardo_binary`'s generated run-wrapper does, for the target's own
  deps) makes it the *complete* list, so the wrapper also names the
  toolchain's `sdk-lib/sdk.zip` and `default-driver/runtime-drivers.zip`
  explicitly, in the same order the implicit default list uses.
- **Runfiles, not `bazel-bin`-relative paths**: `leonardo_binary`'s
  generated run-wrapper resolves the toolchain/package/dep paths through
  Bazel's runfiles tree (`$RUNFILES_DIR`, falling back to
  `${BASH_SOURCE[0]}.runfiles` for plain `bazel run` where
  `$RUNFILES_DIR` isn't set) rather than a `bazel-bin`-relative
  `../leonardo_dist/...` guess, which only happens to be correct for
  some invocation shapes and not others (`bazel test` in particular runs
  the executable through its own test-setup wrapper, where it isn't).

## Known limitation

`bazel test`'s test-target analysis always pulls in
`@remote_coverage_tools` regardless of whether `--collect_code_coverage`
is passed — a long-standing Bazel quirk, not specific to this ruleset.
If your network policy blocks `mirror.bazel.build`, pass
`--override_repository=remote_coverage_tools=<empty stub repo>` (a
directory with just a `WORKSPACE` and a `BUILD` file exporting empty
`coverage_report_generator`/`coverage_output_generator` filegroups).
