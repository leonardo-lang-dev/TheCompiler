"""Wraps a Leonardo distribution directory (the layout
distribution/build-linux-x64.sh produces: leonardo-c, leonardo, sdk.zip,
sdk-lib/sdk.zip, default-driver/runtime-drivers.zip, sdk/) as a Bazel-visible
external repository, so leonardo_library/leonardo_binary/leonardo_test
(defs.bzl) can depend on its files as action inputs and point LEO_HOME at
it directly (see CLAUDE.md/docs/status.md's LEO_HOME writeup for why this
is exactly the mechanism Bazel's sandboxed execution needs: the sandbox
never guarantees the toolchain binaries and this repo's other files sit
next to each other the way the un-sandboxed binary-relative lookups
assume).
"""

def _leonardo_toolchain_repository_impl(repo_ctx):
    dist_dir = repo_ctx.path(repo_ctx.attr.dist_dir)
    for entry in dist_dir.readdir():
        repo_ctx.symlink(entry, entry.basename)

    repo_ctx.file("BUILD.bazel", """
filegroup(
    name = "toolchain_files",
    srcs = glob(["**/*"], exclude = ["BUILD.bazel"]),
    visibility = ["//visibility:public"],
)

# Individually addressable runtime-only files (leonardo + its two default
# assets, no leonardo-c, no sdk/ SOURCE tree, no default-driver/README.md
# etc.) — for consumers that want just what's needed to RUN a compiled
# package (e.g. a container-image payload) without pulling in the whole
# toolchain_files filegroup, which also carries leonardo-c and every SDK
# .leo source file (needed for leonardo-c's own import resolution, not by
# leonardo at runtime).
exports_files([
    "leonardo",
    "sdk-lib/sdk.zip",
    "default-driver/runtime-drivers.zip",
])
""")

leonardo_toolchain_repository = repository_rule(
    implementation = _leonardo_toolchain_repository_impl,
    attrs = {
        "dist_dir": attr.string(
            mandatory = True,
            doc = "Absolute path to an extracted Leonardo distribution directory.",
        ),
    },
    local = True,
    doc = "Local-path variant, for development and CI machines with the toolchain already unpacked on disk. An http_archive-fetching variant (pointing at a released leonardo-linux-x64.tar.gz) is the natural next step once real releases exist — same consumption API on the defs.bzl side either way, since both produce a @leonardo_dist//:toolchain_files filegroup.",
)
