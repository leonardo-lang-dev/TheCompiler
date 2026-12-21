# Leonardo — LLM Coding Guide

**Purpose of this document.** This is a self-contained reference for an LLM
writing, debugging, and packaging Leonardo programs. It assumes no prior
exposure to Leonardo. It is deliberately denser than human-facing docs —
every rule that would cause a wrong-but-plausible-looking program is called
out explicitly, because that is the failure mode that matters most for an
LLM generating code without a human proofreading each line.

If you are unsure whether a construct exists, prefer the constructs shown
here with a verified example over inventing syntax by analogy with Python/
Rust/Go — Leonardo looks similar to those languages in places and is
**not** interchangeable with any of them.

---

## 1. What Leonardo is, in 60 seconds

Leonardo is a distributed functional language with Python-like syntax. The
defining idea: you write **ordinary sequential code**, and the runtime
decides *which node in a cluster* each function call actually executes on
— transparently, with no manual RPC, no service boilerplate, no message
queues in user code. A function call always blocks the caller until it
returns, exactly like a local call; "distributed" only affects *where* the
work happens, never the calling convention.

Three independent components make up the toolchain:

- **Compiler** (`leonardo-c`, Rust + LLVM) — lexes/parses/typechecks
  `.leo` source and emits LLVM IR, then native object code.
- **Runtime** (`leonardo`, C) — loads compiled packages, runs the
  scheduler, manages memory, handles distribution/checkpointing.
- They talk to each other only through **LLVM IR** (compiler → backend)
  and a **C ABI** (compiled code → runtime). There is no shared process
  between compiling and running.

---

## 2. Non-negotiable syntax rules

Get these wrong and the parser rejects the file outright — check every one
before treating generated code as done.

- **Indentation is significant**, exactly like Python. Blocks are opened
  by indentation, not by `{}` or `:`.
- **No `:` after a block-opening line.** `fn foo(x: Int) -> Int` then a
  newline then an indented body — never `fn foo(x: Int) -> Int:`.
- **`return` is explicit and mandatory** inside an indented function body.
  There is no implicit "last expression is the return value" the way
  Rust/Ruby have it.
- **Exception**: a single-line body after `=>` is an implicit return —
  used for lambdas and match/when arms: `fn(a, b) => a + b`.
- **`()` is the empty/unit value** — both the type and the literal. A
  function with no meaningful return value still ends with `return ()`.
- **Arrays use `[]`**: `Array(Int): xs = [1, 2, 3]`.
- **A variable declaration always states its type on the left**:
  `Int: x = 5`, not `x: Int = 5`, not `let x = 5`, not `var x = 5`.
- **Field/variable declarations use `Type: name`, function returns use
  `-> Type`.** Do not swap these two arrow/colon conventions.
- Comments are `#` to end of line. No block comments.

---

## 3. Program structure

```leonardo
module myapp.orders

import io.console
import core.strings
import net.http as http          # aliasing a module

public fn run() -> ()
    io.console.println("hello")
    return ()
```

- Every file starts with `module <dotted.path>` — this is the module's
  fully-qualified name, used both for cross-module references and for
  compiled symbol names.
- `import <dotted.path>` brings a module into scope, referenced from then
  on by its full dotted path (`core.strings.trim(...)`) unless aliased
  with `import x as y`.
- **A runnable program needs a `fn run()`** (or `public fn run() -> ()`)
  in its entry module — `leonardo-c run <file>` looks for this exact
  symbol.
- **Visibility**:
  - `public fn foo(...)` — callable from anywhere in the cluster (may be
    scheduled to any node).
  - `fn foo(...)` (no modifier) — visible only within the declaring
    module (default, most restrictive).
  - `protected fn foo(...)` — visible to the declaring module and its
    submodules (used sparingly; check `protected` usage against the
    codebase before relying on subtle inheritance-like semantics).

---

## 4. Base types

```
Scalars:   Int  Float  Decimal  Bool  String  Byte
Boundary:  Any        ← only for unstructured external data (TCP/HTTP/files)
Generic:   Array(T)
Functional:Option(T)  Result(T)*  Stream(T)  Cursor(T)  fn(A, B) -> C  ()
Custom:    type / interface (your own declarations)
```

\* `Result` takes exactly **one** type argument. `Result(T, E)` — used
throughout this document's prose, `docs/leonardo-spec.md`, and
`CLAUDE.md` as shorthand for "a Result whose Ok payload is T and whose
error payload is conceptually E" — is **never valid Leonardo syntax**.
See the note immediately below.

Notes that matter for correctness:

- **`Int` is always 64-bit, `Float` is always 64-bit double.** There is no
  `Int32`/`i32` at the language level (those only exist as C-ABI types for
  FFI, see §14 — never use them in ordinary application code).
- **`Result` genuinely takes only one type argument — confirmed directly
  against `docs/leonardo-grammar.ebnf`** (`"Result" , "(" , type_expr ,
  ")"` — a single `type_expr`, no comma, unlike `generic_type`'s
  comma-separated `type_list` that `HashMap(K, V)`/`Box(T)` go through).
  `fn f(x: Result(Int, String)) -> Int` **fails to parse** — confirmed by
  actually compiling it (`atteso ')', trovato ','`). Always write
  `Result(T)` with exactly one argument, e.g. `Result(File)`,
  `Result(HttpResponse)`. This holds for every SDK function too — grep
  any `.leo` file in `sdk/` and every `-> Result(...)` you find has one
  argument, never two.
  **The error type is untracked by the typechecker in this form** — not
  defaulting to `String` or anything else. You still match it with a real
  `Err(e: SomeErrorType)` binding, and `bail`'s mapper function
  (§7) still declares a concrete `E_src` parameter type at the call site
  — the error type is simply never written as part of `Result(...)`
  itself. Wherever this document, `CLAUDE.md`, or `docs/leonardo-spec.md`
  write `Result(T, E)` in prose or a table, read it as "a `Result(T)`
  whose error side conceptually carries `E`" — never as literal syntax to
  type into a `.leo` file.
- **`Map(K, V)` is not a builtin.** Use `core.datatype.HashMap` from the
  SDK — `import core.datatype.HashMap` then `HashMap(String, Int)`. There
  is no bracket/dict-literal syntax for it.
- **`Any` is a boundary type only** — for data entering the system from
  outside (raw TCP bytes, an HTTP body, a file read) before it has been
  parsed into a real type. Writing `Any` anywhere else compiles (as a
  warning, not an error — see §14) but is almost always the wrong choice;
  an internal function should never accept or return `Any`. The idiomatic
  pattern: `Any` enters through one field of an `interface`, and that
  interface exposes typed accessor methods that parse it.

```leonardo
interface HttpRequest
    Any: raw_body
    HashMap(String, String): headers

    fn body_as(T: interface) -> Result(T)
        return T.from_any(raw_body)
```

### `String` — built-in methods

`String` is a compiler builtin (not backed by an SDK module) with exactly
four methods callable directly on a value; everything else (trim, split,
case conversion, formatting, search) is a `core.strings.*` **function**,
covered in depth in §13.

| Method | Signature | Notes |
|---|---|---|
| `.len()` / `.length()` | `-> Int` | Both spellings are real, equally valid builtin aliases — O(1), reads a length header, no scan. |
| `.byte_at(i)` | `Int -> Int` | Single byte at position `i`, as an `Int` (0–255). Unchecked — out-of-range is undefined, not a raised exception; validate `i < s.len()` yourself if `i` isn't already known-safe. |
| `.substring(from, to)` | `(Int, Int) -> String` | Half-open range `[from, to)` — `to` is exclusive, matching Python slicing, not inclusive like some other languages' substring. |
| `.to_cstr()` | `-> *CChar` | FFI only — an independent, frame-owned C-string copy. Not for ordinary application code. |

String concatenation is the `+` operator (`"a" + "b"`), not a method —
always builds a new string, never mutates either operand.

**Building a string incrementally — there is no `StringBuilder`/buffer
type anywhere in the language or SDK.** Concatenating with `+` inside a
loop is O(n²) (`core.strings.join`'s own header comment calls this out —
it exists specifically to avoid it). The real, efficient idiom, verified
by reading `core.strings.join`'s own implementation and confirmed by
compiling/running it: accumulate into an `Array(Byte)` with `.append()`
(mutates in place, amortized O(1) per call — see the ownership note
below), then convert once at the end with `core.bytes.to_string()`:

```leonardo
Array(Byte): acc = []
Int: i = 0
loop
    match i >= 5
        true  => break
        false =>
            acc.append(65 as Byte)   # append one byte at a time — O(1) amortized
            i = i + 1
String: s = core.bytes.to_string(acc)   # one O(n) conversion at the end
```

`core.strings.join(parts, sep)` (§13.2) is this exact pattern already
written for you when what you have is an `Array(String)` to join —
prefer it over hand-rolling the loop above when it fits.

### `Array(T)` — built-in methods

`Array(T)` is also a compiler builtin with its own dedicated runtime ABI
(`leo_array_t`) — a separate, smaller method set from the much larger
`core.datatype` container library (§13), which exists precisely to cover
what `Array(T)` itself doesn't (arbitrary-position insert/remove, sorted
order, LIFO/FIFO naming, `contains`/`index_of`, `reverse`). If you need
one of those operations, reach for `core.datatype.Vector`/`SortedArray`/
etc. instead of hand-rolling it over a bare `Array(T)`.

| Method | Signature | Notes |
|---|---|---|
| `.len()` | `-> Int` | **Only `.len()`** — unlike `String`, `Array(T)` has no `.length()` alias. |
| `.get(i)` | `Int -> T` | Bounds-checked: out of range raises `exception IndexOutOfBounds` (catchable with `catch IndexOutOfBounds(msg: String)`; uncaught, it aborts the task). `arr[i]` behaves the same. |
| `.set(i, v)` | `(Int, T) -> ()` | In place, bounds-checked like `.get(i)`. |
| `.append(v)` | `T -> ()` | **Mutates in place, returns `()`** — see the ownership-model warning above; do not assign its result. Because plain assignment is an alias not a copy (§10), `.append()` through ANY alias mutates every name that points at the same array — confirmed by compiling `Array(Int): a=[1,2,3]; Array(Int): b=a; b.append(4)` and observing `a.len() == b.len() == 4`. |
| `.concat(other)` | `Array(T) -> Array(T)` | Returns a new array and leaves both the receiver and the argument as they were, for every element type (`a + b` too). The result's elements are copies of a named array's, so changing one changes neither operand. See §10 item 3. |
| `.slice(from)` | `Int -> Array(T)` | New array from index `from` to the end. |
| `.copy(start, end)` | `(Int, Int) -> Array(T)` | New array over `[start, end)`; only defined for copyable element types (scalars/`String`/`Byte` — not arbitrary `interface` elements). |
| `.as_raw()` | `-> *CChar` | **`Array(Byte)` only** — a zero-copy, *borrowed* view into the array's own buffer, for FFI. Valid only while the array isn't mutated or freed afterward; not an owned copy. |
| `.map(fn(T) -> U)` | `-> Array(U)` | Builds a new array; the lambda argument is inlined into one loop, not called per-element through the normal dispatch path — this is the efficient, recommended way to transform an array. |
| `.filter(fn(T) -> Bool)` | `-> Array(T)` | Builds a new array of elements the predicate keeps. |
| `.find(fn(T) -> Bool)` | `-> Option(T)` | Short-circuits at the first match. |
| `.fold(init: U, fn(U, T) -> U)` | `-> U` | Left fold — `init` is the starting accumulator. |
| `.foreach(fn(T) -> ())` | `-> ()` | Side-effecting iteration; no accumulated result. |

**Chaining works**: `xs.filter(...).map(...).fold(...)` and
`ps.get(ps.len() - 1).name` compile and run (verified). An earlier
revision of this guide said chaining failed codegen; that limitation is
gone. There is still no `.unwrap_or()` to chain off `.find()`'s
`Option(T)` result — `Option`/`Result` have no methods at all; use
`otherwise` (`xs.find(f) otherwise fallback`).

**Lambda arguments to `.filter()`/`.map()`/`.fold()`/`.foreach()`/`.find()`
can read outer-scope variables** (verified: `nums.filter(fn(x) => x >
threshold)` with `threshold` declared in the enclosing function works and
returns the right elements) — but see "Lambda closure capture" below
before using one to try to *accumulate into* an outer variable; it
silently doesn't work the way it looks like it should.

Array **literals** (`[1, 2, 3]`) and **destructuring patterns** are
language syntax, not methods — covered in §7, but the exact legal shapes
are worth stating precisely here since it's easy to over-generalize from
one example: **only `[]` (empty), `[head]` (exactly one element), and
`[head, ...rest]` (one bound head plus the remainder) are legal.**
Confirmed by compiling all four: `[]` and `[head]` and `[head, ...rest]`
all parse; **`[a, b]` (an exact two-element pattern) and `[a, b,
...rest]` (two bound head elements plus a rest) both fail to parse** —
`atteso '...', trovato 'b'`. If you need to peel off more than one
element, nest it: `[a, ...rest]` and then re-match `rest` as `[b,
...rest2]` inside that arm, or index with `.get(0)`/`.get(1)` after a
`.len()` check instead of destructuring.

### `Option(T)` / `Result(T)` in depth

