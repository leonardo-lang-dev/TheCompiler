# tools.pkgmgr.cli — the package manager itself, a real Leonardo program
# with an ordinary `public fn run() -> Int` entry point. Prebuilt once
# (`runtime/Makefile`'s `pkgmgr/leonardo-fetch.zip` target — `--lib`, `sdk-lib/
# sdk.zip` as a build-order prerequisite so `core.toml`/`os.process`/etc.
# are treated as externally provided rather than re-bundled), so running
# it is a single, direct `leonardo` command — no wrapper script, no
# recompiling from source on every invocation, nothing in
# compiler/src/main.rs that knows "fetch" is a concept:
#
#   leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli
#
# (relative to wherever `sdk.zip`/`default-driver/`/`pkgmgr/` live next to
# the `leonardo` binary — the repo's own `runtime/` in a dev checkout, the
# install root in a real distribution; see docs/package-manager.md).
# Config travels via env vars (`LEONARDO_FETCH_UPDATE` for `--update`,
# `LEONARDO_FETCH_LEONARDOC_BIN` to override the `leonardo-c` this module
# shells back into for compiling each resolved package — defaults to
# plain `"leonardo-c"` on `$PATH` if unset) because a package run this way
# has no argv of its own to receive flags through — same reason
# `sdk/cluster/admin_cli.leo`/`sdk/tools/deploy/cli.leo` use env vars too.
#
# Resolves `leonardo.toml` (must be in the current directory — same
# convention `cargo`/`npm` use, no `--manifest-path` escape hatch in v1)
# into `leonardo.lock`: for every dependency, resolve its `rev` to an exact
# commit via `git`, fetch it into the local package cache
# ($LEONARDO_PKG_CACHE, or $HOME/.leonardo/pkg-cache) if not already there,
# walk into ITS OWN leonardo.toml (if it has one) to resolve transitive
# dependencies the same way, then compile every resolved package (in
# dependency order — a package that itself depends on another locked
# package needs that package's compiled zip already built) as an ordinary
# `kind: "lib"` package. Direct git URLs, commit pinning only (no
# signing), no version solver — a name resolving to two different commits
# across the graph is a hard error the developer must resolve manually by
# pinning both sides to the same rev.
#
# git and `leonardo-c build --lib` are invoked as real subprocesses via
# os.process — this module IS the fetch orchestration (see docs/status.md
# for the history: a Rust `leonardo-c fetch` subcommand, then a
# shell-launched-but-still-recompiled-per-run module, now this — each move
# removing one more layer that wasn't actually needed). Compiling each
# locked package recursively invokes `leonardo-c build --lib --no-pkgmgr
# ...` — `--no-pkgmgr` is essential: a locked package's cached source sits
# right next to ITS OWN checked-out leonardo.toml, and without that flag
# the recursive build would try to re-resolve package-manager dependencies
# for a package that doesn't have a leonardo.lock of its own sitting in
# the cache (only the top-level project has one, covering the whole
# flattened graph) — see main.rs's BuildOptions.no_pkgmgr doc comment.
#
# Excluded from sdk-lib/sdk.zip (see runtime/Makefile's SDK_LEO_SRCS) —
# same reason admin_cli.leo/deploy/cli.leo are (those two are still
# recompiled per-invocation, unlike this one): a one-shot entry-point
# module needs its own separate output, never bundled alongside the
# library modules other packages import.
module tools.pkgmgr.cli

import io.console
import os.process
import os.fs
import os.time
import core.toml
import core.strings
import core.bytes
import crypto.hashing
import crypto.encoding

type PkgError(message: String)

static Int: seq_counter = 0
fn next_seq() -> Int
    seq_counter = seq_counter + 1
    return seq_counter

# ── env / config ─────────────────────────────────────────────────────────

fn env_or(name: String, fallback: String) -> String
    return os.process.env(name) otherwise fallback

fn is_update() -> Bool
    return env_or("LEONARDO_FETCH_UPDATE", "false") == "true"

