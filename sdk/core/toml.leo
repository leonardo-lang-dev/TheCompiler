# core.toml — minimal TOML-subset parser/writer for Leonardo's OWN
# package-manager files (leonardo.toml manifest, leonardo.lock lockfile).
# NOT a general-purpose TOML library — matches core.yaml/core.xml's own
# documented "subset" scope (their own header comments say the same).
# Supports exactly what those two formats need and nothing else:
#   - `[section]` table headers
#   - `[[section]]` array-of-table headers
#   - `key = "string value"`
#   - `key = 123` (bare integer — only leonardo.lock's `version` uses this)
#   - one level of inline table: `key = { subkey = "val", subkey2 = "val" }`
#     (string values only)
# Explicitly NOT supported (none of these appear in either format, so
# adding them would be speculative complexity): arrays of scalars,
# multi-line strings, nested inline tables, floats/dates/booleans,
# escape sequences inside strings, inline trailing comments (`key = "v"
# # comment` — only whole-line comments, `#` as the first non-blank
# character, are recognized).
module core.toml

import core.strings

# `path` — empty for the common case (the dependency's OWN repo root is
# the package root); non-empty when the git repo is a monorepo of several
# packages, each living in its own subdirectory (e.g. a `path = "s3"`
# entry pointing at `<repo>/s3/leonardo.toml`, sibling to `<repo>/
# postgres/leonardo.toml` in the same clone) — see docs/package-manager.md
# §2's "a git repo with multiple packages" for the exact scenario.
public type TomlDependency(name: String, git: String, rev: String, path: String)
public type TomlManifest(package_name: String, package_version: String, dependencies: Array(TomlDependency))

public type TomlLockedPackage(name: String, source: String, rev: String, resolved_commit: String, path: String)
public type TomlLockfile(version: Int, packages: Array(TomlLockedPackage))

type TomlError(message: String, line: Int)

# ── shared line classification ──────────────────────────────────────────

fn is_blank_or_comment(trimmed: String) -> Bool
    return trimmed == "" or core.strings.starts_with(trimmed, "#")

# `[[name]]` -> Some("name"); anything else -> None.
fn array_table_header(trimmed: String) -> Option(String)
    match core.strings.starts_with(trimmed, "[[") and core.strings.ends_with(trimmed, "]]")
        false => return None
        true =>
            return Some(core.strings.trim(trimmed.substring(2, trimmed.len() - 2)))

# `[name]` -> Some("name") (only when NOT `[[name]]`); anything else -> None.
fn table_header(trimmed: String) -> Option(String)
    match array_table_header(trimmed)
        Some(n: String) => return None
        None =>
            match core.strings.starts_with(trimmed, "[") and core.strings.ends_with(trimmed, "]")
                false => return None
                true => return Some(core.strings.trim(trimmed.substring(1, trimmed.len() - 1)))

# Splits `key = value` on the FIRST `=` — string values can't contain `=`
# themselves in either format (git URLs/revs/names never do), so a naive
# first-split is safe and avoids needing a real tokenizer.
type KeyValue(key: String, value: String)
fn split_key_value(trimmed: String) -> Option(KeyValue)
    match core.strings.index_of(trimmed, "=")
        None => return None
        Some(eq: Int) =>
            String: key = core.strings.trim(trimmed.substring(0, eq))
            String: value = core.strings.trim(trimmed.substring(eq + 1, trimmed.len()))
            return Some(KeyValue(key: key, value: value))

# `"text"` -> `text`. No escape handling (see module header) — anything
# not wrapped in a plain pair of double quotes is returned unmodified,
# which lets `parse_bare_value` below fall through to the integer case.
fn unquote(v: String) -> String
    match v.len() >= 2 and core.strings.starts_with(v, "\"") and core.strings.ends_with(v, "\"")
        false => return v
        true => return v.substring(1, v.len() - 1)

# One level of `{ subkey = "val", subkey2 = "val2" }` -> the parsed pairs,
# in the order written. Splitting on `,` is naive (see module header) but
# safe here: none of our inline-table values (git URLs, refs) contain a
# literal comma in practice, and this module only ever needs to read back
# exactly what its own writer produced or a hand-written leonardo.toml
# dependency entry, both well within that assumption.
fn parse_inline_table(v: String) -> Array(KeyValue)
    Array(KeyValue): out = []
    match core.strings.starts_with(v, "{") and core.strings.ends_with(v, "}")
        false => return out
        true =>
            String: inner = core.strings.trim(v.substring(1, v.len() - 1))
            match inner == ""
                true => return out
                false =>
                    Array(String): parts = core.strings.split(inner, ",")
                    Int: i = 0
                    Int: n = parts.len()
                    loop
                        match i >= n
                            true => break
                            false => ()
                        String: part = core.strings.trim(parts.get(i))
                        match split_key_value(part)
                            Some(kv: KeyValue) => out.append(KeyValue(key: kv.key, value: unquote(kv.value)))
                            None => ()
                        i = i + 1
                    return out

fn inline_table_get(pairs: Array(KeyValue), key: String) -> String
    Int: i = 0
    Int: n = pairs.len()
    loop
        match i >= n
            true => break
            false => ()
        KeyValue: kv = pairs.get(i)
        match kv.key == key
            true => return kv.value
            false => ()
        i = i + 1
    return ""

# ── manifest (leonardo.toml) ────────────────────────────────────────────