Both are tagged boxes with exactly two shapes each — there is no method
surface beyond construction and matching (no `.map()`/`.and_then()`
combinator chain the way Rust's `Option`/`Result` have):

```leonardo
Option(Int): a = Some(5)
Option(Int): b = None

Result(Int): ok = Ok(42)
Result(Int): err = Err("bad input")
```

Both `ok` and `err` above are declared `Result(Int)` — the same type,
even though one will hold a `String` error payload at runtime. That's
exactly what "the error type is untracked" (§4 above) means in practice:
the declared type only ever names the Ok payload.

- Construct with the bare `Some(v)`/`None`/`Ok(v)`/`Err(e)` constructors
  — no module prefix, no explicit type argument (inferred from context:
  the declared type on the left, the enclosing function's return type, or
  the other arm of a `match`/`when`).
- The only ways to get the payload out are `match` (§7), `when`/`is`
  (§7), `otherwise` (§7), and `bail` (§7) — there is no `.unwrap()`.
  There genuinely is no panic-on-None unwrap method in the language;
  every payload extraction path is one of those four constructs, and
  every one of them is exhaustive/handles the empty case explicitly (or,
  for `bail`, propagates it outward explicitly).
- Both compile to the same `{ i8 tag, i64 payload }` box shape at the
  ABI level regardless of the payload's real type — this is why `Result`
  serializes/deserializes/crosses node boundaries as an ordinary value
  (§8/§11).

### `Stream(T)` / `Cursor(T)` in depth

Leonardo's built-in async data-flow primitive — a producer pushes values,
one or more independent subscriber cursors each consume at their own
pace. This is a language construct (the `stream` keyword), not an SDK
type you construct by hand.

```leonardo
stream ticker(Int)
    push 1
    push 2
    push 3
    close

sync fn run() -> Int
    Cursor(Int): cur = ticker.subscribe()   # subscribe BEFORE starting — no pushes are missed
    start stream ticker

    Int: total = 0
    loop
        match cur.read()
            Some(v: Int) =>
                total = total + v
            None => break            # stream closed
    return total
```

Verified by actually running this exact program: it prints/returns `6`
(`1 + 2 + 3`). Note the `Some(v: Int) =>` arm uses the **block** form
(`=>` alone, body on the next indented line) — `Some(v: Int) => total =
total + v` on one line fails to parse, because `=>` requires a single
*expression*, and `total = total + v` is an assignment *statement* (§7).

| Construct | Shape | Notes |
|---|---|---|
| `stream name(T) ... ` | declaration | Module-level or inline inside a function. The body's only two statements are `push value` and `close` — not method calls on `name`. |
| `start stream name` (module-level) / `name.start` (inline) | statement/postfix | Spawns the stream's producer thread/task. Only where the stream is declared: an inline stream in the same function body (not from a lambda, nested stream or `do` block). A `Stream(T)` received as a parameter can be `.subscribe()`d but not started (E059): in the declaring function, subscribe, then `.start`, and pass the `Cursor(T)` instead. |
| `pause stream name` / `name.pause` (inside the stream's own body only) | statement | Stops the producer; a `push` after a self-`pause` is silently discarded. |
| `name.subscribe()` | `-> Cursor(T)` | Registers a new reader, returns its cursor **typed with the stream's real element type** — `Cursor(Int)` for `stream ticker(Int)`, confirmed directly against `typeck.rs`'s `StreamOp::Subscribe` handling and by actually compiling/running the example above. (An earlier compiler version genuinely returned bare `Any` here — some prose elsewhere in this codebase's own comments still describes that old behavior; it no longer applies. `Any: cur = ...` still compiles too, since `Any` accepts anything, but it's needlessly imprecise now — prefer the real `Cursor(T)` type.) Independent cursors each see every push, regardless of how many other subscribers exist. |
| `cursor.read()` | `-> Option(T)` | **Blocks** (via a condition variable, not a poll loop) until either new data arrives or the stream closes. `None` means "closed," never "nothing yet" — there is no distinct "would block" signal. |
| `cursor.read_timeout(ms)` | `Int -> Option(T)` | Bounded read — `None` on a clean close, or raises a catchable `TimeoutError` if nothing arrives before the deadline (`try`/`catch TimeoutError()`). |

The backing buffer is LIFO when full — a slow consumer loses **old**
data rather than blocking the producer (never the reverse: the producer
never blocks waiting for a slow reader). Subscribe before `start`/
`.start` to guarantee you never miss an early push.

**Pushing a variable from the enclosing function, then reading that same
variable again afterward, is now safe** — this used to be a real bug for
an inline `stream s(...) push some_var close` declared inside a function:
`some_var`'s own memory could get freed by the stream's background
producer thread once it reached `close`, out from under the enclosing
function's later use of `some_var`, if the stream's cursor had also been
read at least once. Fixed — the compiler now clones a captured named
variable before handing ownership to the stream's producer, so the
original variable stays valid for as long as the enclosing function
still holds it:

```leonardo
sync fn run() -> Int
    String: s = "abc" + "def"
    stream s_stream(...)
        push s
        close
    Cursor(VariadicParam): cur = s_stream.subscribe()
    s_stream.start
    match cur.read()
        Some(v: VariadicParam) => ()
        None => ()
    return s.len()   # reading `s` again here is safe — verified, returns 6
```

---

## 5. Variable declarations

```leonardo
Int: counter
String: name = "Leonardo"
static Int: counter = 0        # module-level, persists across calls
const Float: PI = 3.14159      # compile-time constant, cannot be reassigned
```

- `Type: name` with no initializer is legal — the value starts as the
  type's zero value (`0`, `0.0`, `false`, `null`-equivalent for
  reference types).
- `static` variables live at module scope, are shared across every call
  into that module (single-threaded access semantics, backed by
  `memory_global.c`'s single-writer model).
- `const` must have a literal initializer and can never be reassigned —
  reassigning one is a compile error.
- Reassignment later in a function is just `name = new_value` — no `Type:`
  prefix on reassignment, only on the first declaration.

---

## 6. Functions

```leonardo
fn helper(a: Int, b: Int) -> Int
    return a + b

fn no_return_value(msg: String)
    io.console.println(msg)
    return ()

fn one_liner(a: Int, b: Int) -> Int => a + b
```

### Modifiers — where a call actually executes

| Modifier | Execution | Node |
|---|---|---|
| *(none — default)* | scheduler decides | any node in the cluster |
| `local` | scheduler decides | same node as the caller |
| `sync` | synchronous | current node, same thread as the caller |
| `future` | scheduler decides, non-blocking result | any node — see §11 |

- **Every call blocks the caller until it returns** — including default
  and `local` calls. "Async" in Leonardo means "the scheduler picks the
  node," not "the caller doesn't wait." The one exception is `future fn`
  (§11), whose *result* is deferred behind `.await()`, but even its call
  site returns immediately with a `Promise(T)` handle, not with the value.
- `sync` already implies `local` — writing `local sync fn` is a compile
  error (redundant modifier).
- `future` and `future local` are legal combinations; `sync` and `future`
  are not (a function can't be both same-thread-blocking and
  deferred-result).
- Visibility and execution modifiers combine: `public sync fn`,
  `protected local fn`, etc.

### `const` parameters

```leonardo
fn describe(const u: User) -> String   # read-only, no write-back to caller
    return u.greet()

fn rename(u: User, name: String)       # mutates u — caller sees the change after return
    u.set_name(name)
    return ()
```

A non-`const` interface/type parameter that the callee mutates gets its
changes written back to the caller once the call returns (relevant for
local/default calls sharing memory, and for remote calls where the
runtime re-serializes the mutated fields back). `const` disables this
write-back — use it whenever the callee only reads.

### Variadic parameters

A function can take a trailing, unnamed, arbitrary-length, **mixed-type**
tail of arguments in addition to (or instead of) its fixed parameters —
a bare `...` as the last item in the parameter list, no name, no
per-slot type:

```leonardo
sync fn count_params(a: Int, ...) -> Int
    return count_params.params.len()

count_params(1, "x", true, 2.5)   # -> 3 (extra args beyond the fixed `a`)
```

- **Must be `sync` or `local`** — a variadic `fn` with any other
  modifier is a compile error (**E022**). The scheduler's generic
  per-arity dispatch thunks don't know a variadic fn's real compiled
  signature carries a hidden extra `params` pointer, so a variadic call
  must always be a direct, exact-signature call, never
  scheduler-dispatched — unlike an ordinary `fn`, a variadic one is
  *always* local-only.
- **Access**: the compiler synthesizes an implicit `<fn name>.params`,
  of type `Array(VariadicParam)` — one boxed slot per variadic argument,
  in call order. It's an ordinary `Array(T)` otherwise (`.len()`,
  `.get(i)`, iteration) — the only new thing is the element type.
- **Checked downcast**: extract each slot with the ordinary `as` cast —
  `count_params.params.get(0) as Int`. On a runtime tag mismatch this
  `raise`s `runtime.TypeError` instead of reinterpreting memory, and is
  safe to `try`/`catch` without the usual §7 E019 restriction (the cast
  and its tag-check are synchronous, same function, same thread — no
  scheduler dispatch boundary to cross):

```leonardo
try
    Int: n = bad_cast.params.get(0) as Int
catch TypeError(msg: String)
    io.console.println("wrong type: " + msg)
```

- v1 element types: `Int`, `Float`, `Bool`, `Byte`, `String`,
  `Array(Byte)`, and any non-generic `interface`. Not supported in v1:
  `Decimal`, generic `interface`s (e.g. `Box(T)`), `extern fn` C-ABI
  variadics, or lambda literals — see `docs/leonardo-spec.md`'s
  "Variadic parameters" for the full rationale.
- A variadic fn that also declares a fixed parameter literally named
  `params` collides with the implicit array — compile error **E020**.
  Passing a variadic `fn` around as a first-class value silently loses
  its variadic-ness, so that's rejected too — **E025**.
- The same `sync`/`local` + trailing `...` mechanism also works on
  `interface` methods. Heterogeneous `stream`s reuse the same underlying
  `VariadicParam` box/checked-downcast machinery at the `push`/read
  boundary instead of a call boundary — see `docs/leonardo-spec.md`'s
  "Heterogeneous streams" for that shape; the box/downcast rules above
  apply identically there.

### Anonymous functions / lambdas

```leonardo
fn(a, b) => a + b
fn(x: Int) => x > 0
fn(x: Int) ->
    Bool: positive = x > 0
    return positive
```

The single-line form is `fn(params) => expr` — **never** `fn(params) ->
ReturnType => expr` (confirmed: that combined form fails to parse). If
you want an explicit return type on a lambda, use the block form
(`fn(params) ->` then an indented body with a real `return`).

Lambda calls go through the same dispatch mechanism as named functions
(`leo_thunk_exec_sync` under the hood) — no special-casing needed in how
you reason about them.

#### Lambda closure capture — by value for scalars, never write-back

A lambda can **read** a variable from its enclosing function scope —
confirmed: `nums.filter(fn(x) => x > threshold)` with `threshold`
declared above correctly filters against the outer value. But capture is
**by value, frozen at the point the lambda literal is evaluated**, not by
reference — and this matters a lot the moment a captured *scalar* looks
like an accumulator:

```leonardo
sync fn run() -> Int
    Int: total = 100
    fn(Int) -> (): adder = fn(x: Int) ->
        total = total + x     # only ever mutates THIS call's local copy
        return ()
    adder(5)
    adder(7)
    return total   # returns 100 -- NOT 112
```

Verified by actually running this: each call to `adder` independently
re-reads the *original* captured value of `total` (100), computes a local
result, and discards it — the outer `total` is never written back, and
the mutation doesn't even persist from one call to the next (the second
call also starts from 100, not from the first call's local 105). This is
the opposite of `do <label>` blocks (§11), which genuinely capture by
reference and write back through the alias. There is no compile warning
for this — it is a real "confidently wrong code" trap: **never rely on a
lambda to accumulate into an outer scalar.** Use `.fold()` (which passes
the accumulator explicitly as a parameter, not via capture) or an
ordinary `loop` instead.

**Reference-typed captures (`interface`, `Array(T)`) behave differently**
— because what's captured by value is a *pointer*, mutating the pointee
through a method call still works, exactly like the aliasing behavior in
§10:

```leonardo
interface Counter
    Int: n
    fn bump()
        n = n + 1
        return ()
    fn value() -> Int
        return n

sync fn run() -> Int
    Counter: c = Counter(n: 0)
    Array(Int): nums = [1, 2, 3, 4, 5]
    nums.foreach(fn(x: Int) => c.bump())
    return c.value()   # returns 5 -- this one DOES work
```

Verified by running it: returns `5`. So the rule in practice is: a lambda
capturing a scalar can only *read* it; a lambda capturing an `interface`
or `Array(T)` can genuinely mutate the shared object through its methods.

**All five HOF methods (`.fold()`/`.foreach()`/`.map()`/`.filter()`/
`.find()`) accept EITHER a lambda literal OR a bound `fn(...) -> ...`-typed
variable/parameter/interface field** — an earlier revision of this guide
claimed `.filter()`/`.map()`/`.find()` didn't have the literal-only
restriction `.fold()`/`.foreach()` had; that was wrong (never actually
tested) — all five shared the identical restriction, confirmed by reading
`compiler/src/codegen.rs` directly (`map`/`filter`/`find` all funnel
through the same `hof_lambda_parts`/`gen_hof_apply` gate `fold`/`foreach`
use). Fixed in this same session: a non-literal argument now falls back to
an ordinary indirect closure call (`leo_thunk_exec_sync`) instead of
erroring, resolved the same way an ordinary call through a closure value
already was.

```leonardo
fn(Int) -> Bool: pred = fn(x: Int) => x > 3
Array(Int): big = nums.filter(pred)   # works now — pred is a bound variable, not a literal
```

Verified for all five methods with a bound variable: `.map()`, `.filter()`,
`.find()`, `.fold()` all produce correct results; `.foreach()`'s captured-
scalar mutation still doesn't write back, exactly as the lambda-capture
section above describes — using a bound variable doesn't change capture
semantics, only how the call is dispatched.

**Still not supported directly**: a bare **named function reference** used
straight as the argument (`nums.map(some_top_level_fn)`, no variable in
between) — `local_types` (what `gen_hof_apply`'s fallback looks up) only
tracks local variables/parameters/interface fields, not top-level
function names, so this fails with a clear compile error rather than
silently doing the wrong thing (`'some_top_level_fn' is not a fn(...) ->
... value`). **The workaround genuinely works**: assign the named
function to a `fn(...) -> ...`-typed variable first, then pass that
variable — `fn(Int) -> Int: f = my_fn; nums.map(f)`. Verified directly:
`fn(Int) -> Int: f = triple; f(5)` returns `15`, and `nums.map(f)`
correctly triples every element. (A closely-related concern was raised
and retracted during this same investigation — a claim that this
assignment-then-call pattern hangs. That doesn't reproduce; the earlier
result was contaminated by a concurrent background `valgrind_sweep.sh`
run that temporarily swaps the runtime binary out from under any other
`leonardo-c run` invocation started at the same time — a testing
methodology error, not a language bug. Confirmed clean on three separate
re-runs after letting the sweep finish.) The inlined-literal fast path
(`.map(fn(x) => x * 2)`, no call/thunk overhead at all) is unaffected by
any of this either way — prefer it when you're not already reusing the
same predicate/transform elsewhere.

---

## 7. Control flow

### `match` — exhaustive pattern matching

```leonardo
match result
    Ok(v: Int) =>
        return v
    Err(e: String) =>
        io.console.eprintln(e)
        return 0

match option_val
    Some(v: Int) => return v
    None => return -1

match n
    0 =>
        return "zero"
    _ =>
        return "nonzero"
```

- `_` is the catch-all/default arm and is required unless every possible
  value is covered by literal arms.
- `Ok(v: T)`/`Err(e: E)` and `Some(v: T)`/`None` are the two built-in
  matchable shapes for `Result`/`Option`. The bound name (`v`, `e`) and
  its type annotation must be given explicitly in the pattern.

`Array(T)` also supports **destructuring patterns** — empty-array and
head/rest — used for recursive list-style processing (a real,
production-used pattern, from this repo's own `wordcount.leo`):

```leonardo
fn count_words(words: Array(String), counts: HashMap(String, Int)) -> HashMap(String, Int)
    match words
        []           => counts
        [w, ...rest] =>
            counts.set(w, 1)
            return count_words(rest, counts)
```

`[w, ...rest]` binds the first element to `w` and the remaining tail
(possibly empty) to `rest`. This is the same `...` spread token used for
variadic function parameters — one lexeme, two positions.

### `when` / `is` / `otherwise` / `bail` — expression-level control flow

Four related, composable constructs. All are **expression-valued** —
each one produces a value, used as the RHS of a `Type: x = ...`
declaration or directly as a `return` operand (`bail` has one further
restriction on this, covered below) — never as a bare statement on its
own line the way `match` can be.

#### `when` — a guard ladder

An expression-valued if/elif/elif/.../else, evaluated top to bottom,
first matching guard wins:

```leonardo
fn classify(n: Int) -> String
    return when
        n < 0 => "negative"
        n == 0 => "zero"
        n < 10 => "small"
        _ => "large"
```

Rules, each backed by a real compile error if violated:

- **The trailing `_ => expr` default arm is mandatory** — omitting it is
  **E029**. There is no "exhaustiveness via covering every case" escape
  hatch the way `match` sometimes allows; `when` always needs the
  explicit fallback.
- **Every arm's guard must be `Bool`** — `n` (not `n != 0`) as a guard is
  **E005**, a type mismatch, not truthy-coerced the way some other
  languages would treat it.
- **Every arm's result must be the exact same type** — no implicit
  coercion between arms (an `Int` arm and a `Float` arm in the same
  `when` is a type-mismatch error, not silently promoted).
- `when` is only legal as a declaration's initializer or as a `return`
  operand (v1 restriction) — using it as a bare statement, or nested
  inside an arbitrary sub-expression, is **E029** as well.

#### `is` — a pattern test, only inside a `when` guard

Tests a value against a `Some`/`None`/`Ok`/`Err` shape and binds the
payload, combinable with `and`/`or` in the same guard:

```leonardo
fn describe_result(r: Result(Int)) -> String
    return when
        r is Ok(v) and v > 100 => "big ok"
        r is Ok(v) => "ok " + (v as String)
        r is Err(e: String) => "err " + e
        _ => "unreachable"

fn describe_option(o: Option(Int)) -> String
    return when
        o is Some(v) and v > 0 => "positive some"
        o is Some(v) => "non-positive some"
        _ => "none"
```

`is` **only exists inside a `when` guard** — using it in a plain
`if`-style position, or standalone, is **E034**. If you want a pattern
test outside a `when`, use `match` instead.

**Negating an `is` test needs explicit parens** — `not` binds *tighter*
than `is`, so `not r is Ok(v)` parses as `(not r) is Ok(v)` and fails
typechecking (`'not' richiede Bool, trovato 'Result(Int)'` — `not` is
being applied to `r` itself, not to the `is` test). Write `not (r is
Ok(v))` instead — confirmed working:

```leonardo
fn describe(r: Result(Int)) -> String
    return when
        not (r is Ok(v)) => "not ok"
        _ => "ok"
```

#### `otherwise` — non-diverging default, chainable

Unwraps an `Option(T)`/`Result(T)` with a fallback value on the empty/
error side — evaluates to `T` either way, never diverges, never needs a
mapper function:

```leonardo
fn safe_get(o: Option(Int)) -> Int
    return o otherwise -1

fn safe_result(r: Result(Int)) -> Int
    return r otherwise -1

# chainable — each otherwise only evaluates its RHS if the LHS was empty
fn first_available(o1: Option(Int), o2: Option(Int)) -> Int
    return o1 otherwise o2 otherwise -1
```

Real usage from the SDK's own URL parser (falling back to a default port
when the URL didn't specify one):

```leonardo
Int: port = (url.substring(port_start, i) as Int) otherwise default_port
```

#### `bail` — diverging unwrap-or-propagate

An infix operator on `Result(T)` and `Option(T)`. On success, it
evaluates to the unwrapped payload — exactly like a `match` `Ok`/`Some`
binding arm. On failure, it **immediately exits the nearest enclosing
NAMED function** (never a lambda — a lambda has no declared return type
for `bail` to check the failure value against; using `bail` inside one is
**E032**), returning a mapped failure value built from the (optional)
mapper you supply.

Which combination is legal, and what the mapper looks like, depends on
the operand and the enclosing function's declared return type. (The
"error side" column below describes the conceptual error payload each
`Result` carries — never a literal second type argument; `Result` is
always written with exactly one, per §4.)

| Operand | Enclosing return type | Mapper | On failure |
|---|---|---|---|
| `Result(T)`, error side `E_src` | `Result(T2)`, error side `E_target` | optional — bare `bail` passes the error through unchanged; `bail mapper` needs `fn(E_src) -> E_target` | `return Err(e)` or `return Err(mapper(e))` |
| `Option(T)` | `Option(T2)` | none — mapper is never written | `return None` |
| `Option(T)` | `Result(T2)`, error side `E_target` | **mandatory** — `fn() -> E_target` (zero args: `None` carries no payload to pass it) | `return Err(mapper())` |
| `Result(T)`, error side `E_src` | `Option(T2)` | **not supported** — discarding a `Result`'s specific error to fall back to `None` isn't implemented | compile error **E030** |

Four real examples, one per legal row above — each traced to its actual
function and confirmed against the real SDK source (function names in
earlier drafts of this guide that don't exist anywhere in the SDK have
been replaced with the genuine ones):

```leonardo
# Result -> Result, bare bail (same error type on both sides — no mapper needed)
# real: net/rest.leo's parse_routes_yaml, which calls require_string_field
# (itself -> Result(String)) and just propagates its error unchanged
fn parse_routes_yaml(path: String) -> Result(Array(RestRoute))
    ...
    String: path_template = require_string_field(route_entry, "path", i) bail
    ...

# Option -> Option, bare bail (no mapper — both sides are Option)
# real: net/http.leo's parse_status, where find_byte -> Option(Int)
fn parse_status(status_line: String) -> Option(Int)
    Int: sp = find_byte(status_line, 32, 0) bail
    ...

# Option -> Result, mandatory zero-arg mapper
# real: net/http.leo's parse_response_bytes, where find_header_end -> Option(Int)
fn parse_response_bytes(raw: Array(Byte)) -> Result(HttpResponse)
    Int: sep = find_header_end(raw) bail fn() => HttpError("malformed HTTP response (no header terminator)")
    ...

# Result -> Result, mapper with the source error as its one argument
# real: net/http.leo's request, where net.tls.connect_client -> Result(TlsConnection)
fn request(method: String, url: String, headers: String, body: Array(Byte)) -> Result(HttpResponse)
    ...
    TlsConnection: conn = net.tls.connect_client(parts.host, parts.port) bail fn(e: NetError) => HttpError("cannot connect: " + e.message)
    ...
```

Two more rules worth knowing, both discovered the hard way during
implementation (see `docs/leonardo-spec.md` if you want the full story):

- **`bail`'s bare-form `E_src == E_target` isn't actually type-checked**
  — the compiler doesn't track a `Result(T)` single-arg form's error type
  (§4), so it has nothing concrete to compare. In practice this only
  matters if the two error types genuinely differ; the common case
  (propagating the same error type outward) is exactly why the check
  isn't needed. A mapper's *arity* IS checked (zero args for `Option`→
  `Result`, exactly one for `Result`→`Result`) — a wrong arity is **E031**.
- **`bail` can never be used directly as a `return` statement's
  expression.** `return X bail fn() => ...` is **E036**, unconditionally
  — always bind first (`Type: v = X bail ...`), then `return Ok(v)`/
  `return Some(v)`/`return v` explicitly on the next line, exactly like
  every example above does. This is the only pattern the SDK itself uses
  anywhere — there is no shorter form.

#### Combining all four in one function

```leonardo
fn summarize(r: Result(Int)) -> Result(String)
    Int: v = r bail fn(e: String) => "wrapped: " + e
    String: label = when
        v == 0 => "zero"
        v > 100 => "big: " + (v as String)
        _ => "small: " + (v as String)
    return Ok(label)
```

Verified by running: `summarize(Ok(50))` returns `Ok("small: 50")`;
`summarize(Err("boom"))` returns `Err("wrapped: boom")`.

`bail` unwraps `r` (or exits early with a wrapped error), `when` computes
`label` as an ordinary declaration initializer, and the final `return
Ok(label)` is the explicit wrap `bail` itself is never allowed to do
directly.

### `loop` and `break`

There is **no `while` or `for` keyword.** Every loop is `loop` + an
internal exit condition + `break`:

```leonardo
fn sum_to(n: Int) -> Int
    Int: total = 0
    Int: i = 0
    loop
        match i > n
            true => break
            false =>
                total = total + i
                i = i + 1
    return total
```

**There is no `continue` keyword** — confirmed absent from the lexer's
keyword table (only `break` exists). To skip the rest of an iteration,
wrap the remainder of the loop body in a guard `match`, the same way the
`false =>` arm above already wraps "the rest of this iteration":

```leonardo
loop
    match i > n
        true => break
        false => ()
    match i % 2 == 0
        true => ()                # "continue" -- skip to next iteration
        false =>
            total = total + i     # only odd i reach here
    i = i + 1
```

### Exceptions — `exception`, `raise`, `try`/`catch`

```leonardo
exception DivisionByZero
exception InvalidInput

fn safe_div(a: Int, b: Int)
    match b
        0 =>
            raise DivisionByZero()
        _ =>
            return a / b

fn risky_op(x: Int)
    try
        match x
            0 =>
                raise DivisionByZero()
            _ =>
                return x * 2
    catch DivisionByZero()
        return -1
    catch InvalidInput()
        return -2
```

- `exception` declares a new exception type — no fields shown above, but
  it can carry data like an interface's constructor.
- `raise` never accepts modifiers.
- **`exception`/`raise`/`try`/`catch` do NOT cross node boundaries** — an
  unhandled exception in a remotely-executed call ends the body on the
  node that ran it, and the caller's task raises in turn, with a reason
  naming the exception (a `future fn`'s arrives at `.await()` as
  `Err(e: String)`). There is no `RemoteException` type. If you need an
  error the caller can handle across a distributed call, use `Result(T)`
  (§8), not exceptions.
- A **non-`sync`/`local` call made inside a `try` block is a compile
  error** (E019) — the scheduler might run it on a different
  thread/node, and an exception raised there cannot unwind back through
  this `try`. Only `sync`/`local` calls (guaranteed same-thread) are
  allowed inside `try`.

#### A payload with multiple fields — and a real bug to know about

`exception` declares NO fields in the declaration itself — the payload's
shape is only ever written at `raise`/`catch` sites, positionally:

```leonardo
exception InsufficientFunds

sync fn withdraw(balance: Int, amount: Int) -> Int
    match amount > balance
        true  =>
            raise InsufficientFunds(balance, amount)
        false => ()
    return balance - amount
```

Both single- and multi-field payloads catch correctly — verified: `raise
OneField(999)` caught by `catch OneField(v: Int)` binds `v = 999`, and
`raise TwoFields(111, 222)` caught by `catch TwoFields(first: Int,
second: Int)` binds `first = 111` / `second = 222`:

```leonardo
exception TwoFields

sync fn trigger() -> ()
    raise TwoFields(111, 222)
    return ()

try
    trigger()
catch TwoFields(first: Int, second: Int)
    io.console.println("first=" + (first as String) + " second=" + (second as String))
```

(This was a real, previously-confirmed bug in this exact shape — every
bound field silently returned the FIRST raised argument's value, no
compile or runtime error. Root cause: the exception payload ABI
(`runtime/exception.c`'s `leo_exc_get_data`) accepted a `slot` index but
ignored it, backed by a single thread-local scalar rather than a real
array. Fixed by giving each `raise` argument its own slot
(`LEO_EXC_MAX_SLOTS`, `leonardo_runtime.h`) — now genuinely verified with
1-, 2-, and 3-field payloads, including named-variable arguments that
require cloning, mixed scalar/`String` fields, and the pre-existing
string-literal (unowned/static) payload case, with the full `cargo test`
and SDK regression suites passing throughout.)

#### A raised temporary crossing a function boundary — another real bug, now fixed

`raise ExcName(expr)` where `expr` is a freshly-built value (a string
concat, a call result — not a bare named variable), raised inside one
function and caught by a `try`/`catch` in a DIFFERENT function, is now
safe too:

```leonardo
exception FuzzError

sync fn cross_raiser() -> Int
    raise FuzzError("cross" + "raise")
    return 0

sync fn run() -> Int
    Int: result = 0
    try
        result = cross_raiser()
    catch FuzzError(caught: String)
        result = caught.len()
    return result   # verified: returns 10
```

(This used to be a real use-after-free: the payload got silently left
registered in the RAISING function's own frame instead of being detached
into the exception's thread-local payload slot, so it was freed by
ordinary frame teardown during `leo_exc_pop`'s unwind — before the
`catch` clause read it. Same-function `raise`/`catch` was never affected
(no function-call boundary to detach across), which is why this went
unnoticed until a random-program fuzzer found it. Fixed in `gen_raise_
arg_encode`, `compiler/src/codegen.rs` — see `docs/ownership.md`/
`docs/status.md` for the full writeup.)

---

## 8. Error handling — `Result` vs `exception`

| Mechanism | Semantics | Crosses nodes? |
|---|---|---|
| `Result(T)` | expected error, caller decides how to handle | **yes** — it's an ordinary value |
| `exception`/`raise` | unrecoverable programming error, aborts the task | **no** — like a panic |

**Default to `Result(T)`** for anything a caller might reasonably want
to inspect and recover from (parse failures, not-found, network errors,
validation). Reserve `exception` for genuine invariant violations
(assertion failures, "this should never happen"). This is not a style
preference — it's the only mechanism that actually works across a
distributed call boundary.

---

## 9. `type` vs `interface`

| | Fields | Behavior | Field visibility |
|---|---|---|---|
| `type` | scalars only | none (no methods) | public |
| `interface` | scalars + fn + lambda + stream | yes | **private** |

```leonardo
# type — a plain record. No methods. Fields are public and directly readable.
type Point(x: Int, y: Int)

fn distance(p: Point) -> Float
    return ((p.x * p.x + p.y * p.y) as Float).sqrt()

# interface — encapsulated, has behavior, fields are PRIVATE
interface User
    String: name
    Int: age

    fn greet() -> String
        return "Hello, " + name

    fn birthday()
        age = age + 1
        return ()
```

Rules that are easy to get wrong:

1. **Interface fields are never accessible from outside the interface's
   own methods** — no `user.age` from calling code, ever. Expose a
   getter method instead.
2. **An interface must be declared and implemented in the same module** —
   no cross-module abstract interfaces.
3. **Constructors are either fully positional or fully named — never
   mixed**, and named resolution is genuinely by name, not by write
   order:
   ```leonardo
   User("Alice", 30)                          # positional
   User(name: "Alice", age: 30)                # named
   User(age: 30, name: "Alice")                # identical to the line above
   User(age: 30, name: "Alice", name: "Bob")   # compile error — duplicate field
   User(name: "Alice")                         # compile error — missing field
   User(name: "Alice", nickname: "Al")         # compile error — unknown field
   ```
4. **Generic interfaces** are declared with a type parameter list and
   monomorphized per concrete instantiation — see "Generic interfaces"
   just below.
5. **`private construct`** restricts an interface's constructor to
   same-module callers only (E024 if violated from another module) —
   used for types like `TcpConnection` where external code should never
   be able to synthesize a raw handle by hand.
6. **`type` has no generics — only `interface` does.** Confirmed at the
   AST level: `TypeDecl` (the struct backing `type` declarations) has only
   `name` and `fields`, no type-parameter list at all, unlike
   `InterfaceDecl`. There is no syntax for `type Box(T)(value: T)` or any
   equivalent — if you need a generic container/record, it must be an
   `interface`, even if it has no methods beyond a getter.
7. **`==` on a `type` or `interface` value compares by value, through
   its getters, never by address** — see §10's ownership-guidance point 6
   for the rules. Two independently-constructed values with equal fields
   ARE `==`.
8. **`type`/`interface` are private to their declaring module by
   default, same as `fn`** — `public type Foo(...)`/`public interface
   Foo` for cross-module use; referencing a non-`public` one by name from
   another module (parameter/return/field type, or nested in a generic
   argument like `Array(Foo)`) is **E044**, a compile error. This is
   independent of item 5 above (`private construct`): that only gates
   `Foo(...)` construction, not whether the NAME can be referenced —
   `public interface Session` with `private construct` is nameable from
   anywhere but constructible only inside its own module; a plain
   (non-`public`) `interface Session` isn't nameable from another module
   at all, `private construct` or not.

### Generic interfaces

```leonardo
public interface Box(T)
    T: value

    public sync fn get() -> T
        return value

    public sync fn set(new_val: T)
        value = new_val
        return ()

Box(Int): a = Box(value: 42)         # T = Int
Box(String): s = Box(value: "hi")    # T = String
```

The **declared type on the left drives inference** — `Box(value: 42)`
alone is not enough information for the compiler; it needs the `Box(Int):`
(or a function's declared `-> Box(Int)` return type) to know which
concrete instantiation to generate.

### Structural conformance

```leonardo
interface Foldable(T)
    fn fold(acc: T, f: fn(T, T) -> T) -> T

fn sum_all(c: Foldable(Int)) -> Int
    return c.fold(0, fn(a, b) => a + b)
```

Any type with a matching `fold` method satisfies `Foldable(Int)` — no
explicit "implements" declaration needed (Go-style structural typing).

---

## 10. The ownership model — read this before writing anything with `type`/`interface`/`Array`/`String`

This is the single most consequential section for generating code that
doesn't crash or leak. Leonardo has automatic memory management with
**single ownership, no garbage collector, and no reference counting
exposed to the programmer** — the compiler tracks, at compile time, which
scope owns each heap value and frees it exactly once when that scope
ends. Getting the mental model right means never having to think about
`free()`; getting it wrong (in ways the compiler can't always catch, e.g.
via subtle aliasing assumptions in hand-written logic) can produce
use-after-free or leaks — but this only really bites the *compiler's own
codegen*, not your Leonardo source: **as an application author, you never
call anything like `free`/`retain`/`release` yourself — it's all
implicit.** What you DO need to get right is which of the four rules
below applies to a given assignment/argument/return, because it changes
*whether the value is safe to keep using after this point*.

### The one-page summary

- **The scope that constructs a value owns it.** A `type`/`interface`
  constructor call, a string concatenation, an array literal — whatever
  scope executes that expression is the owner and is responsible (fully
  automatically) for freeing it when the scope ends, unless ownership
  moves out.
- **A plain assignment (`b = a`) is an alias, never a copy — for EVERY
  heap type, not just `interface`.** `a` and `b` now point at the same
  underlying value. This includes `Array(T)`: **confirmed by compiling
  and running** `Array(Int): a=[1,2,3]; Array(Int): b=a; b.append(4)` —
  afterward `a.len() == b.len() == 4`; mutating `b` mutated `a` too,
  because they're the same object. `String` has the identical aliasing
  rule at the memory-model level, but it's unobservable in practice: every
  `String` operation (`+`, `.substring()`, etc.) is purely functional and
  builds a new value rather than mutating in place, so there is no
  operation that could ever expose the sharing.
- **`return` transfers ownership out of the function.** The returned
  value is no longer the function's responsibility; the caller's scope
  becomes the owner.
- **Constructor arguments and `Option`/`Result` box construction are
  CLONED, not moved**, for any argument that isn't provably a fresh,
  just-constructed value. This means:
  ```leonardo
  String: s = "hello"
  Wrapper: w1 = Wrapper(inner: s)   # s is CLONED into w1
  Wrapper: w2 = Wrapper(inner: s)   # s is cloned AGAIN into w2 — safe, independent copies
  io.console.println(s)             # s is still valid here — it was never moved
  ```
  You do not need to reason about "did constructing w1 consume s" —
  it didn't. This differs from Rust's move semantics; don't assume
  Rust-like consumption when writing Leonardo.
- **`match` on `Option`/`Result` is non-consuming** by default — the
  bound value inside a matched arm is a fresh binding, the original
  scrutinee is unaffected. You can match the same value more than once.
- **A field write (`self.field = x`) inside an interface method** follows
  the same "old value released, new value's ownership recorded" logic
  automatically — you never manually release the old field value.

### Practical guidance for generating correct code

1. **Prefer passing by plain reference (just use the variable name)** over
   manually cloning — the compiler already clones where needed per the
   constructor-argument rule above. Don't write your own
   `.clone()`-equivalent calls defensively; Leonardo has no such method to
   call in the first place for most types (String/Array/interfaces don't
   expose a public `.clone()` — cloning happens automatically at the
   specific points listed above, not on demand).
2. **A `type`/`interface` field that references itself or another
   instance of the same/related type can be given an uninitialized/
   never-assigned local as a constructor argument** — there is no `null`
   literal in Leonardo (`null` is not a keyword — writing it is an
   undefined-identifier error, E010), so the only way to produce this
   state at all is to declare a variable without an initializer (`Node:
   uninitialized`, no `=`) and pass that variable as a constructor
   argument. **This constructs fine and the field genuinely reads as a
   safe null** — re-verified directly on a freshly rebuilt compiler and
   runtime: both a self-referential case (`type Node(value: Int, next:
   Node)`, `Node(1, uninitialized)`) and a non-self-referential case
   (`type Inner(v: Int); type Outer(label: String, inner: Inner)`,
   `Outer("x", uninitialized)`) — `type` and `interface` alike — complete
   normally with no crash.
   (An earlier revision of this document claimed the opposite — that this
   pattern crashes the runtime. That finding does not reproduce on a
   properly rebuilt compiler/runtime; the earlier session that found it
   was, in fact, testing against a stale pre-existing binary that
   predated that session's own from-scratch rebuild — the exact "stale
   build produces misleading results" trap this project's own `CLAUDE.md`
   separately documents. Corrected here after re-verifying on a clean
   build. Leonardo's own clone machinery treats a null field as "clone to
   null," matching how you'd expect an empty/absent link in a linked
   structure to behave — see `docs/ownership.md` if you want the exact
   mechanism.)
3. **`Array(T).append()` mutates in place and returns `()`** — it is
   **not** functional-style, and its return value is `Unit`, not a new
   array. This is the opposite of what the name might suggest by analogy
   with Rust/JS immutable-collection APIs — get it backwards and you'll
   write `Array(Int): b = a.append(4)`, which is a real bug (`b` is
   `()`/void, not an array). Every real usage in this codebase calls it
   as a bare statement:
   ```leonardo
   Array(Int): a = [1, 2, 3]
   a.append(4)              # mutates a in place — a is now [1, 2, 3, 4]
   ```
   `.concat(other)`, by contrast, returns a new array — the two methods
   are NOT interchangeable. Both the receiver and the argument are left
   as they were, for every element type, and `a + b` is the same:
   ```leonardo
   Array(Int): a = [1, 2, 3]
   Array(Int): b = a.concat([4, 5])   # b is [1, 2, 3, 4, 5]; a is unchanged

   Array(Signal): log = [Signal("zona", "NoLo")]
   Array(Signal): log2 = log.concat([Signal("budget", "300000")])
   # log2 has 2 elements; log still has its 1
   ```
   The result's elements are copies of a named array's (records,
   interfaces, `Option`, `Result`, `String`, nested arrays), so changing
   one of them changes neither operand. An operand built in place
   (`[Signal(..)]`, a call's result) is moved, not copied: it costs
   nothing. (Until 0.7.2 concat emptied a named operand of records,
   interfaces, `Option` or `Result`, and the argument for every
   non-scalar type, silently.)
   String concatenation (`+`) is genuinely functional — it always builds
   a new string and never mutates either operand, matching ordinary
   value semantics.
4. **`Promise(T)` (from `future fn`, §11) is a call-site handle, not the
   real value** — you must `.await()` it before doing anything with the
   actual `T`. A `future fn`'s result that is never `.await()`'d anywhere
   in the calling function is flagged (E023) as a real bug: the work may
   still be running or its result silently discarded.
5. **`do <label>` blocks** (§11) capture outer variables by reference for
   reading, but returning a captured variable directly from inside a `do`
   block clones it first automatically — you don't need to do anything
   special, just know that the do-block's own thread doesn't share the
   same frame as the caller.
6. **`==`/`!=` compare by value, never by address**
   (docs/equality-design.md, spec "Equality"). `String` by content;
   `Array`/`Option` element by element and payload by payload; a `type`
   by all its fields; an `interface` by its **getters**: for a field `x`,
   the method `get_x()` whose body is exactly `return x` (same type). A
   field with no such getter is private and not compared; a `get_x` that
   computes is skipped (warning W006); plain `get` is not a getter.
   - `a == b` needs every getter of `a`'s type to exist in `b`'s type
     (same name, same type) and to answer the same: G(A) ⊆ G(B). Between
     two values of the same type that is ordinary equality; between
     different types it is directional (W005 says so, or says "always
     false"). No getter in common, or none at all, is E057.
   - Two names for the same object are equal at once; a value
     deserialized from another node is equal to the original.
   - `Result` has no `==` (E011: its error type isn't known statically);
     `match` it with `Ok(== v)`/`Err(== e)` arms, or test it in a `when`
     guard: `r is Ok(== v) => ...` (`is` is only legal in a `when` guard,
     E034 — `Bool: b = r is Ok(v)` doesn't compile).
   - `match x` with an arm `== expr` compares (a bare name in an arm is
     always a NEW binding, never a comparison); such a `match` needs a
     `_`/name arm too (E058).
   - `--suppress-interface-warning` silences W005/W006; `--strict` makes
     them errors and wins over that flag.
7. **Ordinary lambda closures capture by value, not by reference — the
   opposite of `do` blocks.** A lambda can read an outer scalar, but
   mutating it inside the lambda body never writes back and doesn't even
   persist across separate calls to the same lambda. See "Lambda closure
   capture" in §6 for the full, verified example — this is one of the
   easiest ways to write confidently-wrong-looking-right code in this
   language.

If you find yourself wanting to reason about *exact* free/adopt/clone
mechanics at the codegen level (e.g. you're modifying the compiler itself,
not writing a Leonardo application), see `docs/ownership.md` — this
section is the application-author-level summary; that file is the
compiler-maintainer-level contract.

---

## 11. Concurrency & distribution

- **Default and `local` calls**: the scheduler decides the node
  (default) or pins to the caller's own node (`local`) — either way, the
  call still blocks the caller until it returns. This is the "invisible
  distribution" story: you write sequential code, the runtime places the
  work.
- **`sync` calls**: same thread as the caller, no scheduling decision at
  all — use for tight, cheap, definitely-local logic (getters, small pure
  computations, anything inside a `try` block).
- **`future fn`**: the call returns *immediately* with a `Promise(T)`
  handle; the actual work runs concurrently on this node's worker pool
  (today both `future fn` and `future local fn` run locally; the spec
  lets the scheduler place a plain `future fn` elsewhere later, so write
  it as §11 "Where code runs" says). Get the real value with `.await()`,
  which returns `Result(T)`. For agents and other I/O fan-out, see
  "Agents: concurrent model calls" below:
  ```leonardo
  future fn compute(base: Int) -> Int
      # ... expensive work ...
      return base * 2

  fn run() -> ()
      Promise(Int): p = compute(21)
      # ... other work can happen here, concurrently with compute() ...
      Int: result = p.await()
      return ()
  ```
- **`do <label>` blocks** — structured concurrency, multiple blocks
  running concurrently with each other and with the rest of the function,
  each independently `.await()`-able:
  ```leonardo
  fn demo() -> Int
      do left
          Int: sum = 0
          Int: i = 0
          loop
              match i > 100
                  true => break
                  false =>
                      sum = sum + i
                      i = i + 1
          return sum
      do right
          Int: product = 1
          Int: i = 1
          loop
              match i > 10
                  true => break
                  false =>
                      product = product * i
                      i = i + 1
          return product
      Int: a = left.await()
      Int: b = right.await()
      return a + b
  ```
  Restrictions (compile-time checked, enforced not just documented) map
  to seven distinct error codes — confirmed against `typeck.rs`'s own
  checks, which is one more real cause than "borrow-window conflicts"
  suggests as a single bucket, since it's actually two:
  - **E037** — two *sibling* `do` blocks both touch the same captured
    variable while both are still open (neither has `.await()`'d yet).
  - **E038** — an ordinary statement, between a `do` block's declaration
    and its own `.await()`, touches a variable that block already
    captured — the statement is inside the still-open borrow window.
  - **E039** — illegal nesting: a `do` block directly inside another
    `do` block's body.
  - **E040** — `.await()` used *inside* a `do` block's own body (on
    anything) — the run-to-completion fiber model requires a `do` block
    to never suspend itself.
  - **E041** — blocking I/O called directly inside a `do` block's body
    (a fixed, syntactically-recognized denylist).
  - **E042** — an unhandled `raise` reaching a `do` block's own edge
    (not caught by a `try`/`catch` inside that same block).
  - **E043** — the block's own stack budget (1024 bytes) exceeded.
- **Streams** — for ongoing, multi-value async data flow (as opposed to a
  single deferred result):
  ```leonardo
  stream events(String)

  fn producer()
      events.push("first")
      events.push("second")
      return ()

  fn consumer()
      Cursor(String): c = events.subscribe()
      String: v = c.read()
      return ()
  ```
  Streams are declared at module level (or inline inside a function via
  `stream name(T)`), written with `.push()`, read via a `Cursor(T)`
  obtained from `.subscribe()`.

### Agents: concurrent model calls with `future fn`

An agent spends most of its time waiting on model calls. When two calls
don't depend on each other, start both and wait once: the step takes as
long as the slower call, not the sum. `future fn` is the tool for this
(a `do` block is not: blocking I/O inside one is E041).

The examples below are `tests/sdk_agent_future_test.leo`, verbatim,
which runs them against a fake local model server.

The shared call, bounded with a timeout:

```leonardo
public type LlmError(message: String)

# One bounded model call. `future` lets a caller start several at once.
future fn ask_model(url: String, body: String, timeout_ms: Int) -> Result(String)
    HttpResponse: resp = net.http.request_with_timeout("POST", url, "Content-Type: application/json\r\n", core.bytes.from_string(body), timeout_ms) bail fn(e: HttpError) => LlmError(e.message)
    return when
        resp.status == 200 => Ok(core.bytes.to_string(resp.body))
        _ => Err(LlmError("model answered " + (resp.status as String)))

# `.await()` adds a Result of its own: a `future fn` returning Result(T)
# awaits to Result(Result(T)).
fn text_or(r: Result(Result(String)), fallback: String) -> String
    match r
        Ok(inner) =>
            match inner
                Ok(text) => return text
                Err(e: LlmError) => return fallback
        Err(_) => return fallback
```

**Example 1: two independent calls in parallel** (extract facts and draft
the reply from the same user message):

```leonardo
type Turn(facts: String, reply: String)

fn turn(url: String, extract_body: String, reply_body: String) -> Turn
    # Both calls start here; the turn takes as long as the slower one.
    Promise(Result(String)): facts = ask_model(url, extract_body, 20000)
    Promise(Result(String)): reply = ask_model(url, reply_body, 20000)
    return Turn(text_or(facts.await(), "{}"), text_or(reply.await(), "Scusa, puoi ripetere?"))
```

**Example 2: a list of calls, at most `batch` in flight** (score every
listing, summarize every document). Each call in flight holds a worker
thread blocked in the network, and the pool grows to cover them; batching
keeps that bounded and stays polite to the model server:

```leonardo
fn ask_all(url: String, bodies: Array(String), batch: Int) -> Array(String)
    Array(String): out = []
    Int: lo = 0
    loop
        match lo >= bodies.len()
            true => break
            false => ()
        Array(Promise(Result(String))): ps = []
        Int: i = lo
        loop
            match i >= bodies.len() or i >= lo + batch
                true => break
                false => ()
            ps.append(ask_model(url, bodies.get(i), 20000))
            i = i + 1
        Int: j = 0
        loop
            match j >= ps.len()
                true => break
                false => ()
            out.append(text_or(ps.get(j).await(), ""))
            j = j + 1
        lo = i
    return out
```

Results come back in the order of `bodies`, whatever order the calls
finish in. (`start` is a keyword, hence `lo`.)

**Example 3: fire and forget** (logging, metrics). A `-> ()` future needs
no `.await()`; `local` keeps it on this machine because the file is here:

```leonardo
future local fn log_event(path: String, line: String) -> ()
    match os.fs.open_append(path)
        Ok(f) =>
            f.write_bytes(core.bytes.from_string(line + "\n"))
            f.close()
        Err(_) => ()
    return ()
```

Rules that matter for agents:

- **`.await()` returns `Result(T)`.** A `future fn` that returns
  `Result(R)` awaits to `Result(Result(R))`; unwrap both layers (as
  `text_or` does) instead of assuming the inner value.
- **Every non-`()` Promise must be awaited** in the same function (E023).
  Await each one once; a second `.await()` on the same Promise aborts.
- **An exception inside a `future fn` becomes `Err` at `.await()`.**
  One the body doesn't catch itself (a `raise`, or `IndexOutOfBounds`
  from `.get(i)`) ends only that task; `.await()` returns `Err` with a
  `String` such as `"future fn raised IndexOutOfBounds: index 10 out of
  range for array of length 3"`, and the rest of the agent keeps
  running. Log that message; for errors the caller should act on (a 429
  to retry, a 401 to stop), return a `Result` with a typed error, as
  `ask_model` does, rather than parsing it. (Two runtime signals
  are not turned into `Err`: a fence, when the task lost its lease, and
  an unhandled `Interrupted` outcome, which still ends the program with
  its trail.)
- **Order is not guaranteed** between concurrent futures. Two futures
  that append to the same file or mutate the same object race; give each
  its own data and combine after the awaits.
- **Pass configuration in.** A future runs on another thread, and a plain
  `future fn` may later run on another node: read env vars, key files and
  prompts once in the caller and pass them as parameters (§11 "Where code
  runs"). Pin machine-local work with `future local fn`.
- **Fire-and-forget work still finishes at a normal exit** (the scheduler
  drains its queue on shutdown), but not if the program aborts.
- A `future fn` from another module is awaited the same way:
  `llm.ask_model(url, body, 20000).await()` (fixed 2026-10-12; before
  that only `Promise(T): p = llm.ask_model(...)` then `p.await()` worked).

### Agents: declaring one — `ai module`, `agent`, tools, result

An **agent** is a function whose body a model carries out. You give it a
role (`instructions`), a prompt, the **tools** the model may call, and a
**result variable** the model assigns when it is done; the compiler turns
it into ordinary functions (a typed dispatcher, the JSON Schemas the model
sees) and `ai.core`'s loop does the rest. Full rules: spec "Agents";
design and reasons: `docs/agent-design.md`. **On 0.6 today** an agent
runs on an AI node (a node started with `--enable-ai --ai-config=<file>`,
which never calls `run()`), against the scripted test driver; the program
calls it from a regular node in the same cluster. Persistent agents
(`keep alive`), `state` and streaming work.

The example is `tests/agents/tools/`, verbatim (run by
`tests/run_agent_tests.sh`). The tools it calls:

```leonardo
module agents_test.orders

public type Order(id: Int, state: String)
public type OrderError(code: Int, reason: String)

public fn order_status(customer_id: String, order_id: Int) -> Result(Order)
    match order_id == 13
        true => return Err(OrderError(404, "no order 13"))
        false => return Ok(Order(order_id, "shipped to " + customer_id))

public fn refund(customer_id: String, order_id: Int) -> Result(Int)
    match order_id == 7
        true => return Err("order 7 already refunded")
        false => return Ok(order_id * 10)

public fn recent(customer_id: String, limit: Int) -> Option(Array(Order))
    match limit > 0
        true => return Some([Order(1, "new")])
        false => return None
```

The agent, in its `ai module`:

```leonardo
ai module agents_test.tools model "test-model"

import agents_test.orders as orders
import io.console

# The reply to the customer.
# field: text  what to tell the customer
type Answer(text: String, escalate: Bool)

fn note(customer_id: String, topic: String) -> Option(String)
    match topic == ""
        true => return None
        false => return Some(customer_id + " asked about " + topic)

# Answers questions about orders.
agent Support(customer_id: String, question: String) -> Result(Answer)
    instructions
        "You are a support assistant. "
        "Be brief."
    max_steps 6
    result answer: Answer
    tools
        # One order's state.
        # param: order_id  the order's number
        status = orders.order_status(customer_id: customer_id) bail
        refund = orders.refund(customer_id: customer_id) retry
        recent = fn(limit: Int) => orders.recent(customer_id, limit) otherwise []
        note = note(customer_id: customer_id) retry
    "Customer {customer_id} asks: {question}"
```

Rules that matter when you write one:

- **Only in an `ai module`** (`ai module <path> model "<name>"`), which
  names the model once. Ordinary functions may live there too.
- **Sections in order, then the prompt:** `instructions` (required),
  `max_steps`/`max_tokens`/`timeout_ms` (integer literals), `parallel_calls`,
  `result name: T` (required, `T` is the `T` of `-> Result(T)`), `state`,
  `init`, `tools`; the prompt is the last string lines (required).
- **A tool is `[name =] target failure`.** The target: a function of this
  module, a `public` function of an imported module (by its path, aliases
  work), an agent with the same model, or a lambda with typed parameters.
  `f(p: value)` binds `p`; the model supplies the other parameters and
  never sees the bound ones. The tool must return `Option(T)` or
  `Result(T)`, and the entry ends with what a failure does:
  - `bail`: the agent stops, `Err(AgentError("tool_failed", "tool 'status'
    failed: <its error>"))`;
  - `retry`: the model sees the error and may try again (each attempt is a
    step, so `max_steps` bounds it);
  - `otherwise v`: the model sees `v` as a normal result.
- **The model reads the tool's error as text:** a `String` error is the
  text, a record its JSON, an error passed on from another call "it
  returned an error", `None` "it returned nothing". So give tools whose
  failures the model should understand a `String` or a record error built
  in their own body.
- **Doc comments are the model's documentation.** The comment above the
  agent describes it to callers and to an agent that uses it as a tool;
  above a tool entry it is the tool's description, with `# param: name
  text` lines; above the result's record, `# field: name text` lines.
  `instructions` speak to the agent's own model.
- **Templates:** `{param}`, `{param.field}`, `{CONST}`; a non-`String`
  value is written as its JSON; `{answer}` (the result variable) writes
  its name; `{{`/`}}` are braces. Instructions may name only `const`s.
- **Everything that crosses travels as JSON:** parameters, the result,
  tool parameters and results must be scalars, `Array`, `Option`,
  `JsonValue` or records of these (E066).
- **`init`** runs once when the agent is created and returns a `String`,
  the opening context the model reads; a `bail` in it or an `Err` makes
  the call `Err` of kind `init_failed`.
- **A long prompt can live in a prompts file:** `ai module ... prompts
  "app.prompts.json"`, a JSON object keyed by agent name with
  `"instructions"` and/or `"task"` (a string or an array of lines).
- **Calling it:** `match Support("c1", "where is 42?")` → `Ok(a: Answer)`
  or `Err(e: AgentError)` with `e.kind` one of `tool_failed`, `max_steps`,
  `budget`, `timeout`, `init_failed`, `not_announced` (spec "Calling an
  agent"). With no AI node in the cluster the call raises
  `LLMNodeNotAvailable`; if the AI node running a call dies, the call
  starts again on another one. A node's `run()` starts before it has
  joined: call `ai.core.wait_for("app.Support", 60000)` first.
- **A single generation, no agent:** `ai.core.prompt(text, "gemma-3-4b")`
  → `Result(String)`, on an AI node that runs that model (spec "Basic
  prompting").
- **A conversation: `keep alive`.** `PersistentAgent(Support): a =
  Support("c1", "Hi") keep alive bail` creates the agent on an AI node
  and runs its first turn; `a.prompt("Where is it?", [])` is the next
  turn of the same conversation, returning the agent's own `Result`;
  `a.close()` ends it. `a.prompt_tokens(text, values)` is a turn whose
  `String` answer streams, like `Support.tokens` below (`node_lost` if
  its AI node dies, even before the first token); `a.forget_last()` →
  `Result(Bool)` takes the last prompt's turn back, state and
  conversation (`Ok(false)`: nothing to take back). `state` variables
  keep their values across the turns. The handle goes through JSON (`a as JsonValue`) to be kept in an
  HTTP session; an idle agent is evicted (`Err` kind `evicted`), and a
  lost AI node raises `LLMNodeNotAvailable` (spec "Persistent agents").
- **Streaming: `Support.tokens(args)`** → `Stream(Result(String))` for an
  agent whose result is a `String`: `Ok(token)` per piece, a last
  `Err(AgentError)` if it failed (kind `node_lost` if its AI node died
  mid-answer), then the close. Return it from a `callable` and the REST
  gateway serves it as Server-Sent Events (`token`/`error`/`done`).
  `ai.core.prompt_tokens(text, model)` streams basic prompting (spec
  "Streaming").

**Testing it** with the scripted driver: a JSON script says which calls
the "model" makes, and checks what the agent sent (`expect_task`,
`expect_fed`, ...). Part of `tests/agents/tools/script.json`, one run per
call of `Support` (the first: the status of order 42, then the answer;
the third: a refund that fails, a retry, then the answer):

```json
{"agents_test.tools.Support": [
  [{"expect_task": "Customer c1 asks: where is 42?", "call": "status", "args": {"order_id": 42}},
   {"expect_fed": "status returned: {\"id\":42,\"state\":\"shipped to c1\"}",
    "call": "answer", "args": {"text": "It shipped.", "escalate": false}}],
  [{"call": "status", "args": {"order_id": 13}}],
  [{"call": "refund", "args": {"order_id": 7}},
   {"expect_fed": "refund failed: order 7 already refunded", "call": "refund", "args": {"order_id": 8}},
   {"expect_fed": "refund returned: 80", "call": "answer", "args": {"text": "Refunded 8.", "escalate": false}}]
]}
```

How to run a test, and every script key: spec "Testing an agent".

### Where code runs — write single-node code that stays correct on a cluster

A program written and tested on one machine keeps working when nodes are
added, but only if it respects these rules. They follow from how the
compiler decides what may move.

- **Only a bare `public fn` can run on another node**, and only when
  every parameter and the return type can be serialized (scalars,
  `String`, `Array`, `Option`, `Result`, `type`, `interface` fields).
  Everything else runs on the caller's node: module-private `fn`,
  `protected fn`, `local`, `sync`, and any fn with a fn-typed parameter
  (a lambda can't be sent). So module-private helpers are always local;
  `public` is the decision "this may move."
- **Anything a placeable fn reads from its machine comes from the node
  it runs on**: environment variables, files (prompts, key files,
  config), the clock, local logs, a local database file. On one node
  that is invisible; on two it silently reads another machine's copy, or
  nothing. Read such things once at the entry point and pass them as
  parameters, or mark the fn `public local fn` to pin it to the caller.
- **Writes to local files from a placeable fn land on the node that ran
  it.** A session log or SQLite file must be written by a `local` fn (or
  by the caller after the call returns), not from inside work the
  scheduler may move.
- **Arguments are copies when the call is remote.** A non-`const`
  interface argument is written back to the caller's object at return;
  a `const` one is not. Don't rely on side effects on shared objects
  other than through the return value or write-back.
- **Network calls to other services need an explicit timeout**
  (`net.http.request_with_timeout`, §13.13), and only idempotent calls
  should be retried: a retry after a timeout may repeat a request the
  other side already processed.

### Style — idiomatic, efficient Leonardo

- **Side effects are statements.** A helper that only prints or writes
  returns `()` and is called on its own line; don't make it return `Int`
  just to bind the result (`Int: w = say(...)`). A `-> ()` call is a
  valid `when`/`match` arm too:
  ```leonardo
  fn say(text: String) -> ()
      io.console.println(text)
      return ()

  fn emit(kind: String, text: String) -> ()
      match kind
          "giulia" => say("Giulia: " + text)
          "opzioni" => say("[" + text + "]")
          _ => ()
      return ()
  ```
- **Recursion costs stack and is not tail-call optimized.** Recursion
  depth equals input length, so a recursive walk over a list read from a
  user, a file or the network can overflow. Prefer `loop` or the Array
  methods (`.map`, `.filter`, `.fold`, `.find`, `.foreach`).
- **Build arrays with `append`, not recursive `concat`.** `concat`
  copies; building a list by `concat` in recursion or a loop is O(n²).
  Start from `[]` and `append` in a loop, or use `map`/`filter`.
- **Compare records with `==`**, not field by field (§10 item 6).
- **Build JSON with `core.json.escape_string` for every string value**
  you insert (`"{\"q\":\"" + core.json.escape_string(q) + "\"}"`); never
  concatenate raw user text into JSON. Parse responses with
  `core.json.parse`.

---

## 12. FFI — calling C from Leonardo (rare in application code)

You will almost never need this when writing ordinary Leonardo
applications — it exists for extending the SDK itself with genuine
syscalls Leonardo can't do natively (sockets, files, clocks). If you do
need it:

```leonardo
extern fn leo_malloc_typed(size: Int, free_fn: fn(*()) -> ()) -> *()
extern fn leo_free(p: *()) -> ()
```

A bare `extern fn` (above) resolves against a symbol already linked into
the fixed runtime binary. To pull in a genuine third-party C library
instead, name it on the `extern` block itself — every `fn` declared
inside resolves against that library, not the runtime binary:

```leonardo
extern "system:libcurl.so.4"
    fn curl_easy_init() -> *()
    fn curl_easy_perform(handle: *()) -> Int

extern "bundled:libllama.so"
    fn llama_load_model(path: *CChar) -> *()
```

- `"system:<name>"` — resolved with `dlopen(name, RTLD_GLOBAL)` from the
  OS's standard library search path at load time (same category as
  `libssl`/`libcrypto`, already OS-provided, never vendored).
- `"bundled:<name>"` — the library's bytes travel inside the package zip
  (`native/<name>`), supplied at build time with
  `leonardo-c build --native-lib=<path-on-disk>=<declared-name>`, and
  `dlopen`'d (memfd, same mechanism as bundled `.so` modules) when the
  package loads — no dependency on the target machine already having it
  installed.
- Every named-library dependency is recorded in the package manifest's
  `native_deps: [{mode, name}, ...]`, and `runner.c` loads them before
  the package's own modules so the `extern fn` symbols resolve. See
  `docs/cli-reference.md` for the `--native-lib` build flag.

- `*T` is a C-style typed pointer (`*Point`), `*()`  is an opaque `void*`.
  `&var` takes an address in expression position.
- `*T` types are **not serializable and not distributable** — the
  typechecker rejects them in `public`/non-`sync` function signatures
  (E018). Confine them to `sync`/`local` functions and internal `type`/
  `interface` wrappers that expose a typed API to the rest of the
  program.
- C-ABI-width scalar types (`CChar`/`CShort`/`CInt`/`CLong`/`CSizeT`/
  `CFloat`/`CDouble`) exist for exact-width interop with real C APIs —
  `Int`/`Float` are always 64-bit and do NOT implicitly convert; use
  `.to_c_int()`/`.to_c_long()`/etc. and the inverse `CInt.to_int()`/etc.
  explicitly. Like `*T`, these are rejected in non-`sync`/`local`,
  non-FFI signatures and as `type`/`interface` fields.
- **Principle**: "Leonardo first, C only if irreducible." Never reach for
  FFI to implement something that's pure computation (parsing,
  formatting, data structures, protocol logic) — only for genuine syscall
  boundaries. If you think you need a C shim for something computational,
  you're almost certainly missing a language/SDK primitive instead —
  check the SDK map below before writing any FFI code.

---

## 13. Standard library — full reference

Import by full dotted path. **Almost everything below is pure Leonardo
source** — `core.json`, `core.math`, `core.strings`, `core.regex`,
`crypto.hashing`, every `core.datatype.*` container, and the entire
cluster/driver layer are ordinary `.leo` files you can open and read
directly in `sdk/`; only the thin `runtime.core.ffi.*` wrappers around
actual OS syscalls (sockets, files, processes, clocks, TLS, zlib) are
backed by C. **Almost every function is `sync`** — pure, deterministic,
single-thread-only logic has no business being a distribution candidate,
so you won't see the scheduler try to place a `Vector.push()` call on
another node; §13.16 (`global` variables / `remote_call`) is the one
place this changes.

**Generic containers take their comparator/hasher as an inline lambda,
not a named function reference** — this is not a style preference:

```leonardo
# Do this:
SortedArray(Int): sa = SortedArray(fn(a: Int, b: Int) => a - b, [])

# NOT this — compiles, but crashes the first time the comparator actually
# runs:
sync fn my_cmp(a: Int, b: Int) -> Int
    return a - b
SortedArray(Int): sa = SortedArray(my_cmp, [])   # DON'T
```

Every constructor below that takes a comparator/hasher shows the correct
inline-lambda form — always write it that way, never a bare function
reference.

**`Result` vs `exception` throughout the SDK** follows the language rule
consistently: `Result(T)`/`Option(T)` for anything a caller should
reasonably handle (file not found, malformed input, host unreachable);
`exception` for a caller bug (index out of range, `sqrt(-1)`, a
malformed comparator). See the table at the end of this section.

### 13.1 `core.bytes` — `String` ⇄ `Array(Byte)`

The one place raw bytes and text meet.

```leonardo
import core.bytes

Array(Byte): raw = core.bytes.from_string("hello")
String: back = core.bytes.to_string(raw)
```

| Function | Signature | Notes |
|---|---|---|
| `from_string(s)` | `String -> Array(Byte)` | |
| `to_string(b)` | `Array(Byte) -> String` | |
| `is_digit(b)` | `Int -> Bool` | `sync`. `b` is a byte value (e.g. from `.byte_at(i)`); true for ASCII `'0'`–`'9'` (48–57). |

### 13.2 `core.strings` — string toolkit

Every function here is a top-level `core.strings.*` call — `String`
itself only has the four builtin methods from §4. ASCII-only by design:
`to_upper`/`to_lower`/`reverse` operate byte-wise and will corrupt
multi-byte UTF-8 sequences.

```leonardo
import core.strings

Bool: yes = core.strings.starts_with("hello world", "hello")     # true
String: t = core.strings.trim("  padded  ")                       # "padded"
Array(String): words = core.strings.split_whitespace("a  b\tc")   # ["a", "b", "c"]
String: msg = core.strings.format("{} is {} years old", ["Ada", "36"])
```

**Search**

| Function | Signature | Notes |
|---|---|---|
| `is_empty(s)` | `String -> Bool` | |
| `char_at(s, i)` | `(String, Int) -> String` | Single-byte "character" as a 1-length string |
| `starts_with(s, prefix)` / `ends_with(s, suffix)` | `(String, String) -> Bool` | |
| `contains(s, needle)` | `(String, String) -> Bool` | Empty needle always matches |
| `index_of(s, needle)` / `index_of_from(s, needle, from)` | `-> Option(Int)` | Leftmost match; `from` skips positions before it |
| `last_index_of(s, needle)` | `(String, String) -> Option(Int)` | Rightmost match |
| `find_all(s, needle)` | `(String, String) -> Array(Int)` | Every non-overlapping match position, left to right; empty needle matches nothing |
| `count(s, needle)` | `(String, String) -> Int` | Number of non-overlapping matches |
| `equals_ignore_case(a, b)` | `(String, String) -> Bool` | |

**Split / join**

| Function | Signature | Notes |
|---|---|---|
| `split(s, sep)` | `(String, String) -> Array(String)` | Keeps empty segments (`"a,,b".split(",")` is `["a", "", "b"]`); empty `sep` returns `[s]` unchanged |
| `split_whitespace(s)` | `String -> Array(String)` | Splits on runs of space/tab/`\n`/`\r`, discards empty segments — the shell/awk-style "words" split |
| `lines(s)` | `String -> Array(String)` | Splits on `\n`, trims a preceding `\r` (both `\n` and `\r\n` work); no trailing empty line for a string ending in `\n` |
| `join(parts, sep)` | `(Array(String), String) -> String` | |

**Trim / pad**

| Function | Signature | Notes |
|---|---|---|
| `trim(s)` / `trim_start(s)` / `trim_end(s)` | `String -> String` | Whitespace = space/tab/`\n`/`\r` |
| `pad_left(s, width, pad)` / `pad_right(s, width, pad)` | `(String, Int, String) -> String` | `pad`'s first byte is used, treated as one character |

**Case / transform**

| Function | Signature | Notes |
|---|---|---|
| `to_upper(s)` / `to_lower(s)` | `String -> String` | ASCII only |
| `reverse(s)` | `String -> String` | Byte reverse — ASCII only |
| `repeat(s, n)` | `(String, Int) -> String` | `""` for `n <= 0` |
| `replace(s, from, to)` | `(String, String, String) -> String` | Replaces every occurrence |
| `replace_first(s, from, to)` | `(String, String, String) -> String` | |
| `format(template, args)` | `(String, Array(String)) -> String` | Replaces each `{}` in order with the corresponding (already-stringified) element of `args`; extra `{}` past the end of `args` are left literal |

### 13.3 `core.json` — JSON parsing and serialization

A recursive-descent parser, plus a real serializer and escaper —
confirmed present in `sdk/core/json.leo` (`public fn stringify(v:
JsonValue) -> String` and `public fn escape_string(s: String) -> String`,
both verified by compiling and running the round-trip below). An earlier
version of this guide claimed there was no serializer at all and that
building JSON text meant hand-rolled string concatenation — that was
wrong; use `stringify`/`escape_string` instead of hand-rolling escaping,
since getting quote/backslash/control-character escaping right by hand is
exactly the kind of thing this function exists to avoid getting wrong.

```leonardo
import core.json
import io.console

public fn run() -> Int
    match core.json.parse("{\"name\": \"Ada\", \"tags\": [\"math\", \"cs\"], \"age\": 36}")
        Ok(doc: JsonValue) =>
            match doc.get("name")
                Some(name: JsonValue) =>
                    match name.as_string()
                        Some(s: String) => io.console.println("name = " + s)
                        None => ()
                None => ()
            io.console.println("field count = " + (doc.len() as String))
            return 0
        Err(e: JsonError) =>
            io.console.println("parse failed: " + e.message)
            return 1
```

`parse(text) -> Result(JsonValue)` — `Err(JsonError(message))` for
malformed input or trailing data; no "parse what you can" partial mode.

| `JsonValue` method | Returns | Notes |
|---|---|---|
| `.is_null()` / `.is_bool()` / `.is_number()` / `.is_string()` / `.is_array()` / `.is_object()` | `Bool` | Tag check |
| `.len()` | `Int` | Element count for an array, key count for an object, `0` otherwise |
| `.get(key)` | `Option(JsonValue)` | Object field lookup; `None` if not an object or key missing |
| `.at(i)` | `Option(JsonValue)` | Array element by index; `None` if not an array or out of range |
| `.as_string()` | `Option(String)` | `None` if this value isn't a string |
| `.as_number()` | `Float` | `0.0` if not a number — check `.is_number()` first if that matters |
| `.as_bool()` | `Bool` | `false` if not a bool — same caveat |
| `.keys()` | `Array(String)` | Field names in parse order; empty for a non-object |

**Serializing back to text** — verified round-trip: parsing
`{"name": "Ada"}` and calling `core.json.stringify(doc)` on the result
returns `{"name":"Ada"}`.

| Function | Signature | Notes |
|---|---|---|
| `core.json.stringify(v)` | `JsonValue -> String` | Compact form (no pretty-printing); escapes string values via `escape_string` internally |
| `core.json.escape_string(s)` | `String -> String` | Quote/backslash/control-character escaping for a raw `String` you're embedding by hand into JSON text you're NOT building via `JsonValue`/`stringify` |

**Building a `JsonValue` from Leonardo values: a cast** (0.6). `x as
JsonValue` turns any JSON-serializable value into one, and `v as T` reads
one back as `T`; the second is fallible, `Result(T)`, with one of the
`core.cast` constants as the `Err` (a `String`). Between two other
JSON-serializable types, `as` goes through JSON in one step, matching
fields by name. Verified by `tests/sdk_json_cast_test.leo`:

```leonardo
import core.json
import core.cast

type Point(x: Int, y: Int)
type Pair(y: Int, x: Int)

JsonValue: v = Point(1, 2) as JsonValue        # {"x":1,"y":2}
JsonValue: n = 42 as JsonValue                  # the number 42; "abc" as JsonValue is a JSON string
match v as Pair                                  # also: Point(1, 2) as Pair, in one step
    Ok(p: Pair) => ...                           # p.x == 1, p.y == 2
    Err(== core.cast.MISSING_FIELD) => ...       # NULL_VALUE, MISSING_FIELD, WRONG_TYPE, OUT_OF_RANGE
    Err(e: String) => ...
```

- Compare the `Err` with the constant, never with its text.
- A NaN or an infinity becomes `null`; a JSON `null` reads as `None` for
  an `Option(T)` and is `NULL_VALUE` for anything else.
- Pairs whose JSON could never match are compile errors (E072): a record
  `as Int`, an `Array` `as` a record, `Option(Int) as Float` (unwrap it
  first). The scalar rows of the cast table win: `42 as String` is still
  `"42"`, and `"true" as Bool` is still an error.
- Numbers are kept exactly: `.as_int()` reads an integer from the
  number's own text (exact beyond 2^53), `.is_integral()`, `.fits_int()`,
  `.fits_byte()` say whether it can, and `.number_text()` is the text.

To emit JSON text directly, `x.serialize_json()` (a record or an array)
or `core.json.stringify(x as JsonValue)` (anything); `escape_string()`
remains for JSON you assemble by hand.

### 13.4 `core.regex` — regular expressions

A Thompson-NFA (Pike's VM) engine — deliberately **not backtracking**.
O(pattern × input) guaranteed, **no ReDoS possible**. No backreferences,
no lookaround. Supported: literals, `.`, `[abc]`/`[^abc]`/ranges,
`\d \D \w \W \s \S`, `^ $`, `* + ? {n} {n,} {n,m}` (greedy only),
`|`, `(...)` / `(?:...)` / `(?<name>...)`, verbose mode, case-insensitive
flag. UTF-8 byte-safe.

```leonardo
import core.regex
import io.console

match core.regex.compile("([0-9]+)-([0-9]+)")
    Ok(re: Regex) =>
        match re.find("range 10-20 here")
            Some(m: Match) =>
                io.console.println("matched: " + m.text())          # "10-20"
                match m.group(1)
                    Some(g: String) => io.console.println("first = " + g)   # "10"
                    None => ()
            None => ()

        Array(String): parts = re.split("a1b22c333d")
        # parts == ["a", "b", "c", "d"] for pattern "[0-9]+"
    Err(e: RegexError) =>
        io.console.println(e.describe())
```

`compile(pattern) -> Result(Regex)` / `compile_with_options(pattern,
verbose, ignore_case) -> Result(Regex)`. `RegexError` has `message:
String` and `pos: Int`; `.describe()` formats both.

| `Regex` method | Signature | Notes |
|---|---|---|
| `.is_match(s)` | `String -> Bool` | |
| `.find(s)` | `String -> Option(Match)` | Leftmost match anywhere in `s` |
| `.find_all(s)` | `String -> Array(Match)` | Every non-overlapping match |
| `.replace_all(s, replacement)` | `(String, String) -> String` | |
| `.split(s)` | `String -> Array(String)` | Splits on every match |

| `Match` method | Signature | Notes |
|---|---|---|
| `.match_start()` / `.end()` | `-> Int` | Byte offsets — named `match_start` because `x.start` unconditionally parses as the `Stream(T)` start operator regardless of receiver type |
| `.text()` | `-> String` | The whole match |
| `.group(i)` | `Int -> Option(String)` | `0` is the whole match; `None` for a non-participating group |
| `.group_named(name)` | `String -> Option(String)` | For `(?<name>...)` groups |

`Regex.scan(input, callback)` is a compiler special form (not a declared
method): matches `input`, calls `callback` with captured groups bound
positionally to the lambda's own declared parameter types
(`Int`/`Float`/`String`), returns `Option` of whatever `callback`
returns:

```leonardo
match core.regex.compile("([0-9]+)-([0-9]+)")
    Ok(re: Regex) =>
        match re.scan("10-20", fn(a: Int, b: Int) => a + b)
            Some(sum: Int) => io.console.println("sum = " + (sum as String))   # 30
            None => io.console.println("no match")
    Err(e: RegexError) => ()
```

Raises `ScanMismatch` (not the normal `None`) when the pattern matches
but a captured group the callback expects is absent or doesn't parse as
that parameter's declared type.

### 13.5 `core.math` — math functions

Pure Leonardo numerical algorithms (Newton-Raphson `sqrt`, range-reduced
Taylor series for `exp`/`ln`/`sin`/`cos`) — not libm bindings.

```leonardo
import core.math

Float: hyp = core.math.sqrt(3.0 * 3.0 + 4.0 * 4.0)          # 5.0
Float: area = core.math.pi() * r * r
Int: g = core.math.gcd(48, 18)                               # 6
```

`PI`/`E` aren't importable as values — call them as functions:
`pi() -> Float`, `e() -> Float`.

| Function | Signature |
|---|---|
| `abs_int(x)` / `abs_float(x)` | `Int -> Int` / `Float -> Float` |
| `min_int(a, b)` / `max_int(a, b)` | `(Int, Int) -> Int` |
| `min_float(a, b)` / `max_float(a, b)` | `(Float, Float) -> Float` |
| `sign_int(x)` / `sign_float(x)` | `-> Int` — `-1`, `0`, or `1` |
| `clamp_int(x, lo, hi)` / `clamp_float(x, lo, hi)` | clamps `x` into `[lo, hi]` |
| `floor(x)` / `ceil(x)` / `round(x)` / `trunc(x)` | `Float -> Float` — `round` is half-away-from-zero |

| Function | Signature | Notes |
|---|---|---|
| `gcd(a, b)` | `(Int, Int) -> Int` | Handles negative inputs |
| `lcm(a, b)` | `(Int, Int) -> Int` | `0` if either input is `0` |
| `pow_int(base, exp)` | `(Int, Int) -> Int` | `raise InvalidArgument` for `exp < 0` |
| `factorial(n)` | `Int -> Int` | `raise InvalidArgument` for `n < 0` |
| `sqrt(x)` | `Float -> Float` | `raise InvalidArgument` for `x < 0` |
| `exp(x)` | `Float -> Float` | none |
| `ln(x)` / `log2(x)` / `log10(x)` | `Float -> Float` | `raise InvalidArgument` for `x <= 0` |
| `pow(base, y)` | `(Float, Float) -> Float` | Integer-valued `y` (even negative) uses exact integer exponentiation; fractional `y` requires `base > 0` |
| `sin(x)` / `cos(x)` / `tan(x)` | `Float -> Float` | Accurate for any `x`, range-reduced internally |

All domain errors `raise InvalidArgument(...)` — a caller bug, not a
`Result`. Wrap in `try`/`catch` only if you can't validate the input
ahead of time:

```leonardo
try
    Float: r = core.math.sqrt(user_input)
    io.console.println("sqrt = " + (r as String))
catch InvalidArgument()
    io.console.println("input must be >= 0")
```

### 13.6 `core.datatype` — containers

Fourteen containers beyond the `Array(T)` builtin — keyed lookup,
maintained order, arbitrary-position insert/remove, both-ends queues,
prefix-sum queries, bounded caches/buffers, priority ordering, set
algebra, prefix search, probabilistic membership, graphs. Every one
stores its data in a private field, exposes only methods.

#### `HashMap(K, V)`

Open-addressing hash map. `index` must start pre-filled with `cap`
sentinel `-1` entries — use `empty_index(cap)` rather than writing that
loop yourself.

```leonardo
import core.datatype.HashMap
import crypto.hashing
import io.console

sync fn new_string_int_map() -> HashMap(String, Int)
    return HashMap(hasher: fn(k) => crypto.hashing.hash_str(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

public fn run() -> Int
    HashMap(String, Int): ages = new_string_int_map()
    ages.set("ada", 36)
    ages.set("alan", 41)
    match ages.get("ada")
        Some(age: Int) => io.console.println("ada is " + (age as String))
        None => io.console.println("not found")
    io.console.println("size = " + (ages.len() as String))
    return 0
```

For `Int` keys, use `crypto.hashing.hash_int` instead of `hash_str`.

| Method | Signature | Notes |
|---|---|---|
| `len()` | `-> Int` | |
| `has(k)` | `K -> Bool` | |
| `get(k)` | `K -> Option(V)` | |
| `set(k, v)` | `(K, V) -> ()` | Insert or overwrite; grows automatically at 3/4 load |
| `key_list()` | `-> Array(K)` | Independent copy — safe to mutate |
| `value_list()` | `-> Array(V)` | Independent copy |
| `remove(k)` | `K -> Bool` | Tombstones the slot, then compacts the dense `keys`/`vals` arrays by swapping the last live entry into the freed position (no shift) and re-pointing its index slot; returns `false` if `k` wasn't present |

#### `Vector(T)`

Dynamic-array behavior beyond what `Array(T)` offers: insert/remove at
an arbitrary position, `pop`, `contains`, `reverse`.

```leonardo
import core.datatype.Vector

Vector(Int): v = Vector([10, 20, 30])
v.push(40)
v.insert(1, 15)                 # [10, 15, 20, 30, 40]
Int: removed = v.remove_at(0)   # removed == 10, v is [15, 20, 30, 40]
match v.pop()
    Some(last: Int) => io.console.println("popped " + (last as String))
    None => ()
Bool: has30 = v.contains(30)
```

| Method | Signature |
|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` |
| `get(i)` / `set(i, v)` | `Int -> T` / `(Int, T) -> ()` |
| `first()` / `last()` | `-> Option(T)` |
| `push(v)` | `T -> ()` |
| `pop()` | `-> Option(T)` |
| `insert(i, v)` | `(Int, T) -> ()` |
| `remove_at(i)` | `Int -> T` |
| `contains(v)` / `index_of(v)` | `T -> Bool` / `T -> Option(Int)` |
| `reverse()` | `-> ()` — in place |
| `clear()` | `-> ()` |
| `to_array()` | `-> Array(T)` |

Every position-changing operation is O(n).

#### `SortedArray(T)`

Stays sorted as you insert — O(n) insert/remove, O(log n) search.
Comparator follows the C `strcmp` convention (negative if `a < b`, zero
if equal, positive if `a > b`) and **must be an inline lambda**.

```leonardo
import core.datatype.SortedArray

SortedArray(Int): sa = SortedArray(fn(a: Int, b: Int) => a - b, [])
sa.insert(5)
sa.insert(1)
sa.insert(3)
# sa.to_array() == [1, 3, 5]
Bool: has3 = sa.contains(3)
match sa.index_of(5)
    Some(i: Int) => io.console.println("5 is at index " + (i as String))
    None => ()
sa.remove(1)
```

| Method | Signature |
|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` |
| `get(i)` | `Int -> T` |
| `min()` / `max()` | `-> Option(T)` |
| `contains(v)` / `index_of(v)` | `T -> Bool` / `T -> Option(Int)` |
| `insert(v)` | `T -> ()` |
| `remove(v)` | `T -> Bool` |
| `clear()` | `-> ()` |
| `to_array()` | `-> Array(T)` |

#### `ArrayList(T)`

An unrolled linked list: bounded 32-element `Array(T)` chunks instead of
one giant array, so a middle insert on a large sequence is much cheaper
than `Vector(T)`'s O(n) shift — at the cost of O(chunks) instead of O(1)
random access. Reach for this over `Vector(T)` for many inserts/removes
in the middle of a large sequence.

```leonardo
import core.datatype.ArrayList

ArrayList(String): log = ArrayList([], 0)
log.append("event 0")
log.insert_at(500, "urgent event")   # only shifts within one 32-element chunk
String: first = log.get(0)
Array(String): flat = log.to_array()
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `get(i)` / `set(i, v)` | `Int -> T` / `(Int, T) -> ()` | `raise IndexOutOfBounds` if out of range |
| `append(v)` | `T -> ()` | |
| `insert_at(i, v)` | `(Int, T) -> ()` | Splits the owning chunk if it would overflow 32 elements |
| `remove_at(i)` | `Int -> T` | |
| `to_array()` | `-> Array(T)` | Flattens all chunks |
| `clear()` | `-> ()` | |

#### `Stack(T)` — LIFO

```leonardo
import core.datatype.Stack

Stack(Int): s = Stack([])
s.push(1)
s.push(2)
match s.peek()
    Some(top: Int) => io.console.println("top = " + (top as String))
    None => ()
Option(Int): popped = s.pop()
```

| Method | Signature |
|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` |
| `push(v)` | `T -> ()` |
| `pop()` | `-> Option(T)` |
| `peek()` | `-> Option(T)` |
| `clear()` | `-> ()` |
| `to_array()` | `-> Array(T)` |

#### `Deque(T)` — double-ended queue

```leonardo
import core.datatype.Deque

Deque(Int): d = Deque([])
d.push_back(2)
d.push_back(3)
d.push_front(1)          # [1, 2, 3]
match d.pop_front()
    Some(x: Int) => io.console.println("front was " + (x as String))
    None => ()
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `push_back(v)` / `push_front(v)` | `T -> ()` | Both O(1) amortized |
| `pop_back()` / `pop_front()` | `-> Option(T)` | `pop_front` O(1); `pop_back` O(n) |
| `peek_back()` / `peek_front()` | `-> Option(T)` | |
| `clear()` / `to_array()` | | |

#### `BinaryIndex` — Fenwick tree

Built from an `Array(Int)` in O(n); O(log n) point updates and
prefix/range sum queries. Concrete over `Int` — for frequency tables,
running totals, order-statistics over counts.

```leonardo
import core.datatype.BinaryIndex

BinaryIndex: bi = core.datatype.BinaryIndex.build([3, 1, 4, 1, 5, 9, 2, 6])
Int: total = bi.range_sum(0, bi.len() - 1)    # 31
Int: first_three = bi.prefix_sum(2)           # sum of indices [0,2]: 8
bi.add(0, 7)         # value at index 0 becomes 3 + 7 = 10
bi.set(1, 100)       # absolute set, not a delta
```

| Function / Method | Signature | Notes |
|---|---|---|
| `build(values)` | `Array(Int) -> BinaryIndex` | Top-level: `core.datatype.BinaryIndex.build(...)` |
| `.len()` | `-> Int` | |
| `.get(i)` | `Int -> Int` | |
| `.add(i, delta)` | `(Int, Int) -> ()` | |
| `.set(i, value)` | `(Int, Int) -> ()` | Absolute |
| `.prefix_sum(i)` | `Int -> Int` | `[0, i]` inclusive; `i = -1` gives `0` |
| `.range_sum(lo, hi)` | `(Int, Int) -> Int` | `[lo, hi]` inclusive |

#### `LRUCache(K, V)`

O(1)-amortized `get`/`put`; evicts least-recently-used once `len()`
reaches `capacity`. `get()` counts as a use; `peek()` doesn't.

```leonardo
import core.datatype.LRUCache
import core.datatype.HashMap
import crypto.hashing

sync fn new_cache(capacity: Int) -> LRUCache(Int, String)
    return LRUCache(hasher: fn(k) => crypto.hashing.hash_int(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], live: [], order: [], count: 0, used: 0, cap: 16, capacity: capacity)

LRUCache(Int, String): c = new_cache(3)
c.put(1, "a")
c.put(2, "b")
c.put(3, "c")
c.get(1)          # touches 1 — LRU is now 2
c.put(4, "d")     # cache full: evicts 2, not 1
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `contains(k)` | `K -> Bool` | |
| `get(k)` | `K -> Option(V)` | Counts as a use |
| `peek(k)` | `K -> Option(V)` | Doesn't affect recency |
| `put(k, v)` | `(K, V) -> ()` | Evicts LRU entry first if at `capacity` |
| `remove(k)` | `K -> Bool` | |
| `keys_by_recency()` | `-> Array(K)` | Oldest first |
| `clear()` | `-> ()` | |

#### `PriorityQueue(T)` — binary heap

`cmp(a, b) < 0` means `a` comes out **before** `b` (min-heap by
convention; flip the sign for a max-heap). `push`/`pop` O(log n).

```leonardo
import core.datatype.PriorityQueue

PriorityQueue(Int): pq = PriorityQueue(cmp: fn(a, b) => a - b, items: [])
pq.push(5)
pq.push(1)
pq.push(3)
match pq.pop()
    Some(smallest: Int) => io.console.println("smallest = " + (smallest as String))   # 1
    None => ()

# Build from an existing array + heapify() — O(n), not n pushes' O(n log n):
PriorityQueue(Int): hp = PriorityQueue(cmp: fn(a, b) => a - b, items: [7, 3, 9, 1, 5, 2])
hp.heapify()
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `peek()` | `-> Option(T)` | Root without removing |
| `push(v)` / `pop()` | `T -> ()` / `-> Option(T)` | |
| `heapify()` | `-> ()` | Establishes heap invariant over `items` in O(n) |
| `to_array()` | `-> Array(T)` | Heap order, not sorted |
| `clear()` | `-> ()` | |

#### `RingBuffer(T)`

Bounded circular buffer, fixed `capacity`, O(1) push either way. Once
full, `push()` overwrites the oldest live element and returns
`Some(evicted)`.

```leonardo
import core.datatype.RingBuffer

RingBuffer(Int): rb = RingBuffer(items: [], capacity: 3, head: 0, count: 0)
rb.push(1)
rb.push(2)
rb.push(3)
match rb.push(4)
    Some(evicted: Int) => io.console.println("evicted " + (evicted as String))   # 1
    None => ()
# rb.to_array() == [2, 3, 4]
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` / `is_full()` | `-> Int` / `-> Bool` / `-> Bool` | |
| `get(i)` | `Int -> T` | `0` = oldest |
| `peek_oldest()` / `peek_newest()` | `-> Option(T)` | |
| `push(v)` | `T -> Option(T)` | `Some(evicted)` only once full |
| `to_array()` | `-> Array(T)` | Oldest to newest |
| `clear()` | `-> ()` | |

#### `Set(T)`

Same dense-array + open-addressing layout as `HashMap`, plus tombstone
removal — `Set(T)` supports `remove()`, same as `HashMap.remove()`.

```leonardo
import core.datatype.Set
import core.datatype.HashMap
import crypto.hashing

sync fn new_int_set() -> Set(Int)
    return Set(hasher: fn(x) => crypto.hashing.hash_int(x), index: core.datatype.HashMap.empty_index(16), items: [], live: [], count: 0, used: 0, cap: 16)

Set(Int): a = new_int_set()
a.add(1)
a.add(2)
a.add(2)                 # no-op, already present
Bool: has2 = a.contains(2)
a.remove(1)
Array(Int): both = a.union([2, 3, 4])
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `contains(x)` | `T -> Bool` | |
| `add(x)` | `T -> Bool` | `false` if already present |
| `remove(x)` | `T -> Bool` | `false` if not present |
| `union(other)` / `intersection(other)` / `difference(other)` | `Array(T) -> Array(T)` | Against a plain array, returns a plain array |
| `to_array()` / `clear()` | | |

#### `Trie` — prefix tree over `String`

Not generic — Leonardo has no char/rune type, indexes UTF-8 bytes
(correct for ASCII text).

```leonardo
import core.datatype.Trie

Trie: tr = Trie(child_bytes: [[]], child_next: [[]], is_end: [false], word_count: 0)
tr.insert("cat")
tr.insert("car")
tr.insert("card")
Bool: has = tr.contains("car")            # true
Bool: prefix = tr.starts_with("ca")       # true
tr.remove("car")                          # unmarks end-of-word; "card" still present
```

| Method | Signature | Notes |
|---|---|---|
| `count()` | `-> Int` | Complete words stored |
| `is_empty()` | `-> Bool` | |
| `insert(word)` | `String -> Bool` | `false` if already present |
| `contains(word)` / `starts_with(prefix)` | `String -> Bool` | |
| `remove(word)` | `String -> Bool` | Unmarks end-of-word, doesn't compact |
| `clear()` | `-> ()` | |

#### `BloomFilter(T)`

Probabilistic set membership: fixed bit array + `k` probe positions
(Kirsch/Mitzenmacher double hashing). `might_contain()` can
false-positive, never false-negatives — a guard in front of an expensive
or remote lookup.

```leonardo
import core.datatype.BloomFilter
import crypto.hashing

sync fn new_filter(m: Int, k: Int) -> BloomFilter(Int)
    Array(Bool): bits = []
    Int: i = 0
    loop
        match i >= m
            true => break
            false =>
                bits.append(false)
                i = i + 1
    return BloomFilter(hasher: fn(x) => crypto.hashing.hash_int(x), bits: bits, m: m, k: k)

Int: m = core.datatype.BloomFilter.recommended_bits(1000, 0.01)
Int: k = core.datatype.BloomFilter.recommended_hashes(1000, m)
BloomFilter(Int): bf = new_filter(m, k)
bf.add(42)
Bool: maybe = bf.might_contain(42)        # true
```

| Function / Method | Signature | Notes |
|---|---|---|
| `add(x)` | `T -> ()` | |
| `might_contain(x)` | `T -> Bool` | |
| `load_factor()` | `-> Float` | Fraction of bits set |
| `recommended_bits(expected_items, false_positive_rate)` | `(Int, Float) -> Int` | Top-level: `core.datatype.BloomFilter.recommended_bits(...)` |
| `recommended_hashes(expected_items, bits)` | `(Int, Int) -> Int` | |
| `clear()` | `-> ()` | |

#### `Graph(V, E)` — adjacency list

Vertices are dense `Int` ids. `directed` picks whether `add_edge()` also
adds the reverse edge.

```leonardo
import core.datatype.Graph

Graph(String, Int): g = Graph(directed: false, vertex_data: [], adj_to: [], adj_weight: [])
Int: a = g.add_vertex("Alice")
Int: b = g.add_vertex("Bob")
g.add_edge(a, b, 1)
Array(Int): order = g.bfs(a)
Bool: connected = g.has_edge(a, b)
```

| Method | Signature | Notes |
|---|---|---|
| `vertex_count()` | `-> Int` | |
| `add_vertex(data)` | `V -> Int` | Returns the new vertex's id |
| `vertex_data_of(v)` | `Int -> V` | |
| `degree(v)` / `neighbors(v)` | `Int -> Int` / `Int -> Array(Int)` | |
| `add_edge(from, to, weight)` | `(Int, Int, E) -> ()` | Adds the reverse edge too unless `directed` |
| `has_edge(from, to)` | `(Int, Int) -> Bool` | |
| `edge_weight(from, to)` | `(Int, Int) -> Option(E)` | |
| `bfs(src)` / `dfs(src)` | `Int -> Array(Int)` | Visit order from `src` |

#### Which container do I want?

| I need to... | Use |
|---|---|
| Look values up by a key | `HashMap(K, V)` |
| A dynamic array with insert/remove anywhere, `pop`, `contains` | `Vector(T)` |
| Keep values in sorted order as I add them | `SortedArray(T)` |
| Many inserts/removes in the middle of a large sequence | `ArrayList(T)` |
| LIFO push/pop | `Stack(T)` |
| Push/pop at both ends (queue, sliding window) | `Deque(T)` |
| Fast running totals / range sums over a numeric array | `BinaryIndex` |
| A bounded cache evicting the least-recently-used entry | `LRUCache(K, V)` |
| Always pop the smallest/largest element next | `PriorityQueue(T)` |
| Keep only the last N of something | `RingBuffer(T)` |
| Deduplicated membership + set algebra | `Set(T)` |
| Prefix search (autocomplete, dictionaries) | `Trie` |
| Cheap "definitely not present" checks | `BloomFilter(T)` |
| Model relationships/networks, run BFS/DFS | `Graph(V, E)` |

### 13.7 Serialization: `.serialize()` / `.patch()` / `.deserialize()`

Every `type` and `interface` gets three compiler-generated methods for
free — no import, no annotation:

```leonardo
type Point(x: Int, y: Int)

Point: p = Point(x: 3, y: 4)
Array(Byte): wire = p.serialize()
Point: back = Point.deserialize(wire)     # back == p: `==` compares a
                                           # type's fields by value (§10)

Point: p2 = Point(x: 0, y: 0)
p2.patch(wire)                            # overwrites p2's fields from wire, in place
```

| Method | Signature | Notes |
|---|---|---|
| `.serialize()` | `-> Array(Byte)` | See exact field-type coverage below |
| `TypeName.deserialize(bytes)` | `Array(Byte) -> TypeName` | Called on the type name, not an instance |
| `.patch(bytes)` | `Array(Byte) -> ()` | Overwrites only the receiver's fields — doesn't reconstruct the object |

**Exact field-type coverage — confirmed directly against the real
compiler error text (E020), not inferred:**

- **Supported**: `Int`, `Float`, `Bool`, `Byte`, `String`, `Array(T)`,
  `Option(T)`, and a nested `type`/`interface` field — but **only when
  that nested type is declared in the SAME MODULE** as the outer one
  (confirmed by the compiler's own error message, which states this
  restriction explicitly).
- **Not supported — compile error `E020`**: a `Result(T)` field
  (confirmed: `Result(T)` carries only one type argument, so
  `.serialize()`/`.deserialize()` have no way to know how to encode the
  `Err` payload's type — the compiler suggests two separate fields, e.g.
  `ok: Option(T)` + `err_message: String`, instead). Also not
  supported: generic-interface fields and lambda/closure fields
  (confirmed: `HashMap(K, V)` — a generic `interface` with a `hasher`
  lambda field — fails `.serialize()` with the same E020). `Stream(T)`/
  `Cursor(T)` fields are likewise absent from the supported list.

This is what cluster RPC (§13.16) uses to move types across the wire —
you don't need to call it yourself for `global` variables or
`remote_call`, but it's available whenever you need to persist/transmit
your own types (within the field-type limits above).

### 13.8 `crypto.hashing` — hash functions

FNV-1a string/int hashing plus a splitmix64 integer finalizer. **Not
cryptographic** — fast, well-distributed, not collision-attack-resistant.

```leonardo
import crypto.hashing

Int: h1 = crypto.hashing.hash_str("hello")     # sync, for hot paths / HashMap
Int: h2 = crypto.hashing.fnv1a64_str("hello")  # same algorithm, distribution-eligible
```

| Function | Signature | Modifier |
|---|---|---|
| `hash_str(s)` | `String -> Int` | `sync` — use as the `hasher` argument for `HashMap`/`Set`/`LRUCache`/`BloomFilter` |
| `hash_int(x)` | `Int -> Int` | `sync` |
| `fnv1a64_str(s)` | `String -> Int` | default (distribution-eligible) |
| `fnv1a64_ints(data)` | `Array(Int) -> Int` | default |

### 13.9 `crypto.encoding` — hex and base64

Binary-safe text encodings — the gap `core.json`/`net.http` leave (both
stop at `String`).

```leonardo
import crypto.encoding

String: hex = crypto.encoding.to_hex([222 as Byte, 173 as Byte, 190 as Byte, 239 as Byte])
# hex == "deadbeef"
Array(Byte): back = crypto.encoding.from_hex(hex)
String: b64 = crypto.encoding.to_base64(core.bytes.from_string("hello"))
Array(Byte): raw = crypto.encoding.from_base64(b64)
```

| Function | Signature | Notes |
|---|---|---|
| `to_hex(data)` | `Array(Byte) -> String` | Lowercase digits |
| `from_hex(s)` | `String -> Array(Byte)` | Ignores a trailing odd character |
| `to_base64(data)` | `Array(Byte) -> String` | Standard alphabet, `=` padding |
| `from_base64(s)` | `String -> Array(Byte)` | Best-effort — assumes well-formed input |

### 13.10 `core.binary` — fixed-width packing

Network-byte-order (big-endian) integer packing for binary wire formats.

```leonardo
import core.binary

Array(Byte): wire = core.binary.pack_u32(1234)
Int: back = core.binary.unpack_u32(wire, 0)     # 1234
```

`pack_u16(n)` / `pack_u32(n)`: `Int -> Array(Byte)`. `unpack_u16(bytes,
offset)` / `unpack_u32(bytes, offset)`: `(Array(Byte), Int) -> Int`.

### 13.11 `core.compress` — zlib compression

A one-shot zlib wrapper (default level, no streaming/dictionaries) —
the one SDK module backed by a real C library.

```leonardo
import core.compress

Array(Byte): packed = core.compress.compress(core.bytes.from_string("some payload"))
Array(Byte): original = core.compress.decompress(packed)
```

`compress(data)` / `decompress(data)`: `Array(Byte) -> Array(Byte)`.

**This is a bespoke, non-standard framing** (zlib bytes + a custom
length prefix) used internally for cluster wire compression — do not use
it to interoperate with a real `gzip`/`zlib` consumer outside Leonardo.
For HTTP `Content-Encoding: gzip`, `net.http_server` already handles
real RFC 1952 gzip internally.

### 13.12 `core.uuid` — UUIDs

RFC 4122 v4 (random) — 16 random bytes, version/variant nibbles forced
per spec, formatted 8-4-4-4-12.

```leonardo
import core.uuid

String: id = core.uuid.generate()             # "3fa85f64-5717-4562-b3fc-2c963f66afa6"
Array(Byte): raw = core.uuid.generate_bytes()
Bool: ok = core.uuid.is_valid(id)              # true
```

| Function | Signature | Notes |
|---|---|---|
| `generate()` | `-> String` | |
| `generate_bytes()` | `-> Array(Byte)` | Raw 16 bytes — for binary wire fields |
| `nil()` | `-> String` | All-zero UUID, sentinel "no id" |
| `is_valid(s)` | `String -> Bool` | Structural check only |

### 13.13 `net.tcp` and `net.http` — networking

**`net.tcp`** — raw TCP sockets, `Result`-returning both sides:

```leonardo
import net.tcp
import core.bytes

match net.tcp.connect("example.com", 80)
    Ok(conn: TcpConnection) =>
        conn.send_bytes(core.bytes.from_string("hello\n"))
        Array(Byte): reply = conn.recv_bytes(1024)
        conn.close()
    Err(e: NetError) =>
        io.console.println("connect failed: " + e.message)

match net.tcp.listen(9000)
    Ok(listener: TcpListener) =>
        match listener.accept()
            Ok(conn: TcpConnection) =>
                Array(Byte): req = conn.recv_bytes(4096)
                conn.send_bytes(core.bytes.from_string("ok\n"))
                conn.close()
            Err(e: NetError) => ()
        listener.close()
    Err(e: NetError) => ()
```

| Function / Method | Signature |
|---|---|
| `connect(host, port)` | `(String, Int) -> Result(TcpConnection)` |
| `listen(port)` | `Int -> Result(TcpListener)` |
| `TcpListener.accept()` | `-> Result(TcpConnection)` |
| `TcpConnection.send_bytes(data)` | `Array(Byte) -> Int` — bytes sent |
| `TcpConnection.recv_bytes(n)` | `Int -> Array(Byte)` — up to `n` bytes; empty array on EOF |
| `.close()` | `-> Int` — on either `TcpConnection` or `TcpListener` |

Plain TCP only — no TLS (that's `net.tls`, §13.14), no HTTP framing
(`net.http` below).

**`net.http`** — a minimal HTTP/1.1 client (`http://` and `https://`),
no keep-alive, no chunked transfer-encoding:

```leonardo
import net.http

match net.http.get("http://example.com/")
    Ok(resp: HttpResponse) =>
        io.console.println("status: " + (resp.status as String))
        io.console.println("body: " + core.bytes.to_string(resp.body))
    Err(e: HttpError) =>
        io.console.println("request failed: " + e.message)

match net.http.post("http://example.com/api", "{\"key\": \"value\"}")
    Ok(resp: HttpResponse) => ()
    Err(e: HttpError) => ()
```

| Function | Signature | Notes |
|---|---|---|
| `get(url)` | `String -> Result(HttpResponse)` | |
| `post(url, body)` | `(String, String) -> Result(HttpResponse)` | |
| `request(method, url, headers, body)` | `(String, String, String, Array(Byte)) -> Result(HttpResponse)` | `headers`: extra lines pre-formatted `"Key: Value\r\n"` each, or `""` for none. **No timeout**: it can wait forever on a server that stops answering |
| `request_with_timeout(method, url, headers, body, timeout_ms)` | `(String, String, String, Array(Byte), Int) -> Result(HttpResponse)` | Same, bounded: the connect (including an unreachable host), the TLS handshake and every read wait at most `timeout_ms`. **Use this for any call to another machine**; don't rebuild it from `net.tcp` + `build_request_bytes` |
| `request_with(method, url, headers, body, options)` | `(String, String, String, Array(Byte), HttpOptions) -> Result(HttpResponse)` | Same, with `HttpOptions(connect_ms, timeout_ms, ca)`: a shorter bound on connecting alone (`Err("cannot connect: ...")`), and `ca`, the PEM file of the only CA to trust for `https://` (`""`: the system's store). `<= 0` is no bound |

`HttpResponse` has `status: Int`, `headers: Array(HttpHeader)` and
`body: Array(Byte)` (`core.bytes.to_string(resp.body)` for text).

**Streaming a response** — a body produced as it's sent (a model's
tokens, server-sent events): `open_stream` returns once the status and
headers are in, and the body is read a piece at a time, with
`Transfer-Encoding: chunked` decoded as it arrives.

```
HttpStream: s = net.http.open_stream("POST", url, "Accept: text/event-stream\r\n", body, 10000) bail
loop
    match s.read_event(60000) bail
        Some(ev: SseEvent) => io.console.println(ev.data)
        None => break
s.close()
```

| `HttpStream` method | Returns | Notes |
|---|---|---|
| `status()`, `headers()`, `header(name)` | `Int`, `Array(HttpHeader)`, `Option(String)` | `header` ignores case |
| `read_line(timeout_ms)` | `Result(Option(String))` | the next line, without `\n`/`\r\n`; `None` at the end |
| `read_event(timeout_ms)` | `Result(Option(SseEvent))` | the next server-sent event: `event`, `data` (its `data:` lines joined with `\n`), `id`; comments and events without data skipped; `None` at the end |
| `read_some(timeout_ms)` | `Result(Option(Array(Byte)))` | whatever bytes have arrived, at least one |
| `read_rest(timeout_ms)` | `Result(Array(Byte))` | the rest of the body; here `timeout_ms` bounds the whole call |
| `close()` | `()` | drops the connection, at the end or before it (a model server stops generating); reads after it return `None` |

`open_stream_with` takes an `HttpOptions`, as `request_with`.
`open_stream`'s `timeout_ms` bounds connecting and the headers; each read
takes its own (`<= 0`: none), so a stream may stay quiet between pieces
without being bounded as a whole. A read that times out returns
`Err("timed out: ...")` and leaves the stream usable. A body cut short of
its `Content-Length` or its final chunk is an `Err` from the read that
meets the close. Any status opens a stream: a 4xx/5xx body is read the
same way.

**`net.http_server` / `net.https_server`** build a real HTTP/1.1
server on top of `future fn` (§11), with static-file serving
(percent-decoding before the traversal guard), MIME typing, keep-alive,
and ETag/`If-None-Match`/`Cache-Control` — read `sdk/net/http_server.leo`
directly for the full routing idiom; it's plain, readable Leonardo, and
too large a surface to fully table here. `net.http2`/`net.http2_frame`/
`net.hpack` implement HTTP/2 framing/HPACK; `net.rest`/`net.rest_client`
add YAML-configured REST routing; `net.websocket`/`net.websocket_client`
implement RFC 6455 (server and client); `net.webpush` implements Web
Push (VAPID/RFC 8291).

### 13.14 `net.tls` — mutual-TLS sockets

TLS over `net.tcp` (OpenSSL-backed) — the transport the entire cluster
layer runs on. **Mutual** TLS: client and server both present and verify
a certificate, not just server-side like a browser.

```leonardo
import net.tls
import core.bytes

match net.tls.connect("node2.example.com", 9443, "ca.pem", "client.pem", "client.key")
    Ok(conn: TlsConnection) =>
        conn.send_bytes(core.bytes.from_string("hello\n"))
        Array(Byte): reply = conn.recv_bytes(1024)
        io.console.println("peer: " + conn.peer_subject())   # "/O=leonardo-cluster/CN=node2"
        conn.close()
    Err(e: NetError) =>
        io.console.println("mTLS connect failed: " + e.message)

match net.tls.listen(9443, "ca.pem", "server.pem", "server.key")
    Ok(listener: TlsListener) =>
        match listener.accept()
            Ok(conn: TlsConnection) => conn.close()
            Err(e: NetError) => ()
    Err(e: NetError) => ()
```

| Function / Method | Signature | Notes |
|---|---|---|
| `connect(host, port, ca_path, cert_path, key_path)` | `(String, Int, String, String, String) -> Result(TlsConnection)` | |
| `listen(port, ca_path, cert_path, key_path)` | `(Int, String, String, String) -> Result(TlsListener)` | |
| `TlsListener.accept()` | `-> Result(TlsConnection)` | |
| `TlsConnection.send_bytes(data)` / `.recv_bytes(n)` | same shape as `net.tcp` | |
| `TlsConnection.peer_subject()` | `-> String` | Verified peer certificate's subject DN |
| `.close()` | `-> Int` | |

Reuses `net.tcp`'s `NetError`. Generate test certs:
`runtime/gen_test_certs.sh <output-dir>`.

### 13.15 `os.*` and `io.console`

**`os.fs`**

```leonardo
import os.fs

match os.fs.open_read("data.txt")
    Ok(f: File) =>
        Array(Byte): content = f.read_all()
        f.close()
    Err(e: IOError) =>
        io.console.println(e.message)

Bool: exists = os.fs.exists("data.txt")
match os.fs.size("data.txt")
    Some(n: Int) => io.console.println((n as String) + " bytes")
    None => ()
Array(String): entries = os.fs.list_dir(".")
```

| Function | Signature | Notes |
|---|---|---|
| `open_read(path)` / `open_write(path)` / `open_append(path)` | `String -> Result(File)` | |
| `File.read_bytes(n)` | `Int -> Array(Byte)` | |
| `File.read_all()` | `-> Array(Byte)` | Reads to EOF in 64 KiB chunks |
| `File.write_bytes(data)` | `Array(Byte) -> Int` | Bytes written |
| `File.close()` | `-> Int` | |
| `exists(path)` / `is_dir(path)` | `String -> Bool` | |
| `size(path)` | `String -> Option(Int)` | |
| `delete(path)` / `mkdir(path)` / `rename(from, to)` | `-> Bool` | success flag |
| `list_dir(path)` | `String -> Array(String)` | Entry names, not full paths |

**`os.process`**: `pid() -> Int`, `env(name) -> Option(String)`,
`exit(code: Int) -> ()`, plus a shell-free `ProcessBuilder` for spawning
OTHER processes (`.arg()`/`.run()`, argv-based, never goes through
`/bin/sh`, so no shell-injection surface). **There is no way to read the
CURRENT program's own command-line arguments** — confirmed: `os.process`
exposes nothing `argv`-shaped, and no `argv`/`args`/`cli_args` symbol
exists anywhere in the SDK or runtime for this purpose (only
`process_ops.c`'s internal argv building for `ProcessBuilder`-spawned
child processes, which is unrelated). If a Leonardo program needs
external configuration, the working pattern used elsewhere in this
codebase (`examples/webserver.leo`'s `SERVE` variable) is an environment
variable read via `os.process.env(name)`, not a CLI flag.

**`os.shell`**:

```leonardo
import os.shell

match os.shell.run("ls -la")
    Some(r: ShellResult) =>
        io.console.println(r.output)
        io.console.println("exit code: " + (r.exit_code as String))
    None =>
        io.console.println("failed to launch")
```

`run(cmd) -> Option(ShellResult)`, `ShellResult { output: String,
exit_code: Int }`.

**`os.time`**: `now_millis() -> Int` (wall-clock epoch ms),
`monotonic_millis() -> Int` (unaffected by clock adjustments — use for
measuring elapsed time), `sleep_millis(ms: Int) -> ()`.

**`os.random`**: `seed(s: Int) -> ()`, `int() -> Int`, `range(min, max:
Int) -> Int`, `float() -> Float`.

**`io.console`**:

```leonardo
import io.console

io.console.println("hello")
io.console.eprintln("warning: something")
match io.console.read_line()
    Some(line: String) => io.console.println("you said: " + line)
    None => io.console.println("EOF")
```

`print(s)`/`println(s)`: stdout, with/without trailing newline.
`eprint(s)`/`eprintln(s)`: stderr. `read_line() -> Option(String)`
(`None` on EOF).

**Long-running cluster nodes**: `print`/`println` flush stdout after
every write (`runtime/io_ops.c`), so a line a node printed is in its log
even when the node is then stopped with `SIGTERM` or killed with
`SIGKILL`, and `docker logs -f` shows it at once. (An earlier note here
said the opposite: that was true before the runtime began flushing each
write.) `eprintln` writes to stderr, also unbuffered.

### 13.16 Distributed Leonardo — clusters, `global` variables, remote execution

Leonardo programs run unmodified on a single node **or** across a
peer-to-peer cluster, with no developer-written networking code. Turning
distribution on is a runtime flag, not a code change.

**The short version**: declare a variable `global` instead of `static`,
run on 2+ machines with `--cluster=enabled` plus mTLS flags, and that
variable is shared, consistent state across every node — reads/writes
route automatically to whichever node owns that key. Run on one machine
with no cluster flags, and it behaves exactly like `static` — zero code
changes either way.

```leonardo
module app

global Int: counter = 0
global String: greeting = "hello"

public fn run() -> Int
    counter = counter + 1              # read-modify-write, transparently routed
    greeting = greeting + ", world"
    return counter
```

No import, no driver setup, no explicit RPC calls needed. Routing uses
**memcached-style rendezvous hashing**: for key `K`, every node scores
itself and every known peer with a hash of `K + node_id`; the
highest-scoring node owns `K`. Computed independently per node — no
coordinator, no broadcast. With no peers, every key trivially resolves
to "self" — same behavior as `static`, so you can write and test
`global`-variable code entirely on one machine first.

A departed node's data is simply gone (this is a cache, not a source of
truth) — but membership itself converges cleanly (graceful shutdown
notifies peers immediately; a crashed node, whose port refuses
connections, is evicted on the next gossip round; a node that stops
answering, its rounds timing out, after three rounds in a row, since a
busy node is not a gone one). A failed read/write raises `GlobalVarError`:

```leonardo
try
    Int: v = some_global_that_might_not_be_set
catch GlobalVarError(message: String)
    io.console.println("global var access failed: " + message)
```

**Running a cluster** — compile and run exactly as usual, adding flags,
no code changes:

```bash
./runtime/gen_test_certs.sh /tmp/mycerts   # throwaway test certs

# node A — the seed
leonardo-c run myapp.leo --cluster=enabled \
    --ca=/tmp/mycerts/ca.pem --cert=/tmp/mycerts/server.pem --key=/tmp/mycerts/server.key \
    --rpc-port=9000 --node-id=node-a

# node B — joins node A
leonardo-c run myapp.leo --cluster=enabled \
    --ca=/tmp/mycerts/ca.pem --cert=/tmp/mycerts/client.pem --key=/tmp/mycerts/client.key \
    --rpc-port=9001 --node-id=node-b --gossip-node=127.0.0.1:9000
```

| Flag | Meaning |
|---|---|
| `--cluster=enabled` | Turns cluster mode on — every flag below is ignored without this |
| `--ca=` / `--cert=` / `--key=` | mTLS credentials |
| `--rpc-port=` | This node's cluster RPC listener port |
| `--node-id=` | Unique identifier for this node |
| `--cluster-id=` | Logical cluster name (default `"default"`) |
| `--gossip-node=host:port` | Join an existing seed at startup |
| `--gossip-node2=host:port` | Optional second seed |
| `--gossip-interval-ms=` | Background gossip ticker interval (default 3000) |
| `--obs-port=` | Optional read-only HTTP observability endpoint |
| `--global-driver=<path.zip>` | Use a non-default `global`-variable driver — every node must run the byte-identical driver build |

Every node runs the same compiled program — no separate coordinator
build.

**Admin CLI**: `leonardo-c cluster <list|shutdown|inspect> --node=host:port
--ca=... --cert=... --key=...` — `list` shows known peers, `inspect`
prints peer/token/task counts, `shutdown self`/`shutdown all` stop one
node or fan out to every known peer.

**Observability** (`--obs-port=`): plain HTTP (not mTLS — diagnostic
only), `/metrics` (JSON `peer_count`/`token_count`/`task_count`),
`/peers` (JSON array), `/tasks` (in-flight remote tasks).

**Inspecting membership from your own code**:

```leonardo
import cluster.state

Int: n = cluster.state.peer_count()
match cluster.state.get_peer("node-b")
    Some(p: PeerInfo) => io.console.println(p.node_id + " at " + p.host + ":" + (p.port as String))
    None => ()
```

`peer_count() -> Int`, `peer_exists(node_id) -> Bool`, `get_peer(node_id)
-> Option(PeerInfo)`, `list_peers() -> Array(PeerInfo)` (`PeerInfo`:
`node_id`, `host`, `port`, `rtt_ms`, `capacity`, `last_seen_ms`).

**Explicit remote execution (advanced)** — for most programs, `global`
variables are the whole story. If you need to run a specific function on
a specific peer instead, `cluster.scheduler.remote_call` marshals
arguments/return value for you:

```leonardo
import cluster.rpc
import cluster.scheduler

public fn add(a: Int, b: Int) -> Int
    return a + b

fn call_peer(target: Peer, node_id: String) -> ()
    match cluster.rpc.request_slot(target, ca_path, cert_path, key_path, node_id, 1)
        Ok(tok: Token) =>
            match cluster.scheduler.remote_call(target, tok.token_id, "my-task-1", add, 5000, 7, 35)
                Ok(sum: Int) => io.console.println("add(7, 35) on the other node = " + (sum as String))
                Err(e: SchedulerError) => io.console.println("remote_call failed: " + e.message)
        Err(e: RpcError) => io.console.println("request_slot failed: " + e.message)
```

`remote_call(peer, token_id, task_id, fn_ref, timeout_ms, args...)`
compiles a wire thunk for the referenced function, dispatches, and
returns `Result` of the function's real return type — not a raw byte
payload. See `docs/distributed-scheduler-architecture.md` §17 for the
full mechanism.

### 13.17 `core.datetime` — calendar-aware date/time

Proleptic-Gregorian civil calendar arithmetic over milliseconds-since-epoch,
correct for any year including pre-1970. `DateTime`'s fields are always
canonical (`hour` 0–23, `minute`/`second` 0–59, `millis` 0–999) even for
negative-epoch dates — only the overall day count goes negative.

```leonardo
import core.datetime
DateTime: now = core.datetime.now()
String: iso = now.format_iso8601()          # "2024-01-15T12:30:45.500Z"
DateTime: tomorrow = now.add_days(1)
Bool: leap = core.datetime.is_leap_year(2024)   # true
```

| Member | Signature | Notes |
|---|---|---|
| `core.datetime.now()` | `-> DateTime` | Current wall-clock time |
| `core.datetime.from_epoch_millis(ms)` | `Int -> DateTime` | Handles negative `ms` (pre-1970) correctly |
| `core.datetime.is_leap_year(year)` | `Int -> Bool` | |
| `DateTime.to_epoch_millis()` | `-> Int` | |
| `DateTime.day_of_week()` | `-> Int` | `0` = Sunday .. `6` = Saturday |
| `DateTime.format_iso8601()` | `-> String` | `YYYY-MM-DDTHH:MM:SS.mmmZ` |
| `DateTime.add_days(n)` / `.add_seconds(n)` | `Int -> DateTime` | New value; `DateTime` fields are public (it's a `type`-like public-field `interface`) |

### 13.18 `core.tar` — tar archive **writing only**

**There is no `read`/`extract` function** — confirmed: `sdk/core/tar.leo`
exports exactly one public function, `write`. If you need to read a tar
archive, there is currently no SDK support for it.

```leonardo
import core.tar
type TarEntry(name: String, mode: Int, size: Int, data: Array(Byte))
Array(Byte): archive = core.tar.write([TarEntry("hello.txt", 420, 5, core.bytes.from_string("hello"))])
```

### 13.19 `core.yaml` — YAML-subset **parsing only**

Same `JsonValue`-like shape as `core.json` (§13.3): a single `YamlValue`
interface with `is_null()`/`is_bool()`/.../`get(key)`/`at(i)`/
`as_string()`/`as_number()`/`as_bool()`/`keys()`. **There is no
`stringify`/serializer for YAML** (unlike `core.json`, which has one —
§13.3) — confirmed: `sdk/core/yaml.leo` exports exactly one public
function, `parse`.

```leonardo
import core.yaml
Result(YamlValue): doc = core.yaml.parse(text)   # -> Result(YamlValue), one type arg like every Result
```

### 13.20 `core.log` — leveled logging

```leonardo
import core.log
Logger: log = Logger(min_level: core.log.level_info(), name: "myapp")
log.info("server started")
log.warn("slow query: " + (ms as String) + "ms")
log.error("connection failed")
```

Level constants are functions, not consts (`level_debug()`/`level_info()`/
`level_warn()`/`level_error()`, mirroring `core.math`'s `pi()`/`e()`
pattern). Cross-module `public const`/`public static` module vars do
work now (fixed — see `docs/status.md`'s "P2P scheduler Phase B" entry);
`core.log` predates that fix and keeps the function-wrapper style as SDK
convention, so call the function rather than expecting a bare exported
constant here. `Logger.debug`/`.info`/`.warn`/`.error` each take one `String`
message; `WARN`/`ERROR` go to `io.console.eprintln`, everything else to
`io.console.println`, each line formatted
`[ISO8601-timestamp] [LEVEL] [name] message`.

### 13.21 `core.testing` — assertions for `.leo` test files

**The complete assertion surface — confirmed exhaustive by reading
`sdk/core/testing.leo` directly:**

| Function | Signature |
|---|---|
| `TestReport.assert_true(name, cond)` | `(String, Bool) -> ()` |
| `TestReport.assert_false(name, cond)` | `(String, Bool) -> ()` |
| `TestReport.assert_eq_int(name, actual, expected)` | `(String, Int, Int) -> ()` |
| `TestReport.assert_eq_bool(name, actual, expected)` | `(String, Bool, Bool) -> ()` |
| `TestReport.assert_eq_string(name, actual, expected)` | `(String, String, String) -> ()` |
| `TestReport.assert_eq_float(name, actual, expected, epsilon)` | `(String, Float, Float, Float) -> ()` |

**There is no `assert_eq` for `Array`, `Option`, `Result`, or custom
`type`/`interface` values.** To compare an `Array(T)`, compare `.len()`
plus each element with the matching scalar assertion in a loop, or
compare after joining/serializing to a `String` with `assert_eq_string`.
`==` itself compares all of these by value (§10, ownership-guidance
point 6), so `t.assert_true("same", a == b)` works for `Array`, `Option`,
`type` and `interface` values; `Result` has no `==` — `match` it first.
See §19 for the full test-file idiom.

### 13.22 Other SDK areas (reference by name, read source directly)

- **`crypto.*` beyond hashing/encoding**: `crypto.hmac`, `crypto.hkdf`,
  `crypto.signing` (Ed25519), `crypto.aes_gcm` (AEAD: AES-128-GCM
  `encrypt`/`decrypt`, AES-256-GCM `encrypt256`/`decrypt256`),
  `crypto.ec_p256` (P-256 ECDH/ECDSA), `crypto.sealed` (data sealed to a
  key pair, ECIES on P-256: `new_key`, `seal(plain, public_key)`,
  `open(sealed, key)`, keys as text) — read `sdk/crypto/*.leo` directly
  for signatures; each is a thin, readable wrapper.
- **A node's secrets** (API keys, the REST gateway's key) go in a sealed
  file, never in code or on a command line: `leonardo-c secrets
  keygen/seal`, then start the node with `--secrets=<file>
  --secrets-key=<key-file>` (docs/cli-reference.md §1.5c, §2.2c).
- **`driver.contract`**: the pluggable Driver Model contract (storage/
  network drivers are hot-swappable) — only relevant if you're writing a
  custom driver, not ordinary application code; see
  `docs/driver-model.md`.
- **`tools.deploy.*`** (builder/signer/registry/scaler/updater/health/
  config/cluster/cli/oci), **`tools.network.*`** (mtls/policy),
  **`tools.model.*`** (downloader/registry) — programmatic
  build/sign/deploy automation. For interactive use, prefer the
  `leonardo-c deploy` CLI (§15) over calling these modules directly.

### 13.23 Error handling across the SDK

| Situation | Mechanism | Example |
|---|---|---|
| File doesn't exist | `Result` | `os.fs.open_read` |
| Host unreachable | `Result` | `net.tcp.connect` / `net.tls.connect` |
| Malformed JSON/YAML/regex | `Result` | `core.json.parse` / `core.yaml.parse` / `core.regex.compile` |
| Key not found in a map | `Option` | `HashMap.get` |
| Owning node unreachable for a `global` variable | `exception` | `GlobalVarError` |
| `sqrt` of a negative number | `exception` | `core.math.sqrt` |
| Index out of range | `exception` | `ArrayList.get` |
| Negative `factorial`/`pow_int` exponent | `exception` | `core.math` |
| Regex pattern/callback shape mismatch in `.scan()` | `exception` | `ScanMismatch` |

Handle `Result`/`Option` with `match` (or `when`/`is`/`otherwise`/`bail`,
§7). Handle `exception` with `try`/`catch` only when you genuinely can't
validate the input ahead of time. An unhandled `exception` aborts the
task and does **not** propagate across a node boundary — if an error is
something a remote caller should react to, it must be a `Result`, never
an `exception`.

---

## 14. Compiler diagnostics you will actually see

### Warnings (compile succeeds, code runs, but flagged)

- **W002** — `Any` written explicitly anywhere (parameter, variable,
  return type, cast, field). Nearly always means "use a real type or an
  `interface` boundary instead" (see §4).
- **W003** — the compiler's own type inference or codegen couldn't
  determine a precise type and fell back to `Any` (a pattern-match whose
  shape doesn't match the real type, indexing a non-`Array`, `.read()` on
  a non-`Stream`/`Cursor`, calling an unknown method). This is a strong
  signal that the surrounding code has a real type mismatch, not just a
  cosmetic warning to silence.
- **W001** — see the compiler's own message text; generally style/best-
  practice, not correctness.

`leonardo-c check`/`compile`/`run`/`build` all accept a trailing
`--strict` flag that promotes W002/W003 specifically from non-fatal
warnings into a compile failure (same warning text, plus a `--strict:`
summary line and a non-zero exit) — W001 is unaffected. Scope is the
entry file/files you named on the command line, never SDK modules
pulled in transitively to resolve cross-module calls. See
`docs/cli-reference.md` §1.2a for the full flag reference.

### Error codes you're most likely to generate

| Code | Trigger |
|---|---|
| E005 | type mismatch — expected one type, got another |
| E008 | wrong argument count for a constructor call |
| E009 | field access on a type that doesn't have that field |
| E010 | identifier/function not defined — typo or missing import |
| E011 | operator used with an incompatible operand type |
| E012 | reference to something not defined in the named module |
| E013 | accessing a `protected`/private symbol from outside its allowed scope |
| E014 | accessing an interface field from outside its own methods (§9 rule 1) |
| E018 | a C-ABI type (`CInt`, `*T`, …) used in a `public`/non-`sync`/serialized context (§12) |
| E019 | a non-`sync`/`local` call made inside a `try` block (§7) |
| E020 | a variadic function declares its own fixed parameter named `params` — collides with the implicit `params` array the compiler generates for its variadic arguments |
| E021 | a type name no module declares, wherever a type is written: a parameter, a return type, a variable, a field, a pattern binding (`Err(e: NoSuchType)`; there is no `RemoteException`: a failed `future fn` is `Err(e: String)`) |
| E023 | a `future fn`'s `Promise` result never `.await()`'d anywhere (§10, §11) |
| E024 | constructing a `private construct` interface from outside its module (§9 rule 5) |
| E025 | a variadic function passed as a first-class value (loses variadic-ness) |
| E026 | an `Err(e: SomeType)` match arm whose `SomeType` can never match — the callee is proven to only ever return `Err(OtherType, ...)` |
| E028–E029 | malformed `when` — E028 is a type mismatch between arms (or between an arm and the `_` default); E029 is `when` used outside its one legal position (var-decl initializer or `return` value) or missing its mandatory `_` default. (There is no E027 — it does not exist in the compiler; a non-`Bool` guard is **E005**, the ordinary type-mismatch code, not a `when`-specific one.) |
| E030–E032, E035, E036 | malformed `bail` (wrong operand type, used directly as a bare `return` expression instead of bound to a variable first) |
| E033 | malformed `otherwise` |
| E034 | `is` used outside a `when` guard |
| E037 | sibling `do` blocks both touch the same captured variable while both are still open (§11) |
| E038 | a statement between a `do` block's declaration and its own `.await()` touches that block's captured variable (§11) |
| E039 | a `do` block nested directly inside another `do` block (§11) |
| E040 | `.await()` used inside a `do` block's own body (§11) |
| E041 | blocking I/O called directly inside a `do` block's body (§11) |
| E042 | an unhandled `raise` reaching a `do` block's own edge (§11) |
| E043 | a `do` block's stack budget (1024 bytes) exceeded (§11) |
| E056 | a field read on an untyped `Err(e)` binding (`e.message`): `Result(T)` tracks only the value type, so the error's type is unknown — annotate it, `Err(e: CliError)` |
| E060–E071 | an `agent` that breaks a rule of its declaration (§11 "Agents: declaring one"; the full table is in the spec's "Agents") |
| E074 | `keep alive` after something that isn't a call of an agent, or `PersistentAgent(A)` naming no agent the module can see |
| E075 | `A.tokens(args)` or `h.prompt_tokens(...)` on an agent whose result isn't a `String`: only text streams |
| E072 | a cast no row of the cast table allows (`"true" as Bool`, `Option(Int) as Int`, a record `as Int`, a lambda `as Array(Int)`) — see §13.3 for casts through JSON |

Every error the compiler emits includes the file, line, the offending
token underlined, an explanation, and a suggested fix — read the full
message, not just the code.

---

## 15. CLI reference

```
leonardo-c run <file>                  compile and JIT-run (needs fn run())
leonardo-c build <folder|files...>     build all .leo modules, produce a package
leonardo-c check <file>                syntax + type-check only, no codegen
leonardo-c compile <file>              compile a single file to LLVM IR
leonardo-c weights <file>              static cost report (compute vs data-movement)
leonardo-c lex <file>                  tokenize and print tokens (debugging the compiler itself)
leonardo-c parse <file>                parse and print the AST
leonardo-c symtable <file>             print the symbol table
leonardo-c deps <file>                 print the dependency graph
leonardo-c cluster <list|shutdown|inspect> --node=host:port --ca=... --cert=... --key=...
leonardo-c deploy <build|sign|push|cluster|update|rollback|model|health|metrics|logs> [...]
```

Key flags:

| Flag | Effect |
|---|---|
| `--check` | build in check-only mode (no package output) |
| `-o` / `--output` <path> | output package path |
| `--emit-ir <dir>` | also dump each module's generated LLVM IR text |
| `--driver` | build as a driver package (`leonardo-c build --driver`) |
| `--lib` | build as an SDK library bundle |
| `--dep <zip>` | add an external dependency package |
| `--native-lib=<path>=<name>` | bundle a native `.so`/library into the package |
| `--cluster=enabled` | enable cluster mode (with `run`) |
| `--ca=<path> --cert=<path> --key=<path>` | mTLS identity for cluster mode |
| `--debug` / `-g` | gdb-friendly build — see §17 |

`leonardo run myapp.leo` is the fast path for local iteration: compiles
in-memory and executes immediately, no separate package file to manage.

---

## 16. Building and packaging

The normal cycle:

```bash
leonardo-c check myapp.leo          # fast syntax/type feedback, no codegen
leonardo-c run myapp.leo            # compile + execute in one step (needs fn run())
leonardo-c build myapp.leo -o app.zip   # produce a standalone package
```

**A build produces a `.zip` package** containing compiled module `.so`
files plus a manifest — this is what actually gets deployed/loaded, not
raw `.leo` source. `leonardo-c run` does this compilation in-memory and
skips writing a package to disk unless you ask it to.

**Running a pre-built package directly** (without going through
`leonardo-c`) uses the separate `leonardo` runtime binary:

```bash
leonardo <package.zip> <module.name> [--pkg=<dep.zip> ...] [--debug]
```

- `<module.name>` is the module's dotted path (matching its `module`
  declaration), not the filename.
- The runtime loads the SDK dependency automatically from its own
  bundled `sdk-lib/sdk.zip` unless you override with `--pkg=`.
- `--global-driver=<path>` / `--pkg=<path>` (repeatable) control which
  additional packages (drivers, dependencies) get loaded before your
  program's own module.

**Compiling imports SDK modules by reading real `.leo` source**, not a
precompiled index — `leonardo-c` walks up from your entry file (or the
current directory) looking for a literal `sdk/` directory to resolve
`import` statements. If you're building outside the Leonardo repo tree
(e.g. from a standalone distribution package, §18), the SDK source tree
must be present alongside your program for `import` resolution to work —
this is separate from the *compiled* `sdk.zip` the runtime reads.

---

## 17. Debugging with gdb

Compile with `--debug` (or `-g`) to get a build tuned for interactive
debugging:

```bash
leonardo-c build --debug myapp.leo
```

This changes three things versus a normal build:

1. **Every function call compiles as a direct call**, bypassing the
   scheduler's dispatch indirection — gdb sees the real call chain, not
   trampoline internals. Distributed dispatch is disabled under
   `--debug` (every call runs on the current node) — this is a debugging
   build, not for production/multi-node use.
2. **Compiles at `-O0`** instead of the normal optimization level, so
   functions aren't inlined/eliminated away — without this, a breakpoint
   on a small helper function may simply never fire because the call
   itself got optimized out.
3. **Emits real DWARF debug info** — line-number breakpoints and `print`
   on locals work, not just symbol-name breakpoints.

### Running under gdb

The runtime binary (`leonardo`), not `leonardo-c`, is the process you
attach to — it loads and JIT-dispatches the compiled package:

```bash
gdb --args leonardo myapp.leo.zip myapp.mymodule --debug
```

Inside gdb, packages are `dlopen`'d after attach, so pending breakpoints
must be enabled explicitly:

```gdb
(gdb) set breakpoint pending on
(gdb) break myapp.leo:12          # line breakpoint (needs --debug's DWARF)
(gdb) break myapp.helper          # symbol-name breakpoint (works even without --debug)
(gdb) run
(gdb) print some_local
(gdb) bt
(gdb) continue
```

### What `print` actually resolves

- `Int`/`Float`/`Bool`/`Byte` locals: full support, values print
  correctly at any point after they're stored.
- `String` locals: full support, including the actual text — gdb shows
  `{len = 11, data = 0x... "hello world"}`, kept correctly in sync across
  reassignment.
- `Array(T)` locals: resolve as a real struct (`length`, `borrows`
  visible directly); the underlying element buffer stays an opaque
  pointer (no per-element inspection yet).
- `type`/`interface` instance locals: resolve with real field values,
  including through nested composites and self-referential types (a
  linked-list-style type with a field of its own type) without gdb or the
  compiler hanging.
- Everything else (`Option`/`Result`/`Stream`/`Cursor`/`Fn`/`Ptr`/
  `Promise`) resolves to a raw pointer rather than erroring — still
  useful for null-checks/identity comparison, just not a structured view.
- **Function parameters that are never reassigned inside the function
  body are NOT visible to `print`** — they live in a machine register
  with no stack address, not a documented gap you can work around from
  the debugging side. If you need to inspect a parameter's value,
  temporarily reassign it to itself (`x = x`) near the top of the
  function to force it into a debuggable stack slot, or copy it into a
  local (`Int: x_dbg = x`).
- Locals inside lambdas and variadic functions have no line-level debug
  info yet — symbol-name breakpoints on them still work.

---

## 18. Distribution — a self-contained binary package

The repository's own `distribution/` folder is the template for shipping
Leonardo as a standalone toolchain with zero installed dependencies on the
target machine (no LLVM, no clang, no linker, none of the runtime's own
third-party libraries need to be present):

```bash
cargo build --release --manifest-path compiler/Cargo.toml
make -C runtime
distribution/build-linux-x64.sh
```

This produces `distribution/leonardo-linux-x64.tar.gz`, laid out as:

```
leonardo-linux-x64/
  leonardo-c                       compiler
  leonardo                         runtime loader
  runtime_lto.bc                   LLVM bitcode linked into every compiled program
  sdk.zip                          compiled SDK — flat copy, read by leonardo-c
  sdk-lib/sdk.zip                  compiled SDK — nested copy, read by leonardo
  default-driver/runtime-drivers.zip  default cluster driver, read by leonardo
  sdk/                             SDK SOURCE — read by leonardo-c to resolve imports
```

`sdk.zip` appears twice because `leonardo-c` and `leonardo` resolve it via
two independently-evolved binary-relative lookup conventions (flat next to
`leonardo-c`, nested under `leonardo`) — both binaries must stay in the
same directory as these assets for either lookup to succeed. The `sdk/`
SOURCE tree is a third, separate requirement — only `leonardo-c` reads it,
to resolve `import` statements against real `.leo` files; without it,
compiling anything that imports an SDK module fails with an unresolved-
import error even though the compiled `sdk.zip` is present.

Both binaries are fully statically linked (verify with `ldd` — expect
only `libc`/`libm`/`libstdc++`/`libgcc_s`; no `libLLVM`, no `liblld`, no
`libjemalloc`, no OpenSSL/libzip) and target a `GLIBC_2.34` floor,
covering effectively every current Linux distribution.

---

## 19. Testing Leonardo code

A `.leo` test file is an ordinary program using `core.testing`'s assertion
helpers, run like any other program:

```leonardo
module tests.mymodule_test

import core.testing
import myapp.mymodule

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    t.assert_eq_int("add(2, 3)", myapp.mymodule.add(2, 3), 5)
    t.assert_eq_string("greet()", myapp.mymodule.greet("Al"), "Hello, Al")
    t.assert_true("same record", myapp.mymodule.parse("x") == Item("x"))
    t.print_summary("mymodule tests")
    return when
        t.ok() => 0
        _ => 1
```

`TestReport` (`core.testing`) has `assert_true`/`assert_false`,
`assert_eq_int`/`_bool`/`_string`/`_float(…, epsilon)`, `total()`, `ok()`
and `print_summary(suite)`. Since `==` compares by value (§10 item 6),
`assert_true(name, a == b)` checks whole records, arrays and options.

Run it exactly like any other program: `leonardo-c run tests/mymodule_test.leo`.
For a compile-time-error test (asserting a specific `.leo` file fails to
compile with a specific error code), use `leonardo-c check <file>` and
inspect the exit code / error output — there's no separate special-cased
"expect compile failure" mode; the negative-test convention in this
repository is simply to build the fixture and assert the expected error
code appears in the output.

---

## 20. Common pitfalls checklist

Before treating generated Leonardo code as finished, check it against
this list:

- [ ] No `:` after a block-opening line (`fn foo() -> Int` not `fn foo() -> Int:`).
- [ ] Every non-single-line-arrow function body ends with an explicit `return`.
- [ ] No `while`/`for` — only `loop` + `match ... => break`.
- [ ] `Type: name` for declarations, never `name: Type`.
- [ ] No dict/map literal syntax — `HashMap(K, V)` from `core.datatype.HashMap`.
- [ ] No bare `Any` outside a genuine external-data boundary field.
- [ ] Interface fields never accessed from outside the interface's own methods.
- [ ] Constructor calls are fully positional or fully named, never mixed.
- [ ] `bail` result is bound to a variable first, never used directly as a `return` expression.
- [ ] Every `future fn` call's `Promise` result is `.await()`'d somewhere in the same function.
- [ ] No non-`sync`/non-`local` call inside a `try` block.
- [ ] `Result(T)` for anything a caller should be able to recover from; `exception` only for genuine invariant violations — never rely on `exception` crossing a distributed call. **`Result` takes exactly one type argument — `Result(T, E)` is never valid syntax, anywhere** (§4).
- [ ] `*T`/C-ABI scalar types confined to `sync`/`local`/`extern fn` signatures, never `public` or serialized fields.
- [ ] SDK usage matches the real module path (`core.strings`, not `strings`; `core.datatype.HashMap`, not `HashMap` bare).
- [ ] No `.unwrap_or()` or any other method on `Option`/`Result` — they have none; use `otherwise`/`bail`/`match`. (Chaining container methods, `arr.filter(...).map(...)`, does work.)
- [ ] `HashMap(K, V)` is constructed with its full named-field form (`hasher`/`index`/`keys`/`vals`/`count`/`cap`), never a bare `HashMap(K, V)()` — there is no shortcut constructor. See §21 for the exact idiom.
- [ ] Array/string length is `.len()` (the current, SDK-wide idiom); prefer `.get(i)` for indexed access over bracket `arr[i]` (bracket indexing parses and works, but real SDK code consistently uses `.get(i)`).
- [ ] `==` compares by value: a `type` by its fields, an `interface` by its `get_x` getters, `Array`/`Option` element by element; `Result` has no `==` (§10 item 6). In a `match`, a bare name always binds — compare with an `== expr` arm.
- [ ] A `public fn` (the only kind that can run on another node) reads no env var, file, clock or local log it wasn't given as a parameter, and writes no local file; otherwise make it `public local fn` (§11 "Where code runs").
- [ ] Every call to another service uses `net.http.request_with_timeout`; only idempotent calls are retried (§13.13).
- [ ] Independent model/HTTP calls run concurrently with `future fn` and are awaited once each; errors the caller acts on are returned as a typed `Result` (an uncaught exception in a `future fn` becomes an `Err(String)` describing it at `.await()`, meant for logs); a `future fn` returning `Result(R)` is unwrapped as `Result(Result(R))` (§11 "Agents").
- [ ] No variable named after a keyword (`start`, `close`, `push`, `loop`, …): it fails to parse.
- [ ] Side-effect helpers return `()` and are called as statements, not bound to dummy `Int:` variables; lists are built with `append`/`map`/`filter`, not recursive `concat` (§11 "Style").
- [x] Multi-field `exception` payloads (`raise Exc(a, b, c)` / `catch Exc(x: T1, y: T2, z: T3)`) — previously broken (every field silently bound to the first raised argument), now fixed and verified with 1/2/3-field payloads (§7).
- [x] ~~No named local variable declared without an initializer passed as a `type`/`interface` constructor argument~~ — re-verified on a clean build: this constructs fine and reads as a safe null; an earlier revision of this guide wrongly flagged it as a crash after testing against a stale binary (§10).
- [ ] Array destructuring patterns are only `[]`, `[head]`, or `[head, ...rest]` — `[a, b]` and `[a, b, ...rest]` (more than one bound head element) both fail to parse (§4/§7).
- [ ] No `=>` single-line arrow with a statement (assignment, `raise`, etc.) as its body — `=>` requires a single expression; use the block form (`=>` alone, indented body) instead (§6/§7).
- [ ] No lambda relied on to accumulate/mutate an outer scalar variable — capture is by value, frozen at lambda-creation time, and never writes back (§6). Reference-typed captures (`interface`, `Array(T)`) DO work for mutation through method calls.
- [x] Assigning a named top-level function to a `fn(...) -> ...`-typed variable and calling through that variable works correctly (`fn(Int) -> Int: f = my_fn; f(5)`) — an earlier revision of this checklist claimed this hangs; that was a testing-methodology error (a concurrent background `valgrind_sweep.sh` run had temporarily swapped the runtime binary), not a real bug. A bare named function passed directly as an argument with no variable in between (`nums.map(my_fn)`) is still not supported — assign it to a variable first.
- [ ] No `continue` keyword used or assumed — it doesn't exist; wrap the rest of the loop body in a guard `match` instead (§7).

---

## 21. Complete worked examples

### 21.1 `wordcount` — HashMap, recursion, file I/O, exceptions

This is adapted directly from this repository's own `tests/wordcount.leo`
— a real, compiling, running program — rather than invented from scratch,
specifically so every API call below is verified against actual SDK
signatures instead of guessed by analogy.

```leonardo
module examples.wordcount

import core.strings
import core.bytes
import crypto.hashing
import core.datatype.HashMap
import os.fs
import io.console

exception FileNotReadable

# HashMap(K, V) has no bare `HashMap(K, V)()` constructor — every field is
# required, named. `hasher` is caller-supplied (there is no default), and
# `core.datatype.HashMap.empty_index(cap)` builds the required starting
# index array. This exact shape is the idiom for every HashMap(K, V) you
# construct anywhere in Leonardo.
sync fn new_word_map() -> HashMap(String, Int)
    return HashMap(hasher: fn(k) => crypto.hashing.hash_str(k),
        index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

# There is no `.unwrap_or()` in Leonardo (Option(T) has zero methods at
# all — construction/matching only), and even a method that DID exist
# couldn't be chained directly off m.get(k)'s result anyway (the
# "unsupported MethodCall receiver" limitation, §4) — go through
# match/otherwise instead.
sync fn count_or_zero(m: HashMap(String, Int), k: String) -> Int
    match m.get(k)
        Some(n: Int) => n
        None         => 0

# Array(T) destructuring recursion — the idiomatic way to walk a list
# built from split_whitespace()/split(), rather than an index-counted loop.
local fn tally(words: Array(String), counts: HashMap(String, Int)) -> HashMap(String, Int)
    match words
        []              => counts
        [w, ...rest] =>
            counts.set(w, count_or_zero(counts, w) + 1)
            return tally(rest, counts)

fn process_file(path: String) -> HashMap(String, Int)
    match os.fs.open_read(path)
        Err(e: IOError) =>
            io.console.eprintln("cannot read '" + path + "': " + e.message)
            raise FileNotReadable()
        Ok(f: File) =>
            Array(Byte): raw = f.read_all()
            f.close()
            String: text = core.bytes.to_string(raw)
            Array(String): words = core.strings.split_whitespace(text)
            return tally(words, new_word_map())

public fn run() -> ()
    HashMap(String, Int): counts = process_file("input.txt")
    io.console.println("Unique words: " + (counts.len() as String))
    return ()
```

This exercises: the real `HashMap(K, V)` construction idiom (no shortcut
constructor exists), `Array(T)` destructuring recursion (`[]`/`[w,
...rest]`), the `Option(T)`-chaining pitfall called out explicitly rather
than silently avoided, `os.fs.open_read`/`File`/`IOError` file I/O, and
`exception`/`raise` for a genuinely unrecoverable condition — the shapes
an LLM will use in the large majority of real Leonardo programs. Compare
against the actual `tests/wordcount.leo` in this repository if in doubt
about any detail here.

### 21.2 Concurrency — `do` blocks, reference-capture aliasing, and divergent exits

`wordcount` never touches concurrency. This example is adapted from this
repository's own `examples/demo_do_blocks.leo` and exercises three things
none of §21.1 does: two `do` blocks actually running at once, a captured
`interface` mutated by reference (not copied) inside a block, and one
block's `.await()` feeding a later block's input.

```leonardo
module examples.concurrency_tour

import io.console

interface Counter
    Int: n

    fn bump()
        n = n + 1
        return ()

    fn value() -> Int
        return n

# Two `do` blocks start running concurrently with the rest of the function
# and with each other. Each `.await()` blocks only until ITS OWN block
# finishes — awaiting `left` does not wait for `right`.
fn sum_and_product() -> ()
    do left
        Int: sum = 0
        Int: i = 0
        loop
            match i > 100
                true  => break
                false =>
                    sum = sum + i
                    i = i + 1
        return sum
    do right
        Int: product = 1
        Int: i = 1
        loop
            match i > 10
                true  => break
                false =>
                    product = product * i
                    i = i + 1
        return product
    Int: sum_result = left.await()
    Int: product_result = right.await()
    io.console.println("sum 0..100 = " + (sum_result as String))
    io.console.println("10! = " + (product_result as String))
    return ()

# `do` blocks capture free variables by reference, not by snapshot — the
# SAME Counter memory the caller sees. Mutating it inside the block is
# visible through the original variable after `.await()` returns; this is
# NOT true of a plain function argument passed by value.
fn capture_is_alias() -> ()
    Counter: c = Counter(n: 0)
    do worker
        c.bump()
        c.bump()
        c.bump()
        return c.value()
    Int: seen_inside = worker.await()
    io.console.println("returned from block = " + (seen_inside as String))
    io.console.println("read from original c = " + (c.value() as String))
    return ()

# A block's own `.await()` closes its borrow window, so a later `do` block
# can freely depend on an earlier one's result — sequential dependency
# with no special syntax beyond ordinary variable use.
fn chained(x: Int) -> ()
    do a
        return x * 2
    Int: doubled = a.await()
    do b
        return doubled + 1
    Int: result = b.await()
    io.console.println((x as String) + " -> " + (doubled as String) + " -> " + (result as String))
    return ()

public fn run() -> ()
    sum_and_product()
    capture_is_alias()
    chained(21)
    return ()
```

This exercises: true concurrent execution of two `do` blocks (not
sequential — `left` and `right` both run before either `.await()`),
capture-by-reference semantics for an `interface` (the single biggest
surprise for anyone assuming Python/Java capture-by-value closures), and
sequential composition of `do` blocks via `.await()`. Verified by actually
running it: `sum 0..100 = 5050`, `10! = 3628800`, `returned from block = 3`
/ `read from original c = 3` (proving the alias, not copy, claim), `21 ->
42 -> 43`.

**Divergent exit shapes work too** — a `do` block's branches don't have to
agree on one return shape. `docs/labeled-do-design.md` describes a `do`
block whose arms return genuinely different shapes (one `return Ok(x)`,
another `return None`), consumed by the caller as an anonymous closed
variant via an ordinary `match`:

```leonardo
fn divergent(should_succeed: Bool, x: Int) -> ()
    do worker
        match should_succeed
            true  => return Ok(x * x)
            false => return None
    match worker.await()
        Ok(v: Int) => io.console.println("Ok(" + (v as String) + ")")
        None       => io.console.println("None")
    return ()
```

Verified by actually running `examples/demo_do_blocks.leo` (which
contains exactly this pattern): `divergent(true, 7)` prints `Ok(49)`,
`divergent(false, 7)` prints `None`. (An earlier revision of this
document claimed this fails with a `ClosedVariant do-block codegen is
not yet implemented` error — that does not reproduce on a properly
rebuilt compiler/runtime; like the constructor-argument finding above,
it was a stale-binary testing artifact from a session that hadn't yet
rebuilt from scratch, not a real gap. `tests/sdk_do_block_test.leo`'s own
description — "Phase 5 runtime + Phase 6 codegen, incl. ClosedVariant" —
already said as much.)