fn leonardoc_bin() -> String
    return env_or("LEONARDO_FETCH_LEONARDOC_BIN", "leonardo-c")

fn cache_root() -> Result(String)
    match os.process.env("LEONARDO_PKG_CACHE")
        Some(dir: String) =>
            match dir == ""
                true => ()
                false => return Ok(dir)
        None => ()
    match os.process.env("HOME")
        Some(home: String) =>
            return Ok(home + "/.leonardo/pkg-cache")
        None =>
            return Err(PkgError(message: "cannot locate the package cache: $HOME is not set (and $LEONARDO_PKG_CACHE isn't either)"))

fn package_source_dir(root: String, source_key: String, commit: String) -> String
    return root + "/git/" + source_key + "/" + commit

# `path` — see TomlDependency's own doc comment: empty for the common
# case, or a subdirectory name when the git repo is a monorepo of
# several packages sharing one clone (docs/package-manager.md §2). The
# CLONE is always shared (`package_source_dir` above, unkeyed by path —
# one `git clone` per repo+commit regardless of how many packages inside
# it get used), but a package's actual leonardo.toml/.leo files live
# under this joined path within that clone.
fn package_root_dir(src_dir: String, path: String) -> String
    match path == ""
        true => return src_dir
        false => return src_dir + "/" + path

# The compiled `.lib.zip` output, in contrast, MUST be keyed by path too:
# two sibling packages sharing one repo+commit (e.g. `postgres`/`s3` both
# resolving to the same monorepo clone) would otherwise collide on the
# exact same `<commit>.lib.zip` filename — the second one compiled would
# silently overwrite the first's output, and the "already compiled, skip"
# cache check (`run()`'s own `os.fs.exists(lib_zip)`) would then see the
# WRONG package's zip and treat it as this package's own cached build.
# Path-less deps keep the exact pre-existing filename (`<commit>.lib.zip`,
# no `path` segment) — this is what makes every already-cached, pre-path-
# support package cache entry stay valid with no re-compile forced.
fn package_lib_zip_path(root: String, source_key: String, commit: String, path: String) -> String
    match path == ""
        true => return root + "/git/" + source_key + "/" + commit + ".lib.zip"
        false => return root + "/git/" + source_key + "/" + commit + "--" + sanitize_path_for_filename(path) + ".lib.zip"

fn sanitize_path_for_filename(path: String) -> String
    return core.strings.join(core.strings.split(path, "/"), "_")

# ── git source-URL normalization (cache directory key) ──────────────────

fn strip_trailing_slashes(s: String) -> String
    String: r = s
    loop
        match r.len() > 0 and core.strings.ends_with(r, "/")
            true =>
                r = r.substring(0, r.len() - 1)
            false =>
                break
    return r

fn strip_dot_git(s: String) -> String
    String: r = s
    match core.strings.ends_with(r, ".git")
        true =>
            r = r.substring(0, r.len() - 4)
        false => ()
    return strip_trailing_slashes(r)

# No `realpath`/canonicalize FFI primitive exists in os.fs today, so unlike
# the original Rust implementation this does not canonicalize local paths
# before hashing — two different relative spellings of the same local
# directory would (deliberately, v1 simplification) get two different
# cache entries. Every real caller (a fetched dependency's own git URL) is
# an absolute path or a real git remote, so this only matters for
# hand-written local-path dependencies during development.
fn hash_local_path(path: String) -> String
    Array(Byte): digest = crypto.hashing.sha256(core.bytes.from_string(path))
    String: hex = crypto.encoding.to_hex(digest)
    return "local/" + hex.substring(0, 20)

