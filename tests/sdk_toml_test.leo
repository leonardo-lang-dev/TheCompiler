module tests.sdk_toml_test

import core.toml
import core.testing
import core.strings

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    String: manifest_src = "[package]\nname = \"com.example.app\"\nversion = \"0.1.0\"\n\n[dependencies]\nsomejson = { git = \"https://github.com/bob/leo-json\", rev = \"v2.1.0\" }\nother = { git = \"https://github.com/carol/leo-thing\", rev = \"a1b2c3d\" }\ns3 = { git = \"https://github.com/carol/packages\", rev = \"main\", path = \"s3\" }\n"
    match core.toml.parse_manifest(manifest_src)
        Err(e: TomlError) => t.assert_true("manifest parse failed: " + e.message, false)
        Ok(m: TomlManifest) =>
            t.assert_eq_string("package name", m.package_name, "com.example.app")
            t.assert_eq_string("package version", m.package_version, "0.1.0")
            t.assert_eq_int("deps count", m.dependencies.len(), 3)
            TomlDependency: d0 = m.dependencies.get(0)
            t.assert_eq_string("dep0 name", d0.name, "somejson")
            t.assert_eq_string("dep0 git", d0.git, "https://github.com/bob/leo-json")
            t.assert_eq_string("dep0 rev", d0.rev, "v2.1.0")
            t.assert_eq_string("dep0 path (unset -> empty)", d0.path, "")
            TomlDependency: d1 = m.dependencies.get(1)
            t.assert_eq_string("dep1 name", d1.name, "other")
            t.assert_eq_string("dep1 rev", d1.rev, "a1b2c3d")
            TomlDependency: d2 = m.dependencies.get(2)
            t.assert_eq_string("dep2 name (monorepo package)", d2.name, "s3")
            t.assert_eq_string("dep2 git", d2.git, "https://github.com/carol/packages")
            t.assert_eq_string("dep2 path", d2.path, "s3")

    TomlLockfile: lock = TomlLockfile(version: 1, packages: [
        TomlLockedPackage(name: "somejson", source: "git+https://github.com/bob/leo-json", rev: "v2.1.0", resolved_commit: "3f9a2c1deadbeef", path: ""),
        TomlLockedPackage(name: "other", source: "git+https://github.com/carol/leo-thing", rev: "a1b2c3d", resolved_commit: "aaaa1111bbbb2222", path: ""),
        TomlLockedPackage(name: "s3", source: "git+https://github.com/carol/packages", rev: "main", resolved_commit: "deadbeefcafe0001", path: "s3")
    ])
    String: written = core.toml.write_lockfile(lock)
    match core.toml.parse_lockfile(written)
        Err(e2: TomlError) => t.assert_true("lockfile round-trip parse failed: " + e2.message, false)
        Ok(lock2: TomlLockfile) =>
            t.assert_eq_int("lock version", lock2.version, 1)
            t.assert_eq_int("lock packages count", lock2.packages.len(), 3)
            TomlLockedPackage: p0 = lock2.packages.get(0)
            t.assert_eq_string("p0 name", p0.name, "somejson")
            t.assert_eq_string("p0 source", p0.source, "git+https://github.com/bob/leo-json")
            t.assert_eq_string("p0 resolved_commit", p0.resolved_commit, "3f9a2c1deadbeef")
            t.assert_eq_string("p0 path (unset -> empty, round-tripped)", p0.path, "")
            TomlLockedPackage: p1 = lock2.packages.get(1)
            t.assert_eq_string("p1 name", p1.name, "other")
            t.assert_eq_string("p1 resolved_commit", p1.resolved_commit, "aaaa1111bbbb2222")
            TomlLockedPackage: p2 = lock2.packages.get(2)
            t.assert_eq_string("p2 name (monorepo package)", p2.name, "s3")
            t.assert_eq_string("p2 resolved_commit", p2.resolved_commit, "deadbeefcafe0001")
            t.assert_eq_string("p2 path round-tripped", p2.path, "s3")

    # A path-less lockfile entry's serialized form has no `path = ...`
    # line at all — existing lockfiles predating this field stay
    # byte-for-byte unchanged; only the one monorepo-style entry gains a
    # line, and exactly one, not one per package.
    t.assert_eq_int("exactly one 'path = \"s3\"' line in the whole file", core.strings.count(written, "path = \"s3\""), 1)

    t.print_summary("core.toml probe")
    return t.failed
