"""leonardo_library / leonardo_binary / leonardo_test — Bazel rules
wrapping `leonardo-c build[--lib]` so a large multi-package Leonardo
codebase gets Bazel's dependency-graph-driven rebuild triggering and
monorepo-wide orchestration, without needing leonardo-c itself to expose
any finer-grained (per-module) compilation unit than "one directory's
worth of .leo files compiled to one .zip" — which is the granularity
leonardo-c's own --dep=<zip> flag already works at.

Each target compiles its `srcs` (plus every dep's already-built .zip,
passed through as --dep=) into one .zip via a single `leonardo-c build`
action. `deps` must themselves be leonardo_library (or leonardo_binary)
targets — LeonardoInfo carries each target's own .zip plus the transitive
depset of every zip beneath it, so a leonardo_binary three levels deep in
a dependency chain still gets every upstream .zip listed once each, not
duplicated per edge.
"""

LeonardoInfo = provider(
    doc = "Propagates a built Leonardo package (.zip) and its transitive dependency zips/sources.",
    fields = {
        "zip": "File: this target's own compiled .zip.",
        "transitive_zips": "depset[File]: this target's zip plus every zip beneath it in the dependency graph.",
        "transitive_srcs": "depset[File]: this target's own .leo sources plus every source file beneath it. --dep=<zip> alone only tells leonardo-c to skip RE-COMPILING an externally-provided module into this target's own output — it still needs that module's own .leo SOURCE on the command line to parse/typecheck cross-module calls into it (the exact same two-part mechanism the SDK itself uses: the sdk/ source tree for imports, sdk.zip via --dep= to avoid re-bundling it into every program).",
    },
)

def _toolchain_files(ctx):
    return ctx.attr._toolchain.files.to_list()

def _find_leonardoc(toolchain_files):
    for f in toolchain_files:
        if f.basename == "leonardo-c":
            return f
    fail("leonardo-c not found among toolchain files — check the leonardo_toolchain_repository's dist_dir")

def _find_sdk_zip(toolchain_files):
    for f in toolchain_files:
        # The FLAT copy (next to leonardo-c itself), not sdk-lib/sdk.zip
        # (the nested copy `leonardo`, the runtime, reads) — --dep= is a
        # leonardo-c (compiler)-side flag, and locate_sdk_lib_zip's own
        # convention is what it mirrors.
        if f.basename == "sdk.zip" and f.dirname == toolchain_files[0].dirname:
            return f
    return None

def _transitive_zips(zip_file, deps):
    transitive = [dep[LeonardoInfo].transitive_zips for dep in deps]
    return depset([zip_file], transitive = transitive)

def _transitive_srcs(own_srcs, deps):
    transitive = [dep[LeonardoInfo].transitive_srcs for dep in deps]
    return depset(own_srcs, transitive = transitive)

def _dep_zip_flags(deps):
    seen = {}
    flags = []
    for dep in deps:
        for z in dep[LeonardoInfo].transitive_zips.to_list():
            if z.path not in seen:
                seen[z.path] = True
                flags.append(z)
    return flags

def _dep_src_files(deps):
    seen = {}
    files = []
    for dep in deps:
        for f in dep[LeonardoInfo].transitive_srcs.to_list():
            if f.path not in seen:
                seen[f.path] = True
                files.append(f)
    return files