public fn normalize_git_source(url: String) -> String
    String: trimmed = core.strings.trim(url)
    match core.strings.starts_with(trimmed, "file://")
        true =>
            return hash_local_path(trimmed.substring(7, trimmed.len()))
        false => ()
    match core.strings.contains(trimmed, "://")
        false =>
            match core.strings.index_of(trimmed, "@")
                Some(at: Int) =>
                    match core.strings.index_of_from(trimmed, ":", at)
                        Some(colon: Int) =>
                            String: host = trimmed.substring(at + 1, colon)
                            String: host_and_path = trimmed.substring(colon + 1, trimmed.len())
                            return host + "/" + strip_dot_git(host_and_path)
                        None =>
                            return hash_local_path(trimmed)
                None =>
                    return hash_local_path(trimmed)
        true =>
            String: after_scheme = trimmed
            match core.strings.index_of(trimmed, "://")
                Some(scheme_at: Int) =>
                    after_scheme = trimmed.substring(scheme_at + 3, trimmed.len())
                None => ()
            String: after_userinfo = after_scheme
            match core.strings.index_of(after_scheme, "@")
                Some(user_at: Int) =>
                    after_userinfo = after_scheme.substring(user_at + 1, after_scheme.len())
                None => ()
            return strip_dot_git(after_userinfo)
    return hash_local_path(trimmed)

fn strip_git_prefix(source: String) -> String
    match core.strings.starts_with(source, "git+")
        true => return source.substring(4, source.len())
        false => return source

# ── filesystem helpers (no recursive mkdir/rmdir/walk primitive in os.fs) ─

fn mkdir_p(path: String) -> Bool
    match os.fs.is_dir(path)
        true => return true
        false => ()
    Array(String): parts = core.strings.split(path, "/")
    String: acc = ""
    Int: i = 0
    Int: n = parts.len()
    Bool: ok = true
    loop
        match i >= n
            true => break
            false => ()
        String: seg = parts.get(i)
        match seg == ""
            true =>
                match i == 0
                    true =>
                        acc = "/"
                    false => ()
            false =>
                match acc == "" or acc == "/"
                    true =>
                        acc = acc + seg
                    false =>
                        acc = acc + "/" + seg
                match os.fs.is_dir(acc)
                    true => ()
                    false =>
                        match os.fs.mkdir(acc)
                            true => ()
                            false =>
                                ok = false
        i = i + 1
    return ok

fn remove_dir_all(path: String) -> Bool
    match os.fs.is_dir(path)
        false =>
            match os.fs.exists(path)
                true => return os.fs.delete(path)
                false => return true
        true =>
            Array(String): entries = os.fs.list_dir(path)
            Int: i = 0
            Int: n = entries.len()
            Bool: ok = true
            loop
                match i >= n
                    true => break
                    false => ()
                String: child = path + "/" + entries.get(i)
                match remove_dir_all(child)
                    true => ()
                    false =>
                        ok = false
                i = i + 1
            match os.fs.delete(path)
                true => ()
                false =>
                    ok = false
            return ok

# Every `.leo` file under `dir`, recursively — skips `.git`. Deliberately
# simple (every file under the package root, not an import-graph walk) —
# correctness over precision for a v1 package manager, mirrors the
# original Rust implementation's own tradeoff.
fn list_leo_files_recursive(dir: String) -> Array(String)
    Array(String): out = []
    Array(String): entries = os.fs.list_dir(dir)
    Int: i = 0
    Int: n = entries.len()
    loop
        match i >= n
            true => break
            false => ()
        String: name = entries.get(i)
        String: full = dir + "/" + name
        match os.fs.is_dir(full)
            true =>
                match name == ".git"
                    true => ()
                    false =>
                        out = out.concat(list_leo_files_recursive(full))
            false =>
                match core.strings.ends_with(full, ".leo")
                    true => out.append(full)
                    false => ()
        i = i + 1
    return out

fn read_file_bytes(path: String) -> Array(Byte)
    match os.fs.open_read(path)
        Ok(f: File) =>
            Array(Byte): data = f.read_all()
            f.close()
            return data
        Err(e: IOError) =>
            return []

fn write_file_string(path: String, text: String) -> Bool
    match os.fs.open_write(path)
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(text))
            f.close()
            return true
        Err(e: IOError) =>
            return false

