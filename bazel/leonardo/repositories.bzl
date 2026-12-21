"""WORKSPACE-loadable entry point — mirrors rules_rust's
rust_register_toolchains()/rules_rust_dependencies() naming convention.
"""

load("//bazel/leonardo:toolchain.bzl", "leonardo_toolchain_repository")

def leonardo_register_toolchain(dist_dir):
    """Registers @leonardo_dist from a local, already-extracted Leonardo
    distribution directory (distribution/build-linux-x64.sh's output
    layout). `dist_dir` must be an absolute path.
    """
    leonardo_toolchain_repository(
        name = "leonardo_dist",
        dist_dir = dist_dir,
    )
