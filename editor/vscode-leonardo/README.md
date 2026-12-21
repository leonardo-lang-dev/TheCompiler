# Leonardo for VS Code

Syntax highlighting, live compiler-backed diagnostics, go-to-definition/
hover, static/SDK-aware completion, and debugging for the Leonardo
programming language (https://github.com/leonardo-lang-dev/TheCompiler).

## Features

- **Syntax highlighting** — TextMate grammar generated from the compiler's
  own keyword table (`compiler/src/lexer.rs`), so it never drifts from
  what the compiler actually accepts.
- **Diagnostics** — `leonardo-lsp` (a real Language Server, see
  `compiler/src/bin/lsp.rs` in the main repo) compiles the document's live
  buffer — not just what's saved to disk — on every edit and republishes
  errors/warnings (lex, parse, `E0xx`/`W0xx`, unresolved imports)
  live, with full cross-module import resolution. If `leonardo-lsp` can't
  be started, this falls back to running `leonardo-c check` on save/open
  instead (on-save only, no live per-keystroke updates).
- **Go to Definition / Hover** — jump to a function/type/interface/
  exception's declaration, or hover it for its signature. Module-level
  only for now: resolving a local variable's own type (so
  `some_var.field` knows what `some_var` is) is future work — see
  Limitations.
- **Completion** — keyword/type/snippet completion, plus SDK-aware
  `import` path completion and dotted member completion
  (`core.strings.` → function list with signatures), built from a static
  scan of `sdk/**/*.leo` — not a type-checked/semantic completion (see
  Limitations).
- **Debugging** — builds the current file with `--debug` and launches it
  under [`ms-vscode.cpptools`](https://marketplace.visualstudio.com/items?itemName=ms-vscode.cpptools)'s
  `cppdbg` (gdb by default, lldb optional), reusing the exact gdb recipe
  already validated for this compiler's DWARF output.

## Requirements

- `leonardo-c`/`leonardo` on `$PATH`, or set `leonardo.compilerPath`/
  `leonardo.runtimePath`.
- `leonardo-lsp` on `$PATH`, or set `leonardo.lspPath`, for live
  diagnostics and go-to-definition/hover. Not required — the extension
  falls back to `leonardo-c check`-based diagnostics (with a one-time
  warning) if it can't be started.
- [`ms-vscode.cpptools`](https://marketplace.visualstudio.com/items?itemName=ms-vscode.cpptools)
  installed for debugging (declared as an extension dependency).
- `gdb` (default) or `lldb` installed for debugging — set
  `leonardo.debug.engine` to switch.

## Settings

| Setting | Default | Description |
|---|---|---|
| `leonardo.compilerPath` | `leonardo-c` | Path to the compiler binary |
| `leonardo.runtimePath` | `leonardo` | Path to the runtime loader binary |
| `leonardo.lspPath` | `leonardo-lsp` | Path to the language server binary |
| `leonardo.debug.engine` | `gdb` | `gdb` or `lldb`, passed as cppdbg's `MIMode` |

## Known limitations

**Diagnostics** — when `leonardo-lsp` is running (the normal case), this
is live and does full cross-module import resolution against the
document's actual buffer. The `leonardo-c check` fallback path (only used
when `leonardo-lsp` can't be started) is on-save/on-open only, not live —
but it too does full import resolution today: an unresolved `import`
(compiler error E012) is caught by `check` the same way `build`/`run`
catch it. (An earlier version of this note claimed `check` skipped import
resolution entirely; that stopped being true once `cmd_check` started
running the same multi-file `driver::compile_files` pipeline `build`
does — verified directly against a real unresolved-import fixture.)

**Go to Definition / Hover** is module-level only: functions, types,
interfaces, and exceptions declared at module scope. It does not resolve
a local variable's own type, so `some_var.field` can't be hovered/jumped
to (that needs `typeck.rs` instrumentation `leonardo-lsp` doesn't have
yet — see `docs/roadmap.md` Track 2 in the main repo).

**Completion** is static/heuristic: a line-regex scan of `public fn`
signatures, not real type checking. It does not know the type of an
expression, so member completion after `some_var.` (as opposed to after
a literal module path like `core.strings.`) is not offered — the same
type-aware gap Go to Definition/Hover has, and the same fix (`typeck.rs`
instrumentation) would close both at once.

**Debugging** inherits whatever DWARF gaps remain documented for
`--debug`/`-g` in the compiler itself (`docs/status.md`). The three
gaps this section used to list here — no debug info for lambdas/variadic
functions, a never-reassigned parameter not visible to `print`, and an
interface's `String` field showing as an opaque pointer — are fixed;
re-verified directly against a real `gdb -batch` session
(`runtime/demo_debug_dwarf_test.sh`, all ten assertions passing). One
narrower gap remains, deliberately out of scope for that fix (needs the
runtime's actual per-element array layout verified first — a wrong
DWARF type there risks gdb printing garbage instead of today's honest
opaque-pointer fallback):

- A `String` nested inside an `Array(T)`'s own *elements* still displays
  as an opaque pointer, not the rich shadow view a top-level local or an
  interface field gets.
- Distributed dispatch is disabled under `--debug` (every call is forced
  local/single-node) — this is intentional (debugging a genuinely
  distributed call is future work), not a bug.
- "Stop at entry" (when set in a `leonardo`-type launch config) sets a
  breakpoint on the entry module's own `run` function, since every
  runnable Leonardo module in this repo follows that convention — a
  module whose entry function is named something else needs a manual
  breakpoint instead.

## Development

```bash
npm install
npm run build-grammar     # regenerate syntaxes/leonardo.tmLanguage.json from src/keywords.ts
npm run build-sdk-index   # regenerate data/sdk-index.json from ../../sdk
npm run compile
npm test                  # compile + grammar tokenization test + diagnostics parser test
npm run package           # produce a .vsix via vsce
```