# ── git subprocess wrappers ──────────────────────────────────────────────

type GitResult(ok: Bool, output: String)

fn run_git(args: Array(String)) -> GitResult
    ProcessBuilder: p = os.process.command("git")
    Int: i = 0
    Int: n = args.len()
    loop
        match i >= n
            true => break
            false => ()
        p.arg(args.get(i))
        i = i + 1
    match p.run(0)
        Ok(r: ProcessResult) =>
            return GitResult(ok: r.exit_code == 0, output: r.output)
        Err(e: ProcessError) =>
            return GitResult(ok: false, output: e.message)

fn is_full_sha(rev: String) -> Bool
    match rev.len() == 40
        false => return false
        true => ()
    Int: i = 0
    Bool: ok = true
    loop
        match i >= 40
            true => break
            false => ()
        match crypto.encoding.hex_value(rev.byte_at(i)) < 0
            true =>
                ok = false
            false => ()
        i = i + 1
    return ok

# Fast-path commit resolution with no full clone: a full 40-hex-char SHA is
# used as-is; anything else is tried against `git ls-remote` (handles
# tags/branches without a clone), preferring a peeled `^{}` tag over the
# tag object itself. If `rev` is neither, this returns `rev` unresolved —
# the real `git checkout` inside `resolve_and_cache_source` is what
# actually resolves those (a short/abbreviated commit prefix, most
# commonly), at the cost of a full clone to do it.
fn resolve_rev_to_commit(url: String, rev: String) -> String
    match is_full_sha(rev)
        true => return core.strings.to_lower(rev)
        false => ()
    GitResult: r = run_git(["ls-remote", url, rev])
    match r.ok
        false => return rev
        true => ()
    Array(String): lines = core.strings.lines(r.output)
    String: plain = ""
    Int: i = 0
    Int: n = lines.len()
    loop
        match i >= n
            true => break
            false => ()
        Array(String): parts = core.strings.split_whitespace(lines.get(i))
        match parts.len() >= 2
            true =>
                String: sha = parts.get(0)
                String: refname = parts.get(1)
                match core.strings.ends_with(refname, "^{}")
                    true => return sha
                    false =>
                        match plain == ""
                            true =>
                                plain = sha
                            false => ()
            false => ()
        i = i + 1
    match plain == ""
        true => return rev
        false => return plain

fn find_locked_commit(lock: TomlLockfile, name: String, source: String, rev: String) -> Option(String)
    Int: i = 0
    Int: n = lock.packages.len()
    loop
        match i >= n
            true => break
            false => ()
        TomlLockedPackage: p = lock.packages.get(i)
        match p.name == name and p.source == source and p.rev == rev
            true => return Some(p.resolved_commit)
            false => ()
        i = i + 1
    return None

type ResolveResult(ok: Bool, commit: String, error: String)