public fn parse_manifest(text: String) -> Result(TomlManifest)
    String: name = ""
    String: version = ""
    Array(TomlDependency): deps = []
    String: section = ""

    Array(String): raw_lines = core.strings.lines(text)
    Int: line_no = 0
    Int: n = raw_lines.len()
    loop
        match line_no >= n
            true => break
            false => ()
        String: trimmed = core.strings.trim(raw_lines.get(line_no))
        match is_blank_or_comment(trimmed)
            true => ()
            false =>
                match table_header(trimmed)
                    Some(h: String) =>
                        section = h
                    None =>
                        match split_key_value(trimmed)
                            None => return Err(TomlError(message: "malformed line (expected 'key = value' or a '[section]' header): " + trimmed, line: line_no + 1))
                            Some(kv: KeyValue) =>
                                match section
                                    "package" =>
                                        match kv.key
                                            "name" =>
                                                name = unquote(kv.value)
                                            "version" =>
                                                version = unquote(kv.value)
                                            _ => ()
                                    "dependencies" =>
                                        Array(KeyValue): pairs = parse_inline_table(kv.value)
                                        deps.append(TomlDependency(name: kv.key, git: inline_table_get(pairs, "git"), rev: inline_table_get(pairs, "rev"), path: inline_table_get(pairs, "path")))
                                    _ => ()
        line_no = line_no + 1

    match name == ""
        true => return Err(TomlError(message: "missing [package] name", line: 0))
        false => return Ok(TomlManifest(package_name: name, package_version: version, dependencies: deps))

# ── lockfile (leonardo.lock) ────────────────────────────────────────────

public fn parse_lockfile(text: String) -> Result(TomlLockfile)
    Int: version = 0
    Array(TomlLockedPackage): packages = []
    Bool: have_current = false
    String: cur_name = ""
    String: cur_source = ""
    String: cur_rev = ""
    String: cur_commit = ""
    String: cur_path = ""

    Array(String): raw_lines = core.strings.lines(text)
    Int: line_no = 0
    Int: n = raw_lines.len()
    loop
        match line_no >= n
            true => break
            false => ()
        String: trimmed = core.strings.trim(raw_lines.get(line_no))
        match is_blank_or_comment(trimmed)
            true => ()
            false =>
                match array_table_header(trimmed)
                    Some(h: String) =>
                        match have_current
                            true => packages.append(TomlLockedPackage(name: cur_name, source: cur_source, rev: cur_rev, resolved_commit: cur_commit, path: cur_path))
                            false => ()
                        cur_name = ""
                        cur_source = ""
                        cur_rev = ""
                        cur_commit = ""
                        cur_path = ""
                        have_current = true
                    None =>
                        match split_key_value(trimmed)
                            None => return Err(TomlError(message: "malformed line: " + trimmed, line: line_no + 1))
                            Some(kv: KeyValue) =>
                                match have_current
                                    false =>
                                        match kv.key == "version"
                                            true =>
                                                match kv.value as Int
                                                    Ok(v: Int) =>
                                                        version = v
                                                    Err(bad: String) => return Err(TomlError(message: "'version' is not an integer: " + kv.value, line: line_no + 1))
                                            false => ()
                                    true =>
                                        match kv.key
                                            "name" =>
                                                cur_name = unquote(kv.value)
                                            "source" =>
                                                cur_source = unquote(kv.value)
                                            "rev" =>
                                                cur_rev = unquote(kv.value)
                                            "resolved_commit" =>
                                                cur_commit = unquote(kv.value)
                                            "path" =>
                                                cur_path = unquote(kv.value)
                                            _ => ()
        line_no = line_no + 1

    match have_current
        true => packages.append(TomlLockedPackage(name: cur_name, source: cur_source, rev: cur_rev, resolved_commit: cur_commit, path: cur_path))
        false => ()

    return Ok(TomlLockfile(version: version, packages: packages))

# Serializes back to the exact textual shape `parse_lockfile` above reads
# — round-trip safe (parse(write(lock)) == lock for any Lockfile this
# module can represent). Deliberately matches the header/format
# `pkgmgr.rs`'s own `save_lockfile` generated-by comment (kept in sync
# for cross-check, even though only this Leonardo-side writer runs in
# production — see that function's own doc comment).
public fn write_lockfile(lock: TomlLockfile) -> String
    String: out = "# This file is @generated by `leonardo pkgmgr/leonardo-fetch.zip tools.pkgmgr.cli`.\n"
    out = out + "# Do not edit by hand — re-run it (or with --update, via\n"
    out = out + "# LEONARDO_FETCH_UPDATE=true) instead. Commit it to version control so every\n"
    out = out + "# build resolves the exact same dependency commits.\n\n"
    out = out + "version = " + (lock.version as String) + "\n"

    Int: i = 0
    Int: n = lock.packages.len()
    loop
        match i >= n
            true => break
            false => ()
        TomlLockedPackage: p = lock.packages.get(i)
        out = out + "\n[[package]]\n"
        out = out + "name = \"" + p.name + "\"\n"
        out = out + "source = \"" + p.source + "\"\n"
        out = out + "rev = \"" + p.rev + "\"\n"
        out = out + "resolved_commit = \"" + p.resolved_commit + "\"\n"
        match p.path == ""
            true => ()
            false =>
                out = out + "path = \"" + p.path + "\"\n"
        i = i + 1
    return out
