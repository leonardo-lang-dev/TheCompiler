# Packaging a Leonardo app as a minimal container image

Bazel builds the hermetic payload (via `rules_pkg`'s `pkg_tar`); plain
`docker build` assembles the final OCI image on top of it. Verified
end-to-end: ~12.3MB total image, no shell, correct program output.

## Why not `rules_oci`

`rules_oci` is the modern, actively-maintained way to build OCI images
directly in Bazel with no `docker build` step at all — genuinely the
better tool for this in general. It wasn't used here because its own
dependency chain (`aspect_bazel_lib`, `bazel_features`, `bazel_skylib`,
`package_metadata`, `platforms`, `tar.bzl`) is bzlmod-first, and this
environment's outbound network policy blocks `bcr.bazel.build` (the
Bazel Central Registry bzlmod needs) the same way it blocks
`mirror.bazel.build` — confirmed directly, not assumed (`bazel build`
under bzlmod fails immediately trying to resolve `rules_java` from BCR
before any project-specific dependency is even touched). `rules_pkg`'s
own dependency chain is far shallower (just `bazel_skylib` + `platforms`,
both with a `github.com` release-asset fallback URL already baked into
`rules_pkg_dependencies()` itself, confirmed fetchable) — a pragmatic
choice for *this* environment's constraints, not a statement that
`rules_oci` is the wrong tool in general. Revisit if/when bzlmod access
is available.

## Two things that had to be worked out, both non-obvious

1. **`--dep=<zip>` isn't just a build-time concern.** `//app` was built
   with `--dep=greeter.zip --dep=mathutils.zip` (`bazel/leonardo/`'s
   `leonardo_binary` rule always does this for a target's `deps`), so
   `app.zip`'s own manifest declares `examples.greeter`/
   `examples.mathutils` as *externally provided* — the runtime needs
   them loaded as separate `--pkg=` packages, or it fails with `requires
   module '...' (declared external), but no earlier-loaded package
   provides it`. This is the exact same two-part `--dep=`-plus-source
   pattern documented in `bazel/leonardo/README.md` for *build* time,
   showing up again at *run* time — the container has to carry
   `greeter.zip`/`mathutils.zip` too, not just `app.zip`.
2. **`distroless/cc` has no shell at all.** An `ENTRYPOINT` pointing at a
   `#!/bin/sh` script fails with a misleading `exec: /app/entrypoint.sh:
   no such file or directory` — the script itself is right there; the
   missing file is `/bin/sh`, the shebang's interpreter, which
   distroless deliberately doesn't ship. Confirmed directly
   (`docker run --entrypoint=/bin/sh ...` → `stat /bin/sh: no such file
   or directory`). Fixed by using Docker's exec-form (JSON array)
   `ENTRYPOINT`, which `execve()`s the target binary directly — no shell
   involved at any point, which is what a shell-less base actually
   requires, not a workaround for one.

## `os.process`/`core.shell` — a real constraint on `distroless`, not this example

`sdk/os/process.leo`'s `command(program).run(timeout_ms)` API (plus
`sdk/core/shell.leo`) lets a Leonardo program shell out to external
binaries. `distroless/cc` has none — no shell, no coreutils, nothing but
glibc/libstdc++/libgcc_s. An app that doesn't use those modules (like
this example) is unaffected; an app that does would need either a
Debian-slim-based image instead, or a custom distroless-derived image
with the specific external binaries it needs copied in.

## Build it yourself

```bash
cd examples/bazel_monorepo
bazel build --noenable_bzlmod //pod:pod_payload
cp bazel-bin/pod/pod_payload.tar pod/pod_payload.tar
docker build -t leonardo-pod-example -f pod/Dockerfile pod/
docker run --rm leonardo-pod-example
```

Expected output:

```
[leonardo-runtime] leonardo-runtime v0.3.1 starting
...
Hello, Bazel!
double(21) = 42
```

(`--noenable_bzlmod` because this WORKSPACE — and `rules_pkg`'s own
dependency setup — predates bzlmod; see "Why not `rules_oci`" above for
why bzlmod itself isn't usable here regardless.)

`pod_payload.tar` has to be copied into `pod/` before `docker build`
because Docker's build context can't reach outside itself, and
`bazel-bin/` is a symlink pointing outside the workspace entirely into
Bazel's own cache directory — this copy step is the one piece of this
pipeline that isn't purely hermetic-Bazel, a direct consequence of using
plain `docker build` instead of `rules_oci`.