# Resolves `rev` to an exact commit and guarantees it's present in the
# cache (a cache hit is a no-op; a miss clones+checks-out into a temp dir
# then atomically renames into place). Reuses `existing_lock`'s already-
# resolved commit for this exact `(name, git, rev)` triple when present
# and not `--update` — avoids re-resolving (and thereby silently
# un-pinning) a floating branch/tag on every ordinary re-run.
fn resolve_and_cache_source(root: String, url: String, rev: String, existing_lock: TomlLockfile, have_existing: Bool, name: String) -> ResolveResult
    String: source = "git+" + url
    String: commit = ""
    match have_existing
        true =>
            match find_locked_commit(existing_lock, name, source, rev)
                Some(c: String) =>
                    commit = c
                None =>
                    commit = resolve_rev_to_commit(url, rev)
        false =>
            commit = resolve_rev_to_commit(url, rev)

    String: source_key = normalize_git_source(url)
    String: src_dir = package_source_dir(root, source_key, commit)
    match os.fs.is_dir(src_dir)
        true => return ResolveResult(ok: true, commit: commit, error: "")
        false => ()

    match mkdir_p(root + "/tmp")
        true => ()
        false => return ResolveResult(ok: false, commit: "", error: "cannot create tmp dir under package cache")
    String: tmp_dir = root + "/tmp/fetch-" + (os.process.pid() as String) + "-" + (os.time.now_millis() as String) + "-" + (next_seq() as String)

    GitResult: clone_r = run_git(["clone", "--quiet", url, tmp_dir])
    match clone_r.ok
        false => return ResolveResult(ok: false, commit: "", error: "git clone failed: " + clone_r.output)
        true => ()

    GitResult: checkout_r = run_git(["-C", tmp_dir, "checkout", "--quiet", rev])
    match checkout_r.ok
        false =>
            remove_dir_all(tmp_dir)
            return ResolveResult(ok: false, commit: "", error: "git checkout failed: " + checkout_r.output)
        true => ()

    GitResult: revparse_r = run_git(["-C", tmp_dir, "rev-parse", "HEAD"])
    match revparse_r.ok
        false =>
            remove_dir_all(tmp_dir)
            return ResolveResult(ok: false, commit: "", error: "git rev-parse failed: " + revparse_r.output)
        true => ()
    String: resolved_commit = core.strings.trim(revparse_r.output)

    String: final_dir = package_source_dir(root, source_key, resolved_commit)
    match os.fs.is_dir(final_dir)
        true =>
            remove_dir_all(tmp_dir)
        false =>
            mkdir_p(root + "/git/" + source_key)
            match os.fs.rename(tmp_dir, final_dir)
                true => ()
                false => return ResolveResult(ok: false, commit: "", error: "cannot move fetched source into cache")
    return ResolveResult(ok: true, commit: resolved_commit, error: "")

# ── small array helpers ──────────────────────────────────────────────────

fn find_str_index(arr: Array(String), v: String) -> Int
    Int: i = 0
    Int: n = arr.len()
    loop
        match i >= n
            true => break
            false => ()
        match arr.get(i) == v
            true => return i
            false => ()
        i = i + 1
    return 0 - 1

fn has_edge(edge_parent: Array(String), edge_child: Array(String), p: String, c: String) -> Bool
    Int: i = 0
    Int: n = edge_parent.len()
    loop
        match i >= n
            true => break
            false => ()
        match edge_parent.get(i) == p and edge_child.get(i) == c
            true => return true
            false => ()
        i = i + 1
    return false

# ── topological compile order (Kahn's algorithm over parallel arrays) ────
# `edge_parent[i]` depends on `edge_child[i]` — a package must be compiled
# after everything it depends on. Deterministic (always picks the
# smallest-index ready package), unlike ordering being merely "a valid
# topological order" — makes output reproducible across runs.
public fn topo_order(names: Array(String), edge_parent: Array(String), edge_child: Array(String)) -> Result(Array(String))
    Int: n = names.len()
    Array(Int): indegree = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: cnt = 0
        Int: j = 0
        Int: en = edge_parent.len()
        loop
            match j >= en
                true => break
                false => ()
            match edge_parent.get(j) == names.get(i)
                true =>
                    cnt = cnt + 1
                false => ()
            j = j + 1
        indegree.append(cnt)
        i = i + 1

    Array(String): order = []
    Array(Bool): done = []
    Int: k = 0
    loop
        match k >= n
            true => break
            false => ()
        done.append(false)
        k = k + 1

    loop
        Int: pick = 0 - 1
        Int: m = 0
        loop
            match m >= n
                true => break
                false => ()
            match done.get(m) == false and indegree.get(m) == 0
                true =>
                    pick = m
                    break
                false => ()
            m = m + 1
        match pick < 0
            true => break
            false => ()
        done.set(pick, true)
        order.append(names.get(pick))
        String: picked_name = names.get(pick)
        Int: e = 0
        Int: en2 = edge_parent.len()
        loop
            match e >= en2
                true => break
                false => ()
            match edge_child.get(e) == picked_name
                true =>
                    Int: cand_idx = find_str_index(names, edge_parent.get(e))
                    match cand_idx >= 0
                        true => indegree.set(cand_idx, indegree.get(cand_idx) - 1)
                        false => ()
                false => ()
            e = e + 1

    match order.len() == n
        true => return Ok(order)
        false =>
            Array(String): remaining = []
            Int: r = 0
            loop
                match r >= n
                    true => break
                    false => ()
                match done.get(r) == false
                    true => remaining.append(names.get(r))
                    false => ()
                r = r + 1
            return Err("dependency cycle among package-manager packages: " + core.strings.join(remaining, " -> "))

