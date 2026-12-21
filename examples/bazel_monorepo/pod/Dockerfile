# Minimal runtime image for a Leonardo app: distroless/cc (glibc +
# libstdc++ + libgcc_s + ca-certificates + tzdata, nothing else — no
# shell, no package manager, no coreutils). Matches exactly what
# distribution/README.md documents as leonardo's own dynamic-link
# requirements — nothing more is needed here.
FROM gcr.io/distroless/cc-debian12

# ADD (not COPY) — auto-extracts a local build-context tarball as part of
# the image layer, entirely at build time. No tar/shell needs to exist
# inside the final distroless image for this to work.
ADD pod_payload.tar /

# Exec-form (JSON array), not shell-form — distroless/cc has no /bin/sh
# at all, so a shell-form ENTRYPOINT (or a #!/bin/sh entrypoint script)
# can't resolve its interpreter. This execve()s /app/leonardo directly,
# no shell involved.
#
# --pkg= order matches runner.c's own implicit default order (sdk, then
# driver, then further deps) — greeter.zip/mathutils.zip are here because
# app.zip was built with --dep= against them (skips re-bundling their
# code into app.zip's own output), so the runtime needs them loaded as
# separate packages too; see pod/BUILD.bazel's own note on this.
ENTRYPOINT ["/app/leonardo", "/app/app.zip", "examples.app.main", "--pkg=/app/sdk.zip", "--pkg=/app/runtime-drivers.zip", "--pkg=/app/greeter.zip", "--pkg=/app/mathutils.zip"]