def _compile(ctx, lib_mode):
    toolchain_files = _toolchain_files(ctx)
    leonardoc = _find_leonardoc(toolchain_files)
    sdk_zip = _find_sdk_zip(toolchain_files)
    leo_home = leonardoc.dirname

    out_zip = ctx.actions.declare_file(ctx.label.name + ".zip")
    dep_zip_files = _dep_zip_flags(ctx.attr.deps)
    dep_src_files = _dep_src_files(ctx.attr.deps)
    # Every target — library or binary, lib_mode or not — gets the SDK zip
    # as an implicit dep: leonardo-c's own `--lib` build path (unlike
    # plain `build`/`run`) does NOT auto-discover-and-bundle it (see
    # compiler/src/main.rs's build dispatch: the SDK-discovery block is
    # gated on `!opts.lib_mode`, because --lib is also how sdk.zip itself
    # gets built and has no external SDK to depend on). A user-authored
    # leonardo_library that imports e.g. core.strings would otherwise fail
    # to resolve it under --lib. Harmless no-op --dep= for anything that
    # doesn't import SDK modules. The SDK's own .leo SOURCE (needed for the
    # same parse/typecheck-still-required reason dep_src_files exists) is
    # covered separately: it's found via LEO_HOME/sdk by leonardo-c's own
    # find_sdk_root, not passed as an explicit file here.
    all_dep_zips = list(dep_zip_files)
    if sdk_zip and sdk_zip.path not in [z.path for z in all_dep_zips]:
        all_dep_zips.append(sdk_zip)

    args = ctx.actions.args()
    args.add("build")
    if lib_mode:
        args.add("--lib")
    # leonardo_library has no cluster_enabled attr at all (a library isn't a
    # runnable node) — getattr's default keeps this shared _compile() safe
    # for both rules instead of duplicating it per-rule-kind.
    if getattr(ctx.attr, "cluster_enabled", False):
        args.add("--cluster=enabled")
    for src in ctx.files.srcs:
        args.add(src)
    # Dependency .leo SOURCE files — --dep=<zip> below only tells
    # leonardo-c to skip re-bundling an externally-provided module's
    # CODE into this target's own output; it still needs the SOURCE on
    # the command line to parse/typecheck this target's calls into it.
    # See LeonardoInfo.transitive_srcs's doc comment for the full
    # rationale (mirrors the SDK's own sdk/-source-plus-sdk.zip split).
    for src in dep_src_files:
        args.add(src)
    args.add("-o")
    args.add(out_zip)
    for z in all_dep_zips:
        args.add("--dep=" + z.path)

    ctx.actions.run(
        executable = leonardoc,
        arguments = [args],
        inputs = depset(
            ctx.files.srcs + dep_src_files + all_dep_zips,
            transitive = [depset(toolchain_files)],
        ),
        outputs = [out_zip],
        tools = [leonardoc],
        env = {"LEO_HOME": leo_home},
        mnemonic = "LeonardoBuild",
        progress_message = "Compiling Leonardo package %s" % ctx.label,
        execution_requirements = {"no-sandbox": ""} if ctx.attr._no_sandbox else {},
    )
    return out_zip

def _runfiles_path(ctx, f):
    # A File's short_path is workspace-root-relative, e.g. "app/app.zip"
    # for a main-repo file or "../leonardo_dist/leonardo" for a file that
    # came from the @leonardo_dist external repo. The runfiles tree Bazel
    # materializes alongside a `bazel run`/`bazel test` executable
    # (<script>.runfiles/) mirrors that exact shape: main-repo files live
    # under <runfiles>/<main_workspace_name>/..., external-repo files
    # live under <runfiles>/<repo_name>/... (the "../" stripped, nothing
    # else changes) — so this is a pure string transform, no extra
    # runfiles-library dependency (bazel_skylib's rlocation helper) needed
    # for the plain-symlink-tree case this targets.
    if f.short_path.startswith("../"):
        return f.short_path[3:]
    return ctx.workspace_name + "/" + f.short_path

def _leonardo_library_impl(ctx):
    out_zip = _compile(ctx, lib_mode = True)
    info = LeonardoInfo(
        zip = out_zip,
        transitive_zips = _transitive_zips(out_zip, ctx.attr.deps),
        transitive_srcs = _transitive_srcs(ctx.files.srcs, ctx.attr.deps),
    )
    return [info, DefaultInfo(files = depset([out_zip]))]