# ── compiling one locked package (recursive `leonardo-c build --lib`) ────

fn compile_package(root: String, name: String, idx: Int, res_name: Array(String), res_source: Array(String), res_commit: Array(String), res_path: Array(String), edge_parent: Array(String), edge_child: Array(String), lib_zip: String) -> Bool
    String: source_key = normalize_git_source(strip_git_prefix(res_source.get(idx)))
    String: src_dir = package_root_dir(package_source_dir(root, source_key, res_commit.get(idx)), res_path.get(idx))
    Array(String): files = list_leo_files_recursive(src_dir)
    match files.len() == 0
        true =>
            io.console.eprintln("Error: '" + name + "' has no .leo files under " + src_dir)
            return false
        false => ()

    # Only DIRECT dependencies (real edges — this package's own
    # leonardo.toml, resolved earlier) contribute source+zip here.
    # Earlier drafts of this function (and the original Rust
    # implementation it replaced) over-included every OTHER resolved
    # package's source unconditionally, reasoning that extra unused
    # source is harmless — that reasoning was never actually validated
    # end-to-end and is wrong: with no --dep= zip covering an unrelated
    # sibling package's source, `leonardo-c build --lib` treats it as
    # this package's OWN modules to compile and bundle, so two unrelated
    # top-level dependencies (e.g. db_postgres and s3, neither importing
    # the other) each end up shipping a redundant copy of the other's
    # modules inside their own lib zip — an app depending on both then
    # fails with "module provided by two different --dep zips". A
    # package only ever references what it explicitly imports, which is
    # exactly what `edge_parent`/`edge_child` already records — no reason
    # to hand over source the package doesn't need.
    Array(String): dep_zips = []
    Int: i = 0
    Int: n = res_name.len()
    loop
        match i >= n
            true => break
            false => ()
        String: other_name = res_name.get(i)
        match has_edge(edge_parent, edge_child, name, other_name)
            true =>
                String: other_key = normalize_git_source(strip_git_prefix(res_source.get(i)))
                String: other_dir = package_root_dir(package_source_dir(root, other_key, res_commit.get(i)), res_path.get(i))
                files = files.concat(list_leo_files_recursive(other_dir))
                String: other_zip = package_lib_zip_path(root, other_key, res_commit.get(i), res_path.get(i))
                match os.fs.exists(other_zip)
                    true =>
                        dep_zips.append(other_zip)
                    false =>
                        io.console.eprintln("Error: '" + name + "' depends on '" + other_name + "', which hasn't been compiled yet (compile-order bug)")
                        return false
            false => ()
        i = i + 1

    ProcessBuilder: p = os.process.command(leonardoc_bin())
    p.arg("build")
    p.arg("--lib")
    p.arg("--no-pkgmgr")
    Int: fi = 0
    Int: files_n = files.len()
    loop
        match fi >= files_n
            true => break
            false => ()
        p.arg(files.get(fi))
        fi = fi + 1
    p.arg("-o")
    p.arg(lib_zip)
    Int: zi = 0
    Int: zn = dep_zips.len()
    loop
        match zi >= zn
            true => break
            false => ()
        p.arg("--dep=" + dep_zips.get(zi))
        zi = zi + 1

    match p.run(0)
        Ok(r: ProcessResult) =>
            match r.exit_code == 0
                true => return os.fs.exists(lib_zip)
                false =>
                    io.console.eprintln(r.output)
                    return false
        Err(e: ProcessError) =>
            io.console.eprintln("Error: cannot launch '" + leonardoc_bin() + "': " + e.message)
            return false

