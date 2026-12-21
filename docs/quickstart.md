# Leonardo Quickstart

Zero to running distributed-by-default code in under 10 minutes. This
page is deliberately narrow — for the full language, see
[`docs/leonardo-spec.md`](leonardo-spec.md); for every compiler/runtime
flag, see [`docs/cli-reference.md`](cli-reference.md).

## 1. Install

Leonardo ships as a ready-to-run package: no LLVM, no Rust toolchain, no
C compiler needed on your machine. Download it from the
[latest release](https://github.com/leonardo-lang-dev/TheCompiler/releases/latest),
or from the [`releases/`](../releases/) folder of this repository, where
each version has a `Linux/` and a `Windows/` folder.

You need an x86-64 CPU with AVX2 (most made since 2015).

### Linux x86-64

glibc 2.34 or later (Ubuntu 22.04+, Debian 12+, RHEL 9+), with `libxml2`,
`zlib` and `zstd` (on Ubuntu and Debian:
`sudo apt install libxml2 zlib1g libzstd1`).

```bash
tar -xzf leonardo-0.7.5-linux-x64.tar.gz
cd leonardo-linux-x64
./leonardo-c --version
```

### Windows x64

Windows 10 or 11. Extract `leonardo-0.7.5-windows-x64.zip`, then in
PowerShell:

```powershell
cd leonardo-windows-x64
.\leonardo-c.exe --version
```

The executables are not code-signed yet: SmartScreen may ask for
confirmation, and Windows 11 with Smart App Control on may block them.
The package's own `README.md` has the details. No macOS or ARM yet.

### Check the download (recommended)

Each release folder has `SHA256SUMS` and its signature. How to check them
takes two commands: see [`releases/README.md`](../releases/README.md).

### What you have

Two programs: `leonardo-c` (the compiler) and `leonardo` (the runtime
that runs a compiled package), the same split as `javac` and `java`.
Everything below runs from inside the package's folder, so both find the
standard library next to them. The commands are written for Linux; on
Windows, write `.\leonardo-c.exe` for `./leonardo-c` and `.\leonardo.exe`
for `./leonardo`, and create the `.leo` files with any editor.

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
- `run()` is the entry point: `leonardo` calls it in the module you name
  on its command line (§3).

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
output, redirect stderr (`2>$null` in PowerShell):

```bash
./leonardo-c run hello.leo 2>/dev/null
```

To deploy a program, build it into a package once and run the package
with the runtime, naming the module whose `run()` starts it:

```bash
./leonardo-c build hello.leo -o hello.zip
./leonardo hello.zip hello 2>/dev/null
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
call as a thread in one process either way).

A real cluster is several `leonardo` processes started with
`--cluster=enabled`, mutual-TLS certificates, and the address of a node
to join (`--gossip-node=`): the flags are in
[`docs/cli-reference.md`](cli-reference.md) §2.2. For a program that
counts primes across two nodes without a line of cluster code, see
[`examples/distributed_primes/`](../examples/distributed_primes/main.leo).

A third modifier, `sync fn`, is the tightest guarantee: same node
*and* same thread as the caller, no scheduling at all — for code that
must run synchronously (implies `local`; `local sync` is a compile
error, since it's redundant). Interfaces use it constantly for methods
that mutate private fields in place.

## Where to go next

| Want to... | Read |
|---|---|
| See the whole language (types, interfaces, generics, `Result`/`Option`, streams, agents) | [`docs/leonardo-spec.md`](leonardo-spec.md) |
| Use the standard library, with an example for every module | [`docs/sdk-guide.md`](sdk-guide.md) |
| Look up a compiler/runtime flag | [`docs/cli-reference.md`](cli-reference.md) |
| Understand how memory is managed (Bottega) | [`docs/memory.md`](memory.md) |
| Depend on someone else's Leonardo package | [`docs/package-manager.md`](package-manager.md) |
| Get syntax highlighting, diagnostics, and debugging in VS Code | [`editor/vscode-leonardo/README.md`](../editor/vscode-leonardo/README.md) |
| Have an AI assistant write Leonardo for you | give it [`docs/llm-guide.md`](llm-guide.md) |
| See real programs: web servers, a REST cluster, a job queue, an AI chat assistant | [`examples/`](../examples/) |
| See every standard-library module in use | the SDK's own tests, [`tests/sdk_*.leo`](../tests/) |
