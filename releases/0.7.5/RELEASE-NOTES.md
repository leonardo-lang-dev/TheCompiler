# Leonardo 0.7.5 "A Deluge"

A patch release, mostly about streams. Its name comes from Leonardo's late
black-chalk drawings of a flood sweeping over a landscape (c. 1517–18).

## New

- **Warning W009: a REST or gRPC callable whose errors all become 500.**
  The bridge can only turn an `Err` into its own HTTP status or gRPC code
  when the compiler can tell which error type the function returns. When
  it can't, every error answers 500. `build`, `run` and `compile` now warn,
  and say which `Err` they could not follow. `--strict` makes it an error.
- **YAML numbers are kept exact.** `core.yaml` keeps a number's text, so
  integers above 2^53 no longer lose digits. `.inf`, `-.inf` and `.nan`
  are read and written. An `Int` field rejects `1.5` or an out-of-range
  value instead of rounding it, and a `Byte` field must be 0 to 255.

## Fixes

- **Inline streams are freed.** A function with an inline `stream` used to
  keep each stream for the life of the process: about 11 KB per call
  (637 MB after 50,000 calls). A stream that stays inside its function is
  now freed once the function returns, its producer finishes and its last
  reader is done. In the same test, memory now stays at 78 MB.
- **A slow reader no longer loses values.** When a fast producer laps a
  slow reader, a value could be freed while the reader was taking it.

## Upgrading

A package built with the 0.7.5 compiler needs the 0.7.5 runtime. Upgrade
the runtime on every node together with your packages.

## Packages

- [Linux x86-64](Linux/)
- [Windows x64](Windows/)

Each folder has the download link, the checksum and its signature, and how
to check and install the package.
Each package now includes the licences of Leonardo and of the third-party
code in its binaries.

Before release, this version passed the full test suites, including
fuzzing and memory checking under valgrind.