fn build_locked_packages(names: Array(String), sources: Array(String), revs: Array(String), commits: Array(String), paths: Array(String)) -> Array(TomlLockedPackage)
    Array(TomlLockedPackage): out = []
    Int: i = 0
    Int: n = names.len()
    loop
        match i >= n
            true => break
            false => ()
        out.append(TomlLockedPackage(name: names.get(i), source: sources.get(i), rev: revs.get(i), resolved_commit: commits.get(i), path: paths.get(i)))
        i = i + 1
    return out

# ── entry point ───────────────────────────────────────────────────────────

public fn run() -> Int
    match os.fs.exists("leonardo.toml")
        false =>
            io.console.eprintln("Error: no leonardo.toml found in the current directory")
            return 1
        true => ()

    TomlManifest: manifest = TomlManifest(package_name: "", package_version: "", dependencies: [])
    match core.toml.parse_manifest(core.bytes.to_string(read_file_bytes("leonardo.toml")))
        Err(e: TomlError) =>
            io.console.eprintln("Error: " + e.message)
            return 1
        Ok(m: TomlManifest) =>
            manifest = m

    match manifest.dependencies.len() == 0
        true =>
            io.console.println("leonardo.toml declares no dependencies — nothing to fetch.")
            return 0
        false => ()

    String: root = ""
    match cache_root()
        Err(e: PkgError) =>
            io.console.eprintln("Error: " + e.message)
            return 1
        Ok(r: String) =>
            root = r

    match mkdir_p(root)
        true => ()
        false =>
            io.console.eprintln("Error: cannot create package cache at '" + root + "'")
            return 1

    Bool: update = is_update()
    TomlLockfile: existing_lock = TomlLockfile(version: 1, packages: [])
    Bool: have_existing = false
    match update == false and os.fs.exists("leonardo.lock")
        true =>
            match core.toml.parse_lockfile(core.bytes.to_string(read_file_bytes("leonardo.lock")))
                Ok(l: TomlLockfile) =>
                    existing_lock = l
                    have_existing = true
                Err(e2: TomlError) => ()
        false => ()

    Array(String): q_name = []
    Array(String): q_git = []
    Array(String): q_rev = []
    Array(String): q_path = []
    Array(String): q_parent = []
    Int: di = 0
    Int: dn = manifest.dependencies.len()
    loop
        match di >= dn
            true => break
            false => ()
        TomlDependency: d = manifest.dependencies.get(di)
        q_name.append(d.name)
        q_git.append(d.git)
        q_rev.append(d.rev)
        q_path.append(d.path)
        q_parent.append("")
        di = di + 1

    Array(String): res_name = []
    Array(String): res_source = []
    Array(String): res_rev = []
    Array(String): res_commit = []
    Array(String): res_path = []
    Array(String): edge_parent = []
    Array(String): edge_child = []

    Int: qi = 0
    loop
        match qi >= q_name.len()
            true => break
            false => ()
        String: name = q_name.get(qi)
        String: git = q_git.get(qi)
        String: rev = q_rev.get(qi)
        String: path = q_path.get(qi)
        String: parent = q_parent.get(qi)
        qi = qi + 1

        match parent == ""
            true => ()
            false =>
                match has_edge(edge_parent, edge_child, parent, name)
                    true => ()
                    false =>
                        edge_parent.append(parent)
                        edge_child.append(name)

        ResolveResult: rr = resolve_and_cache_source(root, git, rev, existing_lock, have_existing, name)
        match rr.ok
            false =>
                io.console.eprintln("Error: resolving '" + name + "' (" + git + "): " + rr.error)
                return 1
            true => ()

        Int: existing_idx = find_str_index(res_name, name)
        match existing_idx >= 0
            true =>
                match res_commit.get(existing_idx) == rr.commit
                    true => ()
                    false =>
                        io.console.eprintln("Error: dependency name conflict — '" + name + "' resolves to two different commits:")
                        io.console.eprintln("  " + res_commit.get(existing_idx) + " (already resolved)")
                        String: via = ""
                        match parent == ""
                            true => ()
                            false =>
                                via = ", a dependency of '" + parent + "'"
                        io.console.eprintln("  " + rr.commit + " (via " + git + via + ")")
                        io.console.eprintln("")
                        io.console.eprintln("  Leonardo's package manager has no version solver (see docs/roadmap.md) — pin '" + name + "' explicitly to the same rev in every manifest that depends on it.")
                        return 1
            false =>
                res_name.append(name)
                res_source.append("git+" + git)
                res_rev.append(rev)
                res_commit.append(rr.commit)
                res_path.append(path)

                String: source_key = normalize_git_source(git)
                String: src_dir = package_source_dir(root, source_key, rr.commit)
                String: pkg_root = package_root_dir(src_dir, path)
                String: nested_path = pkg_root + "/leonardo.toml"
                match os.fs.exists(nested_path)
                    true =>
                        match core.toml.parse_manifest(core.bytes.to_string(read_file_bytes(nested_path)))
                            Ok(nested: TomlManifest) =>
                                Int: ndi = 0
                                Int: ndn = nested.dependencies.len()
                                loop
                                    match ndi >= ndn
                                        true => break
                                        false => ()
                                    TomlDependency: nd = nested.dependencies.get(ndi)
                                    q_name.append(nd.name)
                                    q_git.append(nd.git)
                                    q_rev.append(nd.rev)
                                    q_path.append(nd.path)
                                    q_parent.append(name)
                                    ndi = ndi + 1
                            Err(e3: TomlError) =>
                                io.console.eprintln("Error: '" + name + "' has an invalid leonardo.toml: " + e3.message)
                                return 1
                    false => ()

    io.console.eprintln("Resolved " + (res_name.len() as String) + " package(s):")
    Int: ri = 0
    Int: rn = res_name.len()
    loop
        match ri >= rn
            true => break
            false => ()
        String: commit_full = res_commit.get(ri)
        String: short = commit_full
        match short.len() > 12
            true =>
                short = short.substring(0, 12)
            false => ()
        io.console.eprintln("  " + res_name.get(ri) + "  " + res_source.get(ri) + " @ " + short)
        ri = ri + 1
    io.console.eprintln("")

    Array(String): order = []
    match topo_order(res_name, edge_parent, edge_child)
        Ok(o: Array(String)) =>
            order = o
        Err(msg: String) =>
            io.console.eprintln("Error: " + msg)
            return 1

    Int: oi = 0
    Int: on = order.len()
    loop
        match oi >= on
            true => break
            false => ()
        String: name = order.get(oi)
        Int: idx = find_str_index(res_name, name)
        String: source_key2 = normalize_git_source(strip_git_prefix(res_source.get(idx)))
        String: lib_zip = package_lib_zip_path(root, source_key2, res_commit.get(idx), res_path.get(idx))
        match os.fs.exists(lib_zip)
            true =>
                io.console.eprintln("(cached)  " + name + " — already compiled")
            false =>
                io.console.eprintln("Compiling " + name + "...")
                match compile_package(root, name, idx, res_name, res_source, res_commit, res_path, edge_parent, edge_child, lib_zip)
                    true => ()
                    false =>
                        io.console.eprintln("Error: compiling '" + name + "' failed")
                        return 1
        oi = oi + 1

    TomlLockfile: lock = TomlLockfile(version: 1, packages: build_locked_packages(res_name, res_source, res_rev, res_commit, res_path))
    match write_file_string("leonardo.lock", core.toml.write_lockfile(lock))
        true => ()
        false =>
            io.console.eprintln("Error: cannot write leonardo.lock")
            return 1

    io.console.eprintln("Wrote leonardo.lock")
    return 0
