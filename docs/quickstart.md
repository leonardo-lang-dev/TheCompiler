# Leonardo Quickstart

Zero to running distributed-by-default code in under 10 minutes. This
page is deliberately narrow — for the full language, see
[`docs/leonardo-spec.md`](leonardo-spec.md); for every compiler/runtime
flag, see [`docs/cli-reference.md`](cli-reference.md).

## 1. Install (no build required)

Leonardo ships a self-contained, prebuilt Linux x86-64 package right in
the repo — no LLVM, no Rust toolchain, no C compiler needed on your
machine. (Building from source is also possible — see the root
[`README.md`](../README.md) — but that pulls in LLVM 20/lld/Polly and
takes 30+ minutes; this page uses the prebuilt path so "under 10
minutes" is actually true.)

```bash
git clone https://github.com/gbuccini/leonardo.git
cd leonardo
tar -xzf distribution/leonardo-linux-x64.tar.gz
cd leonardo-linux-x64
```

You now have two binaries in this directory: `leonardo-c` (the
compiler) and `leonardo` (the runtime that executes a compiled
package) — the same `javac`/`java` split. Everything below is run from
inside this `leonardo-linux-x64/` directory, so both binaries can find
the standard library sitting next to them.

*The steps here use the Linux x86-64 package. For Windows x64 there is
`distribution/leonardo-windows-x64.zip` (or the same as `.tar.gz`): unpack it
and add the folder to `PATH` (see
[`distribution/README-windows.md`](../distribution/README-windows.md)).
Its binaries are not code-signed yet, so Windows 11 with Smart App Control
on may block them. No macOS or ARM yet.*

## 2. Hello, world

```bash
cat > hello.leo <<'EOF'
module hello

import io.console

fn greet(name: String) -> String
    return "Hello, " + name + "!"

fn run()
    String: msg = greet("world")
    io.console.println(msg)
    return ()
EOF
```

A few things worth knowing before you even run it:

- Indentation is significant, like Python — no `{}`, no `:` after
  `fn`/`module` lines.
- `import io.console` brings in the standard-library print function;
  you call it by its full dotted path (`io.console.println`), not a
  bare local name.
- `run()` is the entry point `leonardo` calls when you name this module
  on the command line (§3).

## 3. Run it

```bash
./leonardo-c run hello.leo
```

This compiles `hello.leo`, packages it into a temporary `.zip`, and
runs it in one step. You'll see a page of `[leonardo-runtime] ...`/
`[scheduler] ...` diagnostic lines first — that's the runtime narrating
its own startup (module loading, scheduler warm-up) to **stderr**, not
your program's output. Your actual output is the last two lines:

```
driver.loader.bootstrap: driver.network loaded and configured
Hello, world!
```

The `driver.loader.bootstrap` line is the default single-node cluster
driver announcing it's ready — every program prints it once, even a
one-node "hello world" (see §4). If you want *only* your program's own
output, redirect stderr:

```bash
./leonardo-c run hello.leo 2>/dev/null
```

One side effect worth knowing about: every run writes `leonardo-debug.log`
into the current directory (set `LEONARDO_LOG=/some/other/path` to
redirect it elsewhere).

## 4. The distribution story, honestly

Leonardo's whole pitch is: you write functions, the **scheduler**
decides which cluster node actually runs each call — you don't write
service boundaries, RPC stubs, or manual placement. Three function
modifiers make the placement contract explicit and compiler-enforced,
not just documented convention:

```bash
cat > distributed_demo.leo <<'EOF'
module distributed_demo

import io.console

# Always runs on the SAME node as its caller -- the compiler enforces
# this, not just documents it. Cheap: no scheduling decision needed.
local fn format_result(x: Int) -> String
    return "Result: " + (x as String)

# The scheduler decides which node runs THIS call. On a real cluster it
# could land on any node -- this function's body can't assume it shares
# memory or a thread with its caller. All calls still block the caller
# until they return; "the scheduler picks the node" is the only thing
# that changes, never "the caller keeps going without waiting."
fn compute(a: Int, b: Int) -> Int
    return a * b + a

fn run()
    Int: result = compute(6, 7)
    String: msg = format_result(result)
    io.console.println(msg)
    return ()
EOF
./leonardo-c run distributed_demo.leo 2>/dev/null
```

```
driver.loader.bootstrap: driver.network loaded and configured
Result: 48
```

**What this quickstart can't honestly show you**: on the one machine
you're running this on right now, there's only one node, so `compute`'s
call can't visibly *move* anywhere — you have to take the placement
contract on faith from this example alone. There's no lightweight way
to fake node identity into a single-process demo without giving you a
false impression (a bare thread or process ID looks the same whether a
call was scheduler-placed or not, since single-node mode runs every
call as a thread in one process either way). What real, visible,
multi-node proof looks like instead: `runtime/demo_cluster_webserver_4node.sh`
in this repo actually launches four separate `leonardo` nodes and
verifies cluster state and an HTTP-serving example genuinely propagate
across all of them — read that script's own header comment, then run
it, if you want to see the distribution story with more than one
machine involved.

A third modifier, `sync fn`, is the tightest guarantee: same node
*and* same thread as the caller, no scheduling at all — for code that
must run synchronously (implies `local`; `local sync` is a compile
error, since it's redundant). Interfaces use it constantly for methods
that mutate private fields in place.

## Where to go next

| Want to... | Read |
|---|---|
| See the whole language (types, interfaces, generics, `Result`/`Option`, streams) | [`docs/leonardo-spec.md`](leonardo-spec.md) |
| Look up a compiler/runtime flag | [`docs/cli-reference.md`](cli-reference.md) |
| Depend on someone else's Leonardo package | [`docs/package-manager.md`](package-manager.md) |
| Get syntax highlighting, diagnostics, and debugging in VS Code | [`editor/vscode-leonardo/README.md`](../editor/vscode-leonardo/README.md) |
| See real example programs (150+ `.leo` files) | `tests/` — `cd tests && bash run_all.sh` runs all of them |
| Understand what's built vs. still in progress | [`docs/roadmap.md`](roadmap.md) |