def _leonardo_binary_impl(ctx):
    out_zip = _compile(ctx, lib_mode = False)
    info = LeonardoInfo(
        zip = out_zip,
        transitive_zips = _transitive_zips(out_zip, ctx.attr.deps),
        transitive_srcs = _transitive_srcs(ctx.files.srcs, ctx.attr.deps),
    )

    toolchain_files = _toolchain_files(ctx)
    leonardo_runtime = None
    runtime_sdk_zip = None
    default_driver_zip = None
    for f in toolchain_files:
        if f.basename == "leonardo" and f.dirname == toolchain_files[0].dirname:
            leonardo_runtime = f
        elif f.basename == "sdk.zip" and f.dirname.endswith("/sdk-lib"):
            runtime_sdk_zip = f
        elif f.basename == "runtime-drivers.zip":
            default_driver_zip = f
    if not leonardo_runtime:
        fail("leonardo runtime binary not found among toolchain files")
    if not runtime_sdk_zip:
        fail("sdk-lib/sdk.zip not found among toolchain files")
    if not default_driver_zip:
        fail("default-driver/runtime-drivers.zip not found among toolchain files")

    # Passing ANY --pkg= to the runtime makes it the COMPLETE dependency
    # list — runner.c's own default-list logic (sdk.zip, then the driver
    # zip) is only applied when --pkg= is absent entirely (see its own
    # "If --pkg= was given at all, it is the complete list, no implicit
    # defaults merged in" comment). Once this rule's own deps need their
    # own --pkg= entries, the runtime's two implicit defaults have to be
    # named explicitly too, in the same [sdk, driver, ...] order the
    # implicit default list uses.
    dep_zips = _dep_zip_flags(ctx.attr.deps)
    all_pkg_files = [runtime_sdk_zip, default_driver_zip] + dep_zips
    pkg_flags = " ".join(["--pkg=\"$runfiles/%s\"" % _runfiles_path(ctx, z) for z in all_pkg_files])

    wrapper = ctx.actions.declare_file(ctx.label.name + "_run.sh")
    ctx.actions.write(
        output = wrapper,
        is_executable = True,
        # Bazel materializes a <this script>.runfiles/ symlink tree
        # alongside the script itself whenever it's invoked via
        # `bazel run`; `bazel test` instead runs it through its own
        # test-setup wrapper and communicates the runfiles location via
        # $RUNFILES_DIR (or $TEST_SRCDIR — its older/equivalent name),
        # which doesn't line up with ${{BASH_SOURCE[0]}} the same way — so
        # check that first, falling back to the run-time-derived location
        # (same two-tier check the official Bazel bash runfiles-library
        # bootstrap snippet uses, minus its further manifest-file fallback
        # for platforms without symlink support, not needed on Linux).
        # See _runfiles_path's doc comment for why plain string-stripping
        # short_path is enough to address into it either way, no extra
        # runfiles-library dependency.
        content = """#!/bin/bash
set -euo pipefail
runfiles="${{RUNFILES_DIR:-${{TEST_SRCDIR:-${{BASH_SOURCE[0]}}.runfiles}}}}"
export LEO_HOME="$runfiles/{leo_home}"
exec "$runfiles/{runtime}" "$runfiles/{pkg}" {module} {dep_flags} "$@"
""".format(
            # The runtime's own default-driver/runtime-drivers.zip
            # auto-resolution (resolve_runtime_asset_path, runner.c) needs
            # LEO_HOME set here too — it's a completely separate process
            # invocation from the leonardo-c *build* action above, so
            # setting it there doesn't carry over.
            leo_home = _runfiles_path(ctx, leonardo_runtime).rsplit("/", 1)[0],
            runtime = _runfiles_path(ctx, leonardo_runtime),
            pkg = _runfiles_path(ctx, out_zip),
            module = ctx.attr.module_name,
            dep_flags = pkg_flags,
        ),
    )

    runfiles = ctx.runfiles(files = [out_zip, leonardo_runtime] + dep_zips + toolchain_files)
    return [
        info,
        DefaultInfo(executable = wrapper, files = depset([out_zip]), runfiles = runfiles),
    ]

_common_attrs = {
    "srcs": attr.label_list(allow_files = [".leo"], mandatory = True),
    "deps": attr.label_list(providers = [LeonardoInfo]),
    "_toolchain": attr.label(default = "@leonardo_dist//:toolchain_files"),
    "_no_sandbox": attr.bool(default = False),
}

leonardo_library = rule(
    implementation = _leonardo_library_impl,
    attrs = _common_attrs,
    doc = "Compiles a directory of .leo modules into a reusable Leonardo package (leonardo-c build --lib), depended on by other leonardo_library/leonardo_binary targets via --dep=.",
)

leonardo_binary = rule(
    implementation = _leonardo_binary_impl,
    attrs = dict(_common_attrs, module_name = attr.string(
        mandatory = True,
        doc = "The entry module's dotted path, matching its `module x.y.z` declaration — passed as the second positional arg to the leonardo runtime.",
    ), cluster_enabled = attr.bool(
        default = False,
        doc = "Passes --cluster=enabled to leonardo-c build, force-bundling sdk/cluster/bootstrap.leo into the output package (docs/sdk-runtime.md §17 Phase O) so a plain `leonardo <pkg.zip> <module> --cluster=enabled ...` invocation at run time (no leonardo-c needed) stands up a full cluster node with zero cluster-related code in srcs.",
    )),
    executable = True,
    doc = "Compiles an entry-point Leonardo program and produces a bazel-run-able wrapper invoking the leonardo runtime against the built package plus every dependency's package.",
)

def _leonardo_test_impl(ctx):
    providers = _leonardo_binary_impl(ctx)
    return providers

leonardo_test = rule(
    implementation = _leonardo_test_impl,
    attrs = dict(_common_attrs, module_name = attr.string(
        mandatory = True,
        doc = "Same as leonardo_binary's module_name.",
    )),
    test = True,
    doc = "Same as leonardo_binary, run via `bazel test`. Relies on the test module's own convention (as this repo's tests/sdk_*_test.leo files already do) of exiting non-zero on any assertion failure.",
)
