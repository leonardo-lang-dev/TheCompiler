# Leonardo — Language Specification

## Vision

Leonardo is a functional programming language with Python-like syntax, designed to run distributed code on clusters without requiring manual creation of services or microservices. Distribution is transparent to the programmer.

---

## Syntax Principles

- **Indentation** required for blocks
- **No `:`** after declarations — indentation does all the work
- **`[]`** for arrays
- **Explicit `return`** in indented blocks — required, compile error if missing
- **`=>` on a single line** — implicit return of the expression. This
  applies only where the match can actually be the function's result: the
  transitively-last statement of the body, outside any `loop`. Everywhere
  else (mid-body, inside a loop, inside a `sync` block) the arm's value is
  discarded — write `()` when there is nothing to do.
- **`()`** — empty value, no operation
- **`->`** — return type in a function signature

---

## Module System

### Filesystem conventions

```
src/
    myapp.leo               → module myapp
    utils/string.leo        → module utils.string
    utils/math.leo          → module utils.math
    data/models/user.leo    → module data.models.user
```

The file name is the module name. The compiler verifies that the `module` declaration matches the path — compile error otherwise.

### Module structure

```
module myapp

import utils.string
import utils.math.add
import data.models.user.User

type User(name: String, age: Int)
stream prices(value: Decimal)
exception InvalidData

public fn api(data: Array(Byte)) -> HashMap(String, Int)
    ...

fn internal(x: Int) -> Int
    ...
```

**Required order:**
1. `module` — module declaration
2. `import` — dependencies from other modules
3. Definitions — types, streams, exceptions, functions

### Visibility

| Modifier | Visibility |
|---|---|
| **public** | entire cluster — explicitly declared |
| **protected** | modules in the same package only — same module prefix up to the parent (e.g. `pkg.sub.app` and `pkg.sub.lib` are both in package `pkg.sub`) |
| *(default)* | current module only — implicit |

`protected` applies to functions and streams (not to plain module-level
variables). On a function it composes with `local`/`sync`/`future`/
`future local` exactly like `public` does: `protected fn`, `protected
local fn`, `protected sync fn`, `protected future fn`, `protected future
local fn`. It is incompatible with `public` itself — a call site outside
the caller's package that reaches a `protected` function fails to
compile.

**`type`/`interface` follow the same `public`/default-private rule as
`fn`** — `public type Foo(...)`/`public interface Foo` are visible from
any module; `type Foo(...)`/`interface Foo` (no modifier) are visible only
from the module that declares them. Referencing a non-public `type`/
`interface` by name from a different module — as a parameter type, return
type, field type, or nested inside a generic type argument like
`Array(Foo)` — is **E044**, a compile error, not a silent miscompile or a
warning. This is a genuinely different question from `private construct`
(below): a `public interface` with `private construct` keeps its name
usable from other modules (as a type, in a signature) while still
rejecting `Foo(...)` construction there — visibility of the NAME and
visibility of CONSTRUCTION are independent.

---

## Base Types

### Scalar types

| Type | Description |
|---|---|
| `Int` | 64-bit integer |
| `Float` | 64-bit floating point |
| `Decimal` | arbitrary precision — monetary values etc. |
| `Bool` | true / false |
| `String` | UTF-8 character sequence |
| `Byte` | single byte |
| `Any` | boundary type — only for unstructured external data (see Any section) |

### Structural types

| Type | Description |
|---|---|
| `Array(T)` | ordered sequence of elements of the same type |

Key-value storage is **not** a compiler builtin — use `HashMap(K, V)` from
`core.datatype.HashMap`, an SDK generic interface written in Leonardo (see
`sdk/core/datatype/HashMap.leo`). It monomorphizes like any other generic
interface, so there is no codegen advantage to making it a language keyword:
unlike `Array(T)`, it has no dedicated runtime struct/ABI for the compiler
to special-case (its `index`/`keys`/`vals` fields are themselves `Array`s).

### Functional types

| Type | Description |
|---|---|
| `Option(T)` | `Some(T)` or `None` — no null |
| `Result(T)` | `Ok(T)` or `Err(e)` — errors as values. Written with **one** type argument: the error's type isn't part of the type (see the note below the table) |
| `()` | unit type — no value |
| `fn(A, B) -> C` | function type — function from A,B to C |
| `Stream(T)` | stream type — data channel of type T |
| `Cursor(T)` | node-local read handle from `stream.subscribe()`, `.read()` yields `Option(T)` — never serialized across nodes |

**`Result` takes exactly one type argument.** `Result(T, E)` doesn't parse
(`atteso ')', trovato ','`): only the value type `T` is part of the type, and
the error's type is not tracked (v1). Where this document writes
`Result(T, E)` in prose or a table, it means a `Result(T)` whose errors are
`E` values. Because the error type isn't tracked, name it where you take the
error apart: `Err(e: ParseError)`, or the mapper's parameter in `bail
fn(e: ParseError) => ...`. A field read on an unannotated `Err(e)` is error
**E056**.

`Cursor(T)` also has `.read_timeout(ms) -> Option(T)`: blocks up to `ms`
milliseconds for new data. `Some(T)` if data arrived before the deadline,
`None` on a clean stream close (identical to `.read()`'s own None case),
and a genuine timeout raises `runtime.TimeoutError` rather than returning
a value — a timeout is not "no data", it's "the wait itself failed".

> Leonardo has no `null` — use `Option(T)`.

---

## Foreign Function Interface (FFI)

FFI is the controlled boundary between Leonardo and the outside world —
Leonardo is not a wrapper around C functions; `extern` declares exactly
the symbols crossing that boundary and nothing else.

### Pointer types — C-style `*` and `&`

Pointers use C-style syntax because it is familiar and precise:

| Construct | Meaning |
|---|---|
| `*T` | pointer-to-`T` type (in type position) |
| `&var` | address of `var` — pass by reference (in expression position) |
| `*` vs `*T` | the parser disambiguates by context: `*` in type position means pointer, in expression position means multiplication |

```
extern fn leo_malloc_typed(size: Int, free_fn: fn(*()) -> ()) -> *()
extern fn leo_free(p: *()) -> ()

# Out-parameter C idiom:
Int: result = 0
some_c_fn(&result)   # passes *Int — C writes through the pointer
```

`*T` has restricted semantics:

- **Not serialisable** — never crosses a node boundary
- **Not distributable** — the typechecker rejects `*T` in `public` or
  non-`sync` function signatures
- **FFI and internal implementation only** — wrap it in a `type` or
  `interface` to expose a typed API

### `extern fn`

```
extern fn malloc(size: Int) -> *()
extern fn free(p: *()) -> ()
extern fn leo_malloc_typed(size: Int, free_fn: fn(*()) -> ()) -> *()
extern fn leo_free(p: *()) -> ()
```

- The compiler emits an LLVM `declare` — no implementation in the module
- `fn(*()) -> ()` as an argument translates directly to an LLVM function
  pointer
- `*()` is an opaque pointer (equivalent to C's `void *`)

An `extern` block groups FFI declarations together:

```
extern
    fn leo_malloc_typed(size: Int, free_fn: fn(*()) -> ()) -> *()
    fn leo_free(p: *()) -> ()
```

### Named native libraries — `extern "system:..."` / `extern "bundled:..."`

By default an `extern fn` resolves against a symbol already linked into
the fixed runtime binary. An `extern` block can instead name the library
that provides its symbols with a string right after `extern`:

```
extern "system:libcurl.so.4"
    fn curl_easy_init() -> *()
    fn curl_easy_perform(handle: *()) -> Int

extern "bundled:libllama.so"
    fn llama_load_model(path: *CChar) -> *()
```

- **`system:<name>`** — resolved with `dlopen(name, RTLD_GLOBAL)` at
  load time, from the OS's standard library search path (same category
  as libraries already linked into the runtime, e.g. `libssl`/
  `libcrypto`/`libzip`).
- **`bundled:<name>`** — the library's bytes are embedded in the
  package zip (`native/<name>`), supplied at build time with
  `leonardo-c build --native-lib=<path>=<name>`, and `dlopen`-loaded at
  package load — no dependency on the target machine already having the
  library installed.

A library's name differs between systems. Each `<os> "<source>"` pair
after the first string replaces it when building for that system; the
first string stays the default:

```
extern "system:libc.so.6" windows "system:ucrtbase.dll"
    fn atoi(s: *CChar) -> CInt
```

`<os>` is one of `linux`, `windows`, `macos`, `android`, `ios`; naming one
twice on the same line, or another name, is a parse error. The source is
chosen at build time, for the build's `--target`; the package records only
that one. On Windows the compiler makes the library's import library from
the functions the block declares (no vendor `.lib` is needed), and the
runtime loads a `system:` library from System32 or the directory of
`leonardo.exe`, never from the current directory or `PATH`. The function
names themselves are the same on every system: where they differ (POSIX
`strdup` is `_strdup` on Windows), use a name both systems have.

### C-ABI types — `CChar`/`CShort`/`CInt`/`CLong`/`CSizeT`/`CFloat`/`CDouble`

Leonardo's native scalar types have fixed widths not necessarily
compatible with the real C ABI: `Int` is always `i64`, `Float` is always
`double` — many real C APIs use 32-bit `int`, 32-bit `float`, `size_t`,
`short`. Passing a Leonardo `Int`/`Float` straight into a C function
expecting a different width silently corrupts the calling convention,
not just the value. The C-ABI types expose the exact C width:

| Type | LLVM width |
|---|---|
| `CChar` | i8 |
| `CShort` | i16 |
| `CInt` | i32 |
| `CLong` | i64 |
| `CSizeT` | i64 (unsigned) |
| `CFloat` | float (32-bit) |
| `CDouble` | double (64-bit) |

Conversions are explicit, never implicit: `Int.to_c_int()`/
`.to_c_long()`/`.to_c_short()`/`.to_c_sizet()`, `Float.to_c_float()`/
`.to_c_double()`, and the inverse `CInt.to_int()`/`CFloat.to_float()`/
etc. Same-width pairs (`Int`↔`CLong`, `Int`↔`CSizeT`, `Float`↔`CDouble`)
are bit-identical — no LLVM instruction emitted, the value passes
through unchanged.

C-ABI types are valid **only** in: `extern fn` signatures, `sync fn`/
`local fn` signatures (guaranteed local, never serialized), and local
variables. The typechecker rejects them (**E018**) in default/`public`/
`protected` `fn` signatures (potentially distributed by the scheduler —
would require serialization, which C-ABI types don't support) and as a
field of `type`/`interface` (always serializable).

`*T`/`String`/`Array(Byte)` have direct views to/from the C
representation: `String.to_cstr() -> *CChar` (an independent copy,
frame-owned — not the same pointer, to avoid a double-free if the C side
frees or retains the buffer), `*CChar.to_leo_string() -> String` (same
copy, the reverse direction), `Array(Byte).as_raw() -> *CChar` (a
zero-copy view into the array's existing contiguous buffer — borrowed,
not owned: valid only until the array is mutated or freed; use the
array's own `.len()` for the length).

---

## `type` vs `interface`

Leonardo has two constructs for custom types with distinct semantics.

### `type` — simple record

Record without behaviour. Public fields. Serialization only. No methods.

```
type Point(x: Int, y: Int)
type Task(id: Int, payload: String)
```

Positional constructor: `Point(3, 4)` or named: `Point(x: 3, y: 4)`.

Use `type` for pure data that travels between functions without associated logic.

Like `interface` (below), `type` is visible only from its own declaring
module by default — `public type Point(x: Int, y: Int)` for cross-module
use, or E044 the moment another module references `Point` by name (as a
parameter/return/field type, or nested in a generic argument). This is
independent of "public fields": a field is always readable/writable on any
instance you can legally obtain, whether or not the type name itself is
`public` — the two are different axes (can I NAME this type from here? vs.
can I read/write a FIELD on a value of this type I already have?).

### `interface` — encapsulated type with behaviour

`interface` is the primary mechanism for custom types with state and behaviour.

**Fundamental properties:**

1. **Private fields** — fields are accessible only from functions, lambdas, and streams defined inside the interface. No direct external access — `user.name` is a compile error.
2. **Declared and implemented in the same module** — no abstract cross-module interfaces.
3. **Can contain** — scalar fields, functions, lambdas, streams.
4. **Parameterisable** — supports type parameters for generics: `interface Container(T)`.

```
interface User
    String: name
    Int: age
    fn(String) -> Bool: validator

    fn greet() -> String
        return "Hello, " + name

    fn birthday()
        age = age + 1
        return ()

    fn validate(input: String) -> Bool
        return validator(input)

    stream activity(String)
        loop
            match age > 0
                true  => push name + " active"
                false => pause
```

### Constructor

Positional or named, as for `type`:

```
User: u = User("Alice", 30, fn(s: String) => s.len > 0)
User: u = User(name: "Alice", age: 30, validator: fn(s: String) => s.len > 0)
```

#### `private construct` — restricting construction to the declaring module

An interface body can opt in to `private construct` as its very first
line:

```
interface Session
    private construct

    String: token

    fn valid() -> Bool
        return token.len > 0
```

`private construct` only ever restricts CONSTRUCTION — it says nothing
about whether the interface NAME itself can be referenced from another
module at all; that's `public interface` (above), a separate, orthogonal
question. On a `public interface Session` with `private construct`, the
name stays usable as a parameter/field/return type from other modules
while `Session(...)` construction from outside the declaring module is
rejected (**E024**); on a plain (non-`public`) `interface Session`, the
name isn't visible from another module in the first place (**E044**),
regardless of whether `private construct` is present. Same-module
construction is unaffected either way, so a factory function declared
alongside the interface can still build instances freely and hand them
out. `construct` is not a reserved word; it is only meaningful in this
exact position.

### External access

Only through the interface's methods — never direct field access:

```
# CORRECT
String: greeting = u.greet()

# COMPILE ERROR
String: n = u.name
```

---

## Interface — Distributed Call Semantics

**All calls block the caller until return.** The programmer writes sequential code. "Async" means the scheduler chooses which node to run on — not that the caller continues without waiting.

### Pass by reference vs serialisation

| Function type | How the interface is passed | Write-back on return |
|---|---|---|
| `sync fn` | reference (same thread) | none |
| `local fn` | reference (same node) | none |
| `fn` (default) — local node | reference | none |
| `fn` (default) — remote node | serialise fields → send to node | remote node serialises updated fields → sends back → caller overwrites its own fields (`patch`) |

```
User: u = User(name: "Alice", age: 30)
rename(u, "Bob")     # caller blocks — scheduler decides local or remote
                     # after return: u.name is "Bob" in both cases
log(u.greet())       # this line does not execute until rename() has returned
```

### `const` parameter — read-only

The `const` modifier on an interface parameter indicates the function will not modify the fields. The scheduler skips the write-back on return — an optimisation for remote calls.

```
fn describe(const u: User) -> String   # no write-back
    return u.greet()

fn rename(u: User, name: String)       # write-back on return
    u.set_name(name)
    return ()
```

### What gets serialised

- **Scalar fields and value types** (`Int`, `Float`, `Bool`, `String`, `Array`, `Map`, etc.) → serialised
- **Functions and lambdas** → NOT serialised; code is registered in the Symbol Table on every node at bootstrap
- **Streams** → passed by handle (reference to the Stream Manager)

The compiler generates three primitives for each `interface`:
```
serialize(iface, buf)         → writes fields to buffer
deserialize(buf, iface_out)   → reconstructs fields from buffer
patch(original, updated)      → overwrites only the caller's fields
```

### JSON codec — `deserialize_json`/`deserialize_json_string`/`serialize_json`

A second, independent codec targets `core.json` instead of the binary wire
format, for decoding genuinely untrusted external input (a REST request
body, a config file) directly into a typed `interface`/`type` — no manual
`JsonValue.get(...)` field-by-field unpacking required:

```
TypeName.deserialize_json(j: JsonValue)     -> Result(TypeName)
TypeName.deserialize_json_string(text: String) -> Result(TypeName)
instance.serialize_json()                   -> String
```

Unlike the binary `deserialize` above (wire corruption is treated as a bug,
never a `Result`), JSON is untrusted input by nature — a missing or
wrong-typed field decodes to `Err(JsonError)` rather than panicking or
silently defaulting. Field-type support matches the binary codec: scalars
direct, `Array(T)`/`Option(T)` recurse, a same-module nested `type`/
`interface` recurses into its own JSON codec; `Result(T)` and generics/`Any`/
`Fn` fields are a compile error (`Result(T)`'s Err type isn't statically
known, for the same reason the binary codec rejects it). `Option(T)` fields
treat both an absent JSON key and an explicit `null` as `None`. No
`import core.json` is required to use any of the three methods.

**Schema-less JSON: `core.json.JsonValue` fields.** A `JsonValue` field is
written as the JSON it holds and read from any JSON value: object, array,
string, number, boolean or `null`. That is how a typed record carries a
fragment no fixed type can describe, such as a JSON Schema, a webhook
payload or an LLM tool call's arguments:

```
type Envelope(model: String, response_format: JsonValue)

Envelope("m", schema).serialize_json()   # {"model":"m","response_format":<schema, verbatim>}
```

- **The round trip** `deserialize_json_string` → `serialize_json` keeps that
  member as it was.
- **`Option(JsonValue)` and `Array(JsonValue)`** work too. A `None` is
  written as `null`, and a `null` or absent member reads as `None`.
- **A `JsonValue` itself:** `.serialize_json()` is `core.json.stringify`,
  `JsonValue.deserialize_json_string(text)` is `core.json.parse(text)`, and
  `JsonValue.deserialize_json(v)` is an independent copy of `v`.
- **Before 0.5.1** a `JsonValue` field went through the codec as the
  record it is internally (`tag`, `bool_val`, ...).

```
type Address(city: String, zip: Int)

Result(Address): a = Address.deserialize_json_string("{\"city\":\"Rome\",\"zip\":100}")
match a
    Ok(addr: Address) => log(addr.city)
    Err(e: JsonError)  => log("bad input: " + e.message)
```

**A top-level JSON array: `Array(T)`.** An array has the same codec, for
any element type a field of type `Array(T)` could have: records, scalars,
`Option(T)`, nested arrays, `JsonValue`.

```
xs.serialize_json()                                   -> String
Array(Item).deserialize_json_string(text: String)     -> Result(Array(Item))
Array(Item).deserialize_json(j: JsonValue)            -> Result(Array(Item))
```

```
type Item(name: String, qty: Int)

Array(Item): xs = [Item("pen", 2), Item("ink", 1)]
xs.serialize_json()      # [{"name":"pen","qty":2},{"name":"ink","qty":1}]

match Array(Item).deserialize_json_string(body)
    Ok(items: Array(Item)) => log(items.len() as String)
    Err(e: JsonError)      => log("bad input: " + e.message)
```

- **Errors:** a bad element reports the element's own problem, such as
  `field 'qty': expected a number`. Input that is not an array reports
  `field 'Array(Item)': expected an array`.
- **Before 0.5.1** only a record had a codec. A JSON array had to be
  wrapped in one: `xs.serialize_json()` failed with E012, and
  `Array(Item).deserialize_json_string` failed with E010.
- **Two more errors since 0.6:** a `null` where a value is expected
  reports `field 'qty': null value` (before, the type's own error, such as
  `expected a number`), and a record read from anything but an object
  reports `field 'Item': expected an object` (before, its first field was
  `missing field`).

### Casts through JSON — `as`

`as` converts between any two types the JSON codec handles, by going
through JSON: the value is serialized, then read back as the target type.
A `JsonValue` is the bridge. Every cast is checked against the cast table
(`docs/cast-table.md`); this row is the last one tried.

```
x as JsonValue      -> JsonValue      # never fails
v as T              -> Result(T)      # v a JsonValue: decoded directly
x as T              -> Result(T)      # any other pair: through JSON
```

```
import core.cast

type Point(x: Int, y: Int)
type Pair(y: Int, x: Int)

match Point(1, 2) as Pair                    # Ok(Pair(y: 2, x: 1)): by field name
    Ok(p: Pair) => ...
    Err(== core.cast.MISSING_FIELD) => ...
    Err(e: String) => ...

JsonValue: n = 42 as JsonValue               # the JSON number 42
Result(Int): i = n as Int                    # Ok(42)
Result(Array(Float)): fs = [1, 2] as Array(Float)
```

- **The `Err` is a `String`**, like every fallible cast's, and always one
  of the constants of `core.cast`: `NULL_VALUE` (a `null`, and the target
  isn't an `Option`), `MISSING_FIELD`, `WRONG_TYPE`, `OUT_OF_RANGE` (an
  `Int` beyond 64 bits, a `Byte` outside 0-255). Compare against the
  constant with a value pattern, never against its text. Which field
  failed is not in the error.
- **A scalar is a plain JSON value**, without a wrapper: `42 as JsonValue`
  is `42`, a NaN or an infinity is `null`, and `"{}" as JsonValue` is the
  JSON string `"{}"`, not an object (parsing text stays `core.json.parse`).
- **The rows of the table win:** `Int as String` is still `"42"`, and two
  scalars without a row of their own (`"true" as Bool`) are an error.
- **Compile errors (E072):** a pair no row matches, such as a lambda to an
  `Array`, an `Option(T)` to a scalar (unwrap it with `match`, `otherwise`
  or `bail`), or two types whose JSON could never match: a record is a
  JSON object, so `Point(1, 2) as Int` is rejected, not left to fail at
  run time. The same type on both sides is no conversion: the value itself.
- **Cost:** the value is copied through JSON text, in proportion to its
  size. The result shares nothing with the source.
- No `import core.json` is needed; `import core.cast` only to name the
  constants.

### YAML codec — `deserialize_yaml`/`deserialize_yaml_string`/`serialize_yaml`

Same shape and same field-type support as the JSON codec above, targeting
`core.yaml` instead:

```
TypeName.deserialize_yaml(y: YamlValue)         -> Result(TypeName)
TypeName.deserialize_yaml_string(text: String)  -> Result(TypeName)
instance.serialize_yaml()                       -> String
```

`core.yaml` parses (and this codec emits) a documented SUBSET of YAML —
block mappings/sequences, single/double-quoted and unquoted scalars,
comments — not flow style (`{a: 1}`/`[1, 2]`), anchors, or multi-document
streams (see `sdk/core/yaml.leo`'s own header comment for the exact
scope). One consequence worth knowing: since the subset has no flow-style
empty-collection literal, an empty `Array(T)` field encodes the same way
as an absent one (a bare `key:` with nothing under it) and decodes back
to a genuine zero-length array — indistinguishable on the wire from
"key present, no items" vs. "key omitted" for a non-`Option` field, which
is fine (`Err` still fires for a genuinely REQUIRED field that's fully
absent), but worth remembering if a YAML document's own shape matters
elsewhere.

```
Result(Address): a = Address.deserialize_yaml_string("city: Rome\nzip: 100")
match a
    Ok(addr: Address) => log(addr.city)
    Err(e: YamlError)  => log("bad input at line " + (e.line as String) + ": " + e.message)
```

---

## Interface — Generics (Parameterisation)

Interfaces can be parameterised with one or more types. The compiler uses **monomorphization**: each concrete instantiation (`Box(Int)`, `Box(String)`) produces a distinct LLVM type and distinct methods. There is no type erasure — the generated code is equivalent to what you would write by hand for each concrete type.

### Declaration

```
public interface Box(T)
    T: value

    public sync fn get() -> T
        return value

    public sync fn set(new_val: T)
        value = new_val
        return ()
```

### Instantiation

The type annotation on the LHS drives type inference for the constructor:

```
Box(Int): a = Box(value: 42)      # T = Int
Box(String): s = Box(value: "hi") # T = String
```

The constructor alone (`Box(value: 42)`) is not sufficient: the compiler needs the `Box(Int):` annotation to know which concrete type to instantiate.

### Methods that return the same generic type

```
public interface Stack(T)
    T: top
    Int: depth

    public sync fn peek() -> T
        return top

    public sync fn push(item: T) -> Stack(T)
        return Stack(top: item, depth: depth + 1)
```

Usage:

```
Stack(Int): s0 = Stack(top: 0, depth: 0)
Stack(Int): s1 = s0.push(10)
Stack(Int): s2 = s1.push(20)
Int: v = s2.peek()   # returns 20
```

### Factory functions with generic type

```
public sync fn make_int_box(v: Int) -> Box(Int)
    return Box(value: v)      # concrete type inferred from declared return type

public sync fn empty_stack() -> Stack(Int)
    return Stack(top: 0, depth: 0)
```

When the return type is `Box(Int)`, the compiler uses that type as a hint for the generic constructor `Box(value: v)`.

### `const` parameter with generic type

```
public sync fn peek_int(const b: Box(Int)) -> Int
    return b.get()    # no write-back — const
```

### Structural conformance

Conformance is **structural** (Go-style): if a type has the required methods, it satisfies the interface — no explicit declaration needed. Implemented for **non-generic interfaces** used as parameter constraints ("traits") — an `interface` with **zero fields and at least one method**:

```
interface Sendable
    fn send_bytes(data: Array(Byte)) -> Int
        return 0

    fn close() -> Int
        return 0

interface TcpLike
    Int: handle

    fn send_bytes(data: Array(Byte)) -> Int
        return data.len()

    fn close() -> Int
        return handle

# TcpLike is never declared to "implement" Sendable — it just has the
# right methods, so it satisfies it.
fn describe(x: Sendable) -> Int
    return x.close()
```

An interface with any fields (e.g. `TcpLike` above) stays **nominal** as always — structural matching only ever applies on the trait (parameter-type) side, never the argument side. The zero-field-plus-≥1-method rule needs no new keyword: a zero-field interface has no constructor arguments worth passing today, so this is backward compatible by construction.

**Known limitation — no signature-only method syntax.** The grammar has no body-less ("abstract") method declaration (the `Functor(T)`/`Foldable(T)` shape shown in earlier drafts of this section never actually parsed — every `fn` inside an `interface` body requires a full block). A trait's own methods therefore need a placeholder body (e.g. `return 0`), which is never actually executed by either dispatch mechanism below.

**Two dispatch mechanisms, chosen per call site, not per trait.** A call through a trait-typed *parameter* is resolved at compile time: the calling function is monomorphized once per distinct concrete argument type ever passed at that call site (see `docs/sdk-runtime.md` for the codegen mechanism) — there is no indirection at the call itself, and the trait's own compiled body stays dead code. This breaks down the moment a conforming value is stored somewhere with a *static* trait type and read back where the concrete type is no longer known at that read site — `Array(CustomMetric).get(i).name()` being the motivating shape, since nothing at `.get(i)` remembers which concrete type was appended. For that case, `.append()` into a trait-typed `Array(T)` boxes the value into a small `{ vtable, data }` cell (a "trait object"), and a method call whose receiver is still trait-typed at that point dispatches indirectly through the box's vtable instead. Both mechanisms coexist; which one applies is determined structurally (is the concrete type still known at the call site, or not), never a choice the developer makes. See `docs/ownership.md` §9c for the ownership contract of the boxed case.

**v1 scope — non-generic traits only.** `Foldable(T)`-style generic trait constraints (`c: Foldable(Int)`, unifying a type parameter during structural matching) are **not implemented** — they remain future work. Every trait usable today has zero type parameters.

---

## `Any` — Boundary Type

`Any` is NOT a substitute for generics. It is the type for unstructured external data entering the system at the boundary with the external world (TCP reads, HTTP parsing, binary files).

**Rules:**
- Valid as a field in an `interface` or as a parameter of conversion functions
- An internal function should never return `Any`
- `Any` must be contained in an `interface` — never exposed directly to business code

The correct pattern: `Any` enters → the `interface` encapsulates it → exposes only typed methods:

```
interface HttpRequest
    Any: raw_body
    HashMap(String, String): headers
    String: method
    String: path

    fn body_as(T: interface) -> Result(T)
        return T.from_any(raw_body)

    fn header(name: String) -> Option(String)
        return headers.get(name)
```

The caller sees only `body_as()` and `header()` — never `raw_body` directly.

---

## Variable Declarations

Syntax: `Type: name` or `Type: name = value`

```
Int: counter
String: name = "Leonardo"
Any: value
Stream(String): s
fn(Int) -> Int: transform
```

### Modifiers

**At module level:**

| Modifier | Description |
|---|---|
| `static` | shared across all calls on the same node — node-local, zero network (see "`static` vs `global`" below) |
| `global` | cluster-distributed — reads/writes dispatch to a runtime-selected driver package |
| `const` | immutable constant |

```
static Int: counter = 0
global Int: total = 0
const Float: PI = 3.14159
```

**At function, stream, block level:**

`static` persists across calls on the local node. `const` is a local constant.

```
fn compute(a: Int, b: Int) -> Int
    static Int: calls = 0
    const Int: limit = 100
    Int: result
    return result
```

**No shadowing (E076).** A name is declared once per function body: a
declaration of a name the body already has — a parameter, or a local of
the same block or an enclosing one — is E076. Assign the existing
variable instead (`n = n + 1`), or pick another name. Sibling blocks (two
arms of one `match`) are separate scopes, and each may declare its own.
Until 0.6 a redeclaration was accepted and compiled to one slot per name:
`Int: n = n + 1` over a parameter `n` read the wrong value, and a
redeclaration with another type emitted invalid IR.

---

## Functions

### Definition

```
fn my_function(a: Int, b: String) -> Int
    ...
    return value

sync fn local_fn(a: Int) -> Int
    ...
    return value

local fn nearby(a: Int) -> Int
    ...
    return value
```

**No return type means `()` (E077).** A function that declares no return
type returns `()`, like `fn birthday()` above: it ends with `return ()`, or
with nothing. Returning a value from it, or ending it with a `match` whose
arms are values (`0 => 1`), is E077; declare the type it returns. Until
0.6 both compiled: the function was generated as returning nothing, and its
caller read a meaningless value (invalid IR under `--debug`).

### Execution modifiers

| Modifier | Execution | Node |
|---|---|---|
| *(default)* | async | any cluster node |
| `local` | async | same node as caller |
| `sync` | synchronous | current node |
| `future` | deferred | any cluster node |
| `future local` | deferred | same node as caller |

"async" in this table already means "the scheduler picks the node, but the
caller still blocks until return" (see "Sequential semantics" under
"Execution Model" below). `future` is the one deliberate exception to that
— see "Deferred execution" immediately below.

### Deferred execution — `future` and `Promise(T)`

Every modifier above still obeys the one invariant repeated throughout this
spec: the caller blocks until the callee returns. `future` is the
deliberate, explicit exception to it — and only ever an explicit one: the
call syntax used to invoke a `future fn` is completely ordinary
(`handle_connection(conn)`), exactly like any other call. The deferredness
lives entirely on the *declaration*, the same way `local`/`sync` already
work.

```
future fn compute(x: Int) -> Int
    ...
    return x * 2

future local fn compute_here(x: Int) -> Int   # deferred, but pinned to this node
    ...
    return x * 2
```

`future sync fn` is a compile error — `sync` means "run inline, on my
thread, right now," a direct contradiction with "don't block, run later."
Same error class as `local sync`.

**Calling a `future fn` returns a `Promise(T)`, not `T`.** `Promise(T)` is
a new generic box type, sibling to `Option(T)`/`Result(T,E)`/`Stream(T)`/
`Cursor(T)` — the deferredness is visible in the type, not hidden behind
implicit coercion. Nothing else about the call changes: arguments are
passed exactly as in any other call, and the function's own body is
written completely normally — a `future fn` never has to know whether (or
when) it's being awaited.

```
Promise(Int): p = compute(21)     # returns immediately, doesn't block
...                                # caller free to do other work first
Result(Int): r = p.await()        # blocks here only if not already done
```

**`.await()`** unwraps a `Promise(T)`. Two paths, not one:
- If the result already arrived before `.await()` was called, it's simply
  read back — no wait at all.
- Otherwise the caller blocks until it arrives.

Either way, `.await()` returns **`Result(T, E)`**, auto-wrapped by the
compiler — never bare `T`. This mirrors why `try` cannot wrap a call to a
non-`sync`/`local` function (see "`exception` — task abort" below, and the
E019 rule): `raise`/`catch` is `setjmp`/`longjmp`-based, a single-OS-thread
mechanism, and a `future fn`'s body may finish executing on a different
thread — or a different node, at an arbitrarily later point in real time —
than the `.await()` that reads its result; there is no valid `try` frame
left to unwind into. An unhandled `raise` inside a `future fn` is
therefore never propagated as a language-level exception: it is converted
to `Err(...)` at the same execution boundary that already performs this
conversion for ordinary cross-node calls (see "`Result(T, E)` — expected
errors" below), and surfaces there, at `.await()`. In practice: the runtime runs every
`future fn` task under a catch-all, so an exception its body doesn't
catch itself (a user `raise`, or a runtime one such as
`IndexOutOfBounds` from `.get(i)`) ends that task only; its frames and
the exception's payload are freed, and `.await()` returns `Err` with a
`String` message naming the exception, plus its payload when that is a
`String`: `"future fn raised IndexOutOfBounds: index 10 out of range for
array of length 3"`, `"future fn raised Boom"`. The message is for
people (logs, error replies); when the caller must act on *which* error
it was, return a `Result` with a typed error instead of raising. A `try`/`catch` inside the `future fn` body works as anywhere
else. (Until 2026-10-12 such an exception aborted the whole program.) Two
runtime signals are not ordinary exceptions and keep their own
meaning inside a `future fn`: a fence (`LEO_EXC_ID_FENCED`, the task
lost its lease: no result, and the awaiting task is fenced too) and an
`Interrupted` outcome left unhandled (which ends the program with its
trail, as anywhere else).

**Each Promise is awaited once.** A second `.await()` on the same
Promise stops the program with "`.await()` on a Promise that was already
awaited".

**Mandatory `.await()`.** If `T` is not `()`, the function body that
received the `Promise(T)` must contain a `.await()` call for it somewhere
— checked lexically (the call must be textually present in that function's
body; this is not full control-flow reachability analysis, so a
`.await()` reachable only on some paths still satisfies the check).
Omitting it entirely is a compile error (**E023**): a `Promise(T)` carrying
a real value that's never even nominally read is almost always a bug. If
`T` is `()`, `.await()` is optional — this is what makes fire-and-forget
dispatch legal, and it's the whole point of the feature (see the example
below). E023's recognized shapes (v1, best-effort — same precedent as
E019/W003): a bare call chained directly with `.await()`
(`compute(x).await()`) always satisfies it; a call bound to a variable
(`Promise(T): p = compute(x)`, or a later `p = compute(x)` reassignment)
satisfies it only if `p.await()` appears somewhere else in the same
function body. A call whose result isn't bound to a name at all — a bare
statement, or an arm value in a `match` (the accept-loop idiom) — is
checked directly: legal only when `T` is `()`. `return compute(x)` is
deliberately not tracked by this check: an ordinary return-type mismatch
already surfaces as E005, and a function genuinely declared to return
`Promise(T)` itself is treated as intentionally passing the obligation to
its own caller, not a bug.

**Cross-module calls.** A `future fn` from another module returns
`Promise(T)` the same way, through a module alias or the full path:
`llm.ask(q).await()`, `app.llm.ask(q).await()`. (Until 2026-10-12 the
directly-awaited form produced invalid IR, and only binding the call to
a `Promise(T):` variable first worked; see docs/status.md.)

**Discarding a `Promise(T)` without awaiting it never blocks.**
`Promise(T)` is an ordinary frame-owned value, exactly like an
`Option`/`Result`/`interface` instance — when its owning frame tears down
without `.await()` having consumed it, its destructor simply frees
whatever it's holding: the result, if it already arrived, or — if it
hasn't yet — a marker telling the underlying task to free the result the
moment it does arrive instead of storing it for a reader that will never
come. Success or `Err` makes no difference: an unclaimed `Promise` is
freed exactly like any other discarded value, never a special case.

**Local vs. remote dispatch — same mechanism as any other call, just
decoupled in time.** The scheduler still decides where a `future fn` call
runs (any node, for plain `future`; the caller's own node, for `future
local`) — nothing new there. What's new is *when* the caller is made to
wait for the answer:
- **Local**: the call is submitted to the scheduler's worker pool
  immediately, and the caller gets its `Promise(T)` back without waiting
  for the worker to finish. `.await()` is what actually parks the caller
  until that task completes.
- **Remote**: the request is dispatched to the target node immediately
  (registered under a correlation ID), without waiting for the response.
  `.await()` is what actually blocks the caller waiting for that node's
  reply — including the retry/timeout policy that already applies to
  ordinary remote calls. The timeout window starts at `.await()`, not at
  the original call: a `Promise` can sit "in flight" for an arbitrary
  amount of real time before anyone asks for its result.

**Why not a `stream`?** A `stream` shares data across the cluster in real
time — it is not a general-purpose concurrency primitive. Using a bare
accept-loop-plus-handler-call as an improvised worker-thread mechanism
just serialises every connection behind whatever the handler happens to be
doing: the handler call still blocks the loop, regardless of its own
modifier (see "Sequential semantics" under "Execution Model"). `future` is
the actual answer to "let this run without blocking the caller":

```
future fn handle_connection(conn: TcpConnection) -> ()
    Array(Byte): req = conn.recv_bytes(1024)
    conn.send_bytes(handle(req))
    conn.close()
    return ()

stream server(...)
    loop
        match l.accept()
            Ok(conn: TcpConnection) => handle_connection(conn)   # Promise(()) — fire-and-forget
            Err(e: NetError)        => ()
```

The accept loop's own thread never blocks on `handle_connection` — it
dispatches and immediately loops back to `accept()` again, whether the
scheduler ultimately runs the handler locally or on another node.

### First-class arguments

Arguments can be values, variable references, named functions, anonymous functions, or streams:

```
fn apply(f: fn(Int) -> Int, x: Int) -> Int
    return f(x)

fn process(s: Stream(String), f: fn(String) -> HashMap(String, Int)) -> HashMap(String, Int)
    ...

# function as result
fn multiply_by(n: Int) -> fn(Int) -> Int
    return fn(x: Int) => x * n

# stream as result
fn create_stream(path: String) -> Stream(String)
    stream s(String)
        loop
            match read_line(path)
                Some(line: String) => push line
                None               => close
    return s
```

### Lambdas and anonymous functions

```
fn(x: Int) => x * 2                          # single line — implicit return
sync fn(x: Int) => x * 2                     # synchronous
fn(x: Int) ->                                 # block — explicit return
    Int: y = x * 2
    return y + 1
```

Anonymous functions are registered in the Symbol Table with a compiler-generated hierarchical name (e.g. `myapp.apply.__anon_1`).

### Variadic parameters

A function can accept a trailing, arbitrary-length, **mixed-type** argument
list instead of (or in addition to) fixed positional parameters:

```
fn log(level: String, ...)
    Int: i = 0
    loop
        match i >= log.params.len()
            true => break
            false => ()
        io.console.println(level + ": " + (log.params.get(i) as String))
        i = i + 1
    return ()

log("info", "starting up", 42, true)
```

**Declaration**: a bare trailing `...` as the last item in the parameter
list — no name, no type (a variadic slot's whole purpose is accepting
mixed types, so one per-slot type annotation would be meaningless). At
most one `...`, and it must be last. `fn log(...)` (no fixed params at
all) is also valid. `...` reuses the same token already used for array
destructuring (`[head, ...tail]`) — same lexeme, same intuition ("the
rest").

**Access**: the compiler synthesizes an implicit variable, `<fn name>.params`,
of type `Array(VariadicParam)` — one boxed slot per variadic argument, in
call order. It is an ordinary `Array(T)` (`.len()`, `.get(i)`, iteration —
nothing new there); the only new thing is the element type.

**`VariadicParam`**: a small closed, tagged-union runtime type — not
`Any` (see "`Any` — Boundary Type" above; this is a deliberately separate
mechanism, scoped narrowly, that leaves `Any`'s existing semantics
untouched). Values are extracted with the ordinary `as` cast operator:

```
log.params.get(0) as String     # checked at runtime
```

If the boxed value's runtime tag doesn't match the requested type, `as`
raises `runtime.TypeError` — not `Result`, deliberately: getting the
wrong type out of a variadic slot means the call site and the callee
disagree about the calling convention, which is a programming error (the
same category `exception` already covers), not an expected, recoverable
condition the caller should be forced to handle every time. This is safe
to do with `raise`/`catch` without the E019 restriction that applies to
`try` bodies calling non-`sync`/`local` functions: the cast and its
tag-check happen synchronously, in the same function, same thread — there
is no scheduler dispatch boundary for the exception to fail to cross.

**A variadic `fn` must be `sync` or `local`** — enforced at typecheck
time (E022). The scheduler's generic per-arity dispatch thunks
(`__leo_thunk_run_*`) are keyed only by declared fixed-arity and have no
way to know a variadic fn's real compiled signature carries one extra
hidden `params` pointer; routing a variadic call through them corrupts
the call (found as a real bug during implementation — see
`docs/status.md`). Requiring `sync`/`local` guarantees every variadic
call is a direct, exact-signature call, never scheduler-dispatched — so,
unlike an ordinary `fn`, a variadic one is *always* local-only regardless
of element types.

v1 element types: `Int`, `Float`, `Bool`, `Byte`, `String`, `Array(Byte)`,
and any non-generic `interface` — every type `Any` is already
legitimately used for today, plus the one category `Any` was never a
substitute for. `Decimal` is deliberately excluded, for an unrelated,
pre-existing reason found while implementing this: `Decimal` literals
aren't lowered by codegen at all yet (`Lit::Decimal` hits `"Decimal not
yet supported in codegen"` — confirmed directly in `codegen.rs`, nothing
to do with variadics) — add it once `Decimal` itself has a real runtime
representation to box. **Generic `interface` types** (`Box(T)` and its
monomorphizations) are excluded from this v1 pass too — the identity
mechanism below hashes a mangled name, which composes correctly with
monomorphization in principle, but hasn't been exercised end-to-end yet;
a plain, non-generic `interface` is the v1 scope.

**Interface identity for the checked downcast.** `VariadicParam`'s
runtime tag alone (an enum discriminant) can't distinguish *which*
`interface` type a boxed pointer actually points to — reinterpreting a
`User` instance's memory as a `Session` would silently read garbage
fields instead of raising. Each `interface` gets a **compile-time
identity**: a deterministic hash of its qualified name (the same
FNV-1a-style hash `exception`/`catch` already use to match a raised
exception to its handler — see `runtime.TypeError`'s own mechanism just
above), computed once at the box site (from the argument's static type)
and once at the downcast site (from the cast's target type), compared as
a plain integer at runtime. No global type registry, no per-type
runtime registration step — the same reason `exception` identity works
this way: the hash is pure compile-time data, not state that needs
initializing.

```
interface Session
    String: token

fn handle(...)
    match handle.params.get(0) as Session
        ...

handle(Session(token: "abc"))
```

A downcast to an `interface` type follows the same rule every other
`VariadicParam` downcast already does: on success it hands back an
**independent copy** (via the interface's own generated `.__clone()`),
never the box's internal pointer — the extracted value has no aliasing
relationship with the box (still owned by its `params` array). On a
type-ID mismatch, `raise runtime.TypeError` exactly like every other
`VariadicParam` downcast.

**Not supported (v1, deliberate)**:
- `extern fn` — C-ABI variadics (`printf`-style) are a different,
  ABI-level marshaling mechanism (libffi-style) with nothing in common
  with the boxed-array approach here; a wholly separate feature if ever
  needed.
- Lambda literals — the implicit `<fn name>.params` naming reads naturally
  for a named `fn`/interface method; a lambda's "name" is a
  compiler-generated `__anon_N`, which makes the ergonomics of this
  specific mechanism awkward. Left out for now rather than forced in.

A `stream` has no call-time argument list the way a `fn` does — it is
never "called" with arguments, only pushed into — so this exact
`...`-in-a-param-list mechanism doesn't apply to it directly. A stream
DOES have its own, differently-shaped way to carry mixed types: see
"Heterogeneous streams" under "Streams" below, which reuses the same
`VariadicParam` box/downcast machinery at the `push`/read boundary
instead of a call boundary.

### Return

| Form | Return |
|---|---|
| `=> expression` (single line) | implicit |
| indented block | explicit `return` required |

---

## Equality — `==` and `!=`

`==` compares **by value, never by address**, at every depth, and gives
the same answer whether a value was built on this node or came back from
another one. Design and decisions: `docs/equality-design.md`.

| Operands | Compared |
|---|---|
| `Int`, `Float`, `Bool`, `Byte` | the value (`Float` is IEEE: NaN ≠ NaN); `Int`/`Float` promote |
| `String` | the bytes |
| `Array(T)` | length, then each element as `T` |
| `Option(T)` | both `None`, or both `Some` with equal payloads |
| `type` | every field |
| `interface` | its getters (below) |
| trait-typed value | its concrete type's getters, at runtime |
| `Result(T)`, `fn`, `Stream`, `Cursor`, `Promise` | no equality: **E011** |

Two names for the same object are equal immediately. `a != b` is
`not (a == b)`.

**Getters.** An interface is compared through what it exposes. For a field
`x` it declares, its getter is the method `get_x()` with no parameters,
the field's exact type, and a body that is exactly `return x`:

```
interface User
    String: name
    Int: age
    String: token                 # no getter: private, never compared

    fn get_name() -> String
        return name
    fn get_age() -> Int
        return age
    fn get_label() -> String      # no field `label`: not a getter
        return name + " (" + (age as String) + ")"
```

`u1 == u2` compares `name`, then `age`. A `get_x` that does anything else
(transforms `x`, reads another field, calls something) is skipped, and
**W006** names it; so `==` never runs a getter or any other code — it reads
the fields in place, inline. Plain `get` is not a getter. A `type`'s fields
are all public: field `x` acts as `get_x`.

**Two different types.** Write G(T) for the set of T's getters, each one
identified by (name, type); a getter whose type has no equality (`fn`,
`Stream`, ...) is not in it. Then

```
a == b   ⟺   G(A) ⊆ G(B)   ∧   every getter of G(A) answers the same on a and b
```

so a getter of `A` that `B` lacks (or has with another type) makes
`a == b` false, while getters only `B` has are not looked at. With
G(A) = {x, y} and G(B) = {x}: `b == a` compares `x`; `a == b` is always
false. Between two values of the same type this is ordinary equality; it is
transitive, and symmetric whenever the two getter sets are equal.

The sets are known at compile time:

| Case | Diagnostic |
|---|---|
| G(A) = ∅, or nothing in common | **E057** (error) |
| G(A) ⊄ G(B): always false | **W005** |
| G(A) ⊊ G(B): directional | **W005** |
| a `get_x` skipped because it computes | **W006** |

`--suppress-interface-warning` silences W005/W006; `--strict` turns them
into errors and wins over that flag.

---

## Pattern Matching

Completely replaces `if/else`:

```
match value
    0   => "zero"
    1   => "one"
    _   => "other"

match arr
    []               => []
    [x]              => [x]
    [pivot, ...rest] =>
        smaller = filter(fn(x: Int) => x <= pivot, rest)
        greater = filter(fn(x: Int) => x > pivot, rest)
        return quicksort(smaller) + [pivot] + quicksort(greater)
```

A name in an arm is **always a new binding**, never a comparison:
`match p` with an arm `origin => ...` binds a new `origin` to `p` and
matches everything. To compare with a value, write the **value pattern**
`== expr` — the scrutinee on the left of `==`, with all of `==`'s rules
(see "Equality"):

```
match p
    == origin         => "at origin"
    == home.get_pos() => "at home"
    _                 => "elsewhere"

match lookup(id)
    Some(== origin) => "found at origin"
    Some(q)         => "found elsewhere"
    None            => "not found"

match call_service(req)
    Ok(== expected) => "as expected"
    Ok(other)       => "unexpected answer"
    Err(== timeout) => "timed out"
    Err(e)          => "failed"
```

- The scrutinee is evaluated once; each `== expr` only when its arm is
  tried, in order. The arm binds nothing and doesn't consume the scrutinee.
- It may be a whole arm or sit inside `Some(...)`/`Ok(...)`/`Err(...)`,
  and mixes with literal arms (`200 => ...`, `== retry_code => ...`).
  Inside `Err(...)` the payload is compared as `expr`'s type.
- A level of arms that uses it needs an arm taking everything else there
  (`_`, a name, `Some(_)`...): **E058**.
- `is` accepts it too: `x is == y`, `o is Some(== y)`, `r is Ok(== y)`,
  `r is Err(== e)` (Err's payload is read as `e`'s type, as in `match`).

---

### `Array.with_capacity`

`Array.with_capacity(n)` builds an empty array with buffer space for `n`
elements pre-reserved: appends up to `n` never grow (no copy, no transient
double-allocation). The element type comes from the declaration the result
is bound to:

```
Array(Int): out = Array.with_capacity(100000)
```

Use it whenever the final size is known or boundable — for a 5M-element
fill it removes ~40% of both wall time and peak memory versus growing
from `[]`.

---

## `when` — Expression-Level Guard Dispatch

`match` answers "what shape is this one value" — it takes a single
scrutinee and dispatches on its structure (a literal, `Some`/`None`,
`Ok`/`Err`, an array shape). `when` answers a different question: "which
of these independent conditions holds" — there is no shared scrutinee,
each arm's left-hand side is its own `Bool`-valued expression, evaluated
top to bottom, first `true` wins. It is the functional guard-chain `match`
was never meant to be — not `if/elif` written differently, but a pure
expression that always produces a value:

```
String: status_message = when
    user.age < 18                  => "Minor"
    user.status == Status.Active   => "Active User"
    _                               => "Standard User"
```

Every arm's right-hand side is a single expression — no statement blocks,
no `return`, no assignment. `when` itself is the expression: its value
*is* whichever arm's right-hand side matched, exactly as if that
expression had been written directly at the point `when` is used. This is
deliberate, not a v1 shortcut: because a `when` never does anything a
plain expression couldn't already do (no side effects, no intermediate
bindings), it needs no ownership rule of its own — see `docs/
ownership.md` §8b.

### Exhaustiveness — the trailing `_` is mandatory

Arbitrary boolean guards cannot be proven exhaustive at compile time the
way `match`ing a `Bool` scrutinee's `true`/`false` arms can. Rather than
attempt (and inevitably get wrong, for some clever combination of guards)
a static exhaustiveness proof, `when` simply requires an explicit final
catch-all arm, spelled `_ =>` exactly like `match`'s own wildcard pattern,
in the last position. Omitting it, or placing it anywhere but last, is a
compile error (E027) — there is no implicit "falls through to a runtime
error" behavior, matching this language's general preference for
`Result` over silent failure.

### Type unification — exact match, no coercion

Every arm's right-hand side, including the mandatory `_` arm, must
produce the *same* type — no implicit widening (an `Int` arm and a
`Float` arm do not unify; cast explicitly, as everywhere else in the
language). Mismatched arm types are a compile error (E028).

### `is` — the pattern-test operator

`when`'s left-hand sides are ordinary `Bool` expressions, which raises a
question `match` never has to answer: how do you pattern-match an
algebraic value (`Some`/`None`, `Ok`/`Err`) as one *arm among* boolean
guards, when there's no shared scrutinee to bind against? `is` answers
it: a binary operator, `expr is pattern`, that evaluates to `Bool` and —
when the pattern binds a name — scopes that binding to **the rest of the
arm it appears in: any remaining `and`/`or`-chained guards on the same
left-hand side, and the right-hand side** — the same way a `match`
binding-arm's variable is a borrowed alias for the duration of that arm
(`docs/ownership.md` §8). `pattern` here is exactly `match`'s existing
pattern grammar (literals, `Some(p)`/`None`, `Ok(p)`/`Err(p)`, `_`, array
patterns) — nothing new to learn, and it composes with `and`/`or` like
any other `Bool` expression — including referencing its own binding on
the far side of the `and`, which is the entire point of allowing `is` to
combine with a guard at all:

```
String: outcome = when
    result is Err(e: AppError)     => "Failed: " + e.message
    result is Ok(v) and v > 100    => "Large: " + (v as String)
    result is Ok(v)                => "OK: " + (v as String)
    _                                => "Unknown"
```

**Scope restriction (correction found during implementation): `is` is
only legal inside a `when`-arm guard chain** (the guard itself, or an
`and`/`or` chain within it) — not as a freestanding `Bool` expression
anywhere else, contrary to this section's original draft. A binding
produced by a pattern test only has a well-defined, SSA-dominated
lifetime when the branch structure testing it is a controlled one —
exactly what a `when`-arm's guard chain provides and a fully
freestanding `is` would not, without much heavier machinery. Using `is`
outside a `when` guard is error **E034**:

```
Error [E034] — 'is' is only allowed in the guard of a 'when' arm (or in an
and/or chain inside it)
```

Still the direct, hard-to-misuse fix for the exact bug class a bare
`match` invites when someone means "compare" and writes a fresh binding
instead (`Pattern::Ident` in a `match` arm is *always* a new binding,
never an equality check — see `net.websocket`'s own header comment for a
real historical bug this caused) — just scoped to `when`'s own guards
rather than usable anywhere, e.g. `result is Ok(v)` as one guard among
several in the `when` examples above.

**Hazard: `when` has no shared scrutinee, so testing the same
non-trivial expression with `is` in more than one arm evaluates it more
than once.** `match`'s single scrutinee is evaluated exactly once, no
matter how many arms inspect it; `when`'s arms are fully independent, so
`fetch(id) is Ok(p) and p.verified => ... / fetch(id) is Ok(p) => ...`
calls `fetch(id)` twice — wasted work for a pure function, and outright
unsafe for anything with side effects or non-determinism (a network
call, in particular, is not guaranteed to return the same result both
times). Hoist it into a variable before the `when` and test the variable
in every arm instead:

```
Result(Profile): fetched = fetch(id)
String: name = when
    fetched is Ok(p) and p.verified => p.display_name
    fetched is Ok(p)                 => p.display_name + " (unverified)"
    _                                 => "Unknown"
```

The typechecker does not enforce this — a bare variable costs nothing to
re-read, so only a *call* (or anything else with a visible side effect)
repeated across `is` operands is the actual hazard, and a compiler
warning (non-fatal, same class as `Any`'s W002/W003; its number is still
to be assigned — W004 is the `--debug` build's cross-module `sync`/`local` warning and
W005/W006 are `==`'s) is planned to flag exactly that shape: the same non-trivial expression as the operand of
`is` in more than one arm of the same `when`. Not yet implemented — noted
here so it isn't lost before `when`/`is` themselves are.

### Placement — assignment/return position only (v1)

`when` is grammatically a full `expr` (see `docs/leonardo-grammar.ebnf`),
but v1's typechecker restricts *where* it may legally appear to a
variable declaration's initializer or a `return`'s value — not nested
inside another expression (a call argument, a string concatenation
operand, another `when` arm's right-hand side):

```
String: msg = when                  # OK — var_decl initializer
    ... => ...
    _   => ...

return when                         # OK — return value
    ... => ...
    _   => ...

ys = xs.map(fn(x: Int) => when      # OK — an expression lambda's body is
    x > 1 => x                      # its return value; inside a call's
    _     => 0)                     # parentheses too, `)` on the last arm
                                    # or on its own line

log(when ... )                      # E029 — not legal in v1
```

This is a scope decision, not a grammar limitation — nothing about `when`
itself is positionally special, and the restriction can be lifted later
by relaxing a single typecheck rule with no grammar change. It stays
narrow in v1 to keep the first implementation's surface small and easy to
reason about.

---

## Loop

Basic iterative construct. Terminates naturally when pattern matching produces no more values:

```
loop
    match read_data()
        Some(value: Int) => process(value)
        None             => ()
```

### `break`

`break` exits the innermost enclosing `loop`; execution continues with the
statement after the loop. Together with `return` it is the only way out of
a `loop`.

```
fn first_negative(data: Array(Int)) -> Int
    Int: i = 0
    Int: found = 0 - 1
    loop
        match i >= data.len()
            true => break
            false => ()
        match data.get(i) < 0
            true =>
                found = i
                break
            false => ()
        i = i + 1
    return found
```

Rules (checked by the compiler, error `E008`):

- `break` is valid only inside a `loop`. Outside one it is a compile error.
- `break` targets the **innermost** loop — nested loops need a flag or a
  helper function to exit more than one level.
- `break` cannot cross a `try` block: a break from inside a `try` to a loop
  outside it would abandon the protected region. Use a `Bool` flag and
  break after the block, or `return`.
- A lambda or stream body is its own context: a `break` inside it cannot
  target a loop outside it.
- `break` may appear inside a `sync` block within a loop — the block's
  memory frame is torn down correctly at the jump.

---

## Streams

A stream is a special function with an output channel — single producer, multiple consumers with independent cursors.

### Scope

A stream can be defined at three levels:
- **Module** — global, shared across the cluster
- **Function** — inline as a local block
- **Passed as parameter or returned as result** — `Stream(T)`

### Module-level definition

```
stream prices(value: Decimal)
    loop
        match read_market()
            Some(v: Decimal) => push v
            None             => close
```

### Inline definition (local to a function)

```
fn process_file(path: String) -> HashMap(String, Int)
    stream s(String)
        loop
            match read_line(path)
                Some(line: String) => push line
                None               => close

    s.start
    ptr = s.subscribe()
    ...
```

### Special keywords — inside a stream only

| Keyword | Description |
|---|---|
| `push` | emits a value into the channel |
| `pause` | suspends production |
| `close` | permanently closes the stream |

The compiler statically verifies that these keywords are used only inside a stream body.

### Lifecycle

```
start stream prices     # start module-level stream
pause stream prices     # suspend
s.start                 # start local stream
s.subscribe()           # receive an independent cursor
ptr.read()              # advance cursor and read
```

### Rules

| Rule | Behaviour |
|---|---|
| Producer | only the stream body emits data via `push` |
| Starting | only where the stream is declared: a module-level stream anywhere in its module, an inline one in the same function (not inside a lambda, a nested stream or a `do` block). A `Stream(T)` parameter or variable can be subscribed to but not started or paused (**E059**): subscribe and start where it is declared, and pass the `Cursor(T)` |
| Consumer | subscribes and receives a personal cursor |
| Cursors | independent — each consumer advances its own |
| Full stream | LIFO — oldest data is discarded |
| Slow consumer | loses unread data — producer never blocks |

### Fault tolerance

```
producer node dies      → stream preserves data up to last push
another node            → resumes production, appends to stream
consumer on dead node   → cursor saved by stream manager, resumed on another node
```

### Heterogeneous streams

A stream normally declares one fixed pushed type, `stream s(T)`. A
trailing bare `...` in that same position — the same marker a variadic
`fn` uses (see "Variadic parameters" above) — declares a stream whose
pushed type is `VariadicParam` instead: each `push` may carry a
different type, mixed freely.

```
stream events(...)
    push 42
    push "started"
    push true
    close

fn watch() -> Int
    Cursor(VariadicParam): cur = events.subscribe()
    start stream events
    Int: n = 0
    match cur.read()
        Some(v: VariadicParam) =>
            match v as Int
                42 => n = n + 1
                _  => ()
        None => ()
    return n
```

`push` on a `(...)` stream boxes its argument exactly the way a variadic
call boxes a trailing argument — same v1 element types
(`Int`/`Float`/`Bool`/`Byte`/`String`/`Array(Byte)`/non-generic
`interface`), same clone-vs-move rule for named-variable arguments, same
`owned`-bit bookkeeping so a pushed string literal is never mistaken for
a heap allocation. A consumer extracts each delivered `VariadicParam`
with the identical checked `as` cast `params.get(i) as T` already uses —
a wrong-tag cast on a stream-delivered value `raise`s `runtime.TypeError`
exactly like a variadic call's does.

A stream's element position is either a single fixed `T` or `...`, never
both — there is no "fixed prefix, then variadic tail" the way a `fn`'s
parameter list has one; a stream has no argument list to have a prefix
of, only the one slot it repeatedly pushes into.

---

## Error Handling

Leonardo uses two distinct mechanisms with different semantics.

---

### `Result(T, E)` — expected errors

In code it is written `Result(T)`, one type argument: the error type `E` isn't tracked, so you name it in the `Err(e: E)` pattern (see the note under "Functional types").

`Result(T, E)` is the **primary** mechanism for error propagation. An expected error is a condition the caller must handle: file not found, parse failure, node unavailable.

**`Result` is a value** — it crosses node boundaries, serialises, and composes.

```
fn parse_user(data: String) -> Result(User)
    match validate(data)
        true  => Ok(User.from_string(data))
        false => Err(ParseError("invalid format"))

fn process(path: String) -> Result(HashMap(String, Int))
    match read_file(path)
        Ok(content: String) =>
            match parse_user(content)
                Ok(u: User)           => Ok(build_map(u))
                Err(e: ParseError)    => Err(IOError("parse failed: " + e.msg))
        Err(e: IOError) => Err(e)
```

**Why `Result` and not exception for distributed errors:**
- An exception cannot cross a network boundary — there is no stack to unwind on another node
- `Result` is an ordinary value: serialisable, sendable, deserialisable
- The caller is forced to handle the error — no silent failures

---

### `bail` and `otherwise` — flattening `Result`/`Option` chains

The `process` example above nests one level for every fallible step it
chains — three steps, three levels of indentation, and every extra step
adds another. That nesting, not the line count, is the real cost: it's
exactly the shape `bail` and `otherwise` exist to flatten.

**`bail`** is an infix operator on `Result(T, E)` and `Option(T)`. On
success it evaluates to the unwrapped payload — exactly like a `match`
`Ok`/`Some` binding arm, same ownership rule (§8). On failure, it
immediately exits the *nearest enclosing function*, returning a mapped
failure value from it. Extracting a payload is `match`'s own scrutinee-
consumption logic, and returning a mapped failure is an ordinary
`return` — codegen literally reuses `gen_return`'s own exit sequence
(`emit_early_return_value`) for it.

What "a mapped failure value" means depends on the operand's type and
the enclosing function's declared return type — four combinations, three
supported:

| Operand | Enclosing return type | On failure |
|---|---|---|
| `Result(T, E_src)` | `Result(T2, E_target)` | mapper optional: bare `bail` passes the error through unchanged (`return Err(e)`) — `bail mapper` requires `mapper: fn(E_src) -> E_target` (`return Err(mapper(e))`) |
| `Option(T)` | `Option(T2)` | no mapper — `return None` |
| `Option(T)` | `Result(T2, E_target)` | mapper mandatory: `fn() -> E_target` (`return Err(mapper())`) — nothing to pass it, `None` carries no payload |
| `Result(T, E_src)` | `Option(T2)` | **not supported** — discarding a `Result`'s specific error to fall back to `None` is a real pattern but not in scope for v1 (error **E030**) |

The `process` example rewritten:

```
fn process(path: String) -> Result(HashMap(String, Int))
    String: content = read_file(path) bail
    User: u = parse_user(content) bail fn(e: ParseError) => IOError("parse failed: " + e.msg)
    return Ok(build_map(u))
```

`read_file`'s bare `bail` only works because `read_file` and `process`
already share `IOError` — no mapping needed, so none is written.
`parse_user` returns a different error type (`ParseError`), so its
`bail` needs the mapper. A qualified or bare function reference works
too, wherever one already exists — `bail IOError.from_parse_error` reads
exactly as tersely as the original nested `match`, without an inline
lambda.

**Two v1 constraints found during implementation, both consequences of
`Result(T)`'s single-type-arg architecture** (only `T` is tracked — `E`
never is, the same limitation an unannotated `Err(e)` match binding
already lives with, see the module-level note on `TypeExpr::Result`):

- **`bail` is only legal inside a plain named function** — not inside a
  lambda literal. The originally-drafted "exits the nearest enclosing
  function *or lambda*" doesn't hold up: a Leonardo lambda has no
  syntactically declared return type (`fn(x) => ...`/`fn(x) -> ...`
  never writes one), so there is nothing concrete for `bail` to check
  the failure value against inside one. Using `bail` where there's no
  statically known enclosing function return type is error **E032**
  (also covers the enclosing return type simply not being `Option(...)`/
  `Result(...)` at all).
- **Bare `bail`'s "`E_src == E_target` exactly" is not actually
  checked** — `E` is untracked, so the compiler has no `E_src` to
  compare against `E_target` with. In practice this only matters if you
  genuinely mismatch the two (rare — the common case, propagating the
  same error type outward, is exactly what makes the check
  unnecessary): the mismatched `Err(...)` payload still crosses
  correctly at the ABI level (same `{tag, i64}` box shape regardless of
  payload type), it just won't be flagged as a type error the way the
  original design promised. A mapper's own shape IS checked, but only
  for **arity** (zero args for `Option`→`Result`, exactly one for
  `Result`→`Result`) — never against a real `E_src`/`E_target`, since
  neither exists as a concrete type here. A wrong arity is error
  **E031**. An operand that isn't `Option(T)`/`Result(T)` at all is
  error **E035**.

These aren't shortcuts taken carelessly — they're the same category of
implementation-discovered correction as `is`'s when-guard-only scoping
(§`is` above): documented here, after the fact, rather than silently
diverging from what's written.

- **`bail` can never be used directly as a `return` statement's
  expression** — `return X bail ...` (as opposed to `Tipo: v = X bail
  ...` on its own line, followed by a separate `return Ok(v)`/`return
  Some(v)`) is error **E036**, unconditionally. `bail`'s produced value
  is always the UNWRAPPED payload (e.g. `String`), never the enclosing
  function's declared `Option(_)`/`Result(_)` return type, so this shape
  is a genuine type mismatch in every case that reaches it (bail already
  requires the enclosing return type to be `Option(_)`/`Result(_)` via
  E032). Found the hard way: when the operand's own type can't be
  resolved past `Any` (e.g. a cross-module interface method the
  typechecker can't see through), `Any`'s blanket compatibility silently
  let this pattern compile — but the codegen backend's OWN, separate
  type inference resolves the same call correctly, extracts the bare
  payload, and writes it into a return slot shaped for the wrapped type
  instead: a real, reproducible crash, not just a missed diagnostic (see
  `docs/status.md`, "net/rest.leo's require_string_field", for the
  reproduction). E036 closes this for concretely- and `Any`-typed
  operands alike.

**`otherwise`** is `bail`'s non-diverging sibling: `expr otherwise
fallback` never exits anything, it just substitutes a plain value of
the payload's own type on failure and keeps going. Deliberately not
named `else` or `or` — `or` is already the boolean operator, and naming
this closer to `bail` than to "propagate" keeps the two operators from
reading like variations on the same behavior when they're opposites:

```
fn env_or(name: String, fallback: String) -> String
    return os.process.env(name) otherwise fallback
```

Unlike `bail`'s mapper, `otherwise`'s right-hand side is a plain value,
evaluated eagerly, not a function — defaults are almost always cheap,
and forcing lambda ceremony on the common case isn't worth guarding the
rare expensive one. Its type must match the payload type exactly, same
no-coercion rule as everywhere else (E033).

**Chainable.** `a otherwise b otherwise c` reads as `a otherwise (b
otherwise c)` — right-associative, first success wins; only the winning
branch's side effects ever run:

```
fn read_config(primary: String, fallback: String) -> String
    return read_file(primary) otherwise read_file(fallback) otherwise "{}"
```

Neither operator needs a new ownership rule, for the same reason `when`/
`is` didn't (`docs/ownership.md` §8b, extended) — the success path is
`match`'s existing scrutinee-consumption logic, and the failure path is
an ordinary `return` or an ordinary fallback expression, not a new value
with a lifetime of its own.

**Implementation status:** both `otherwise` and `bail` are implemented,
per this section as written (including the two v1 constraints on `bail`
noted above). Error codes in play: **E030** (`Result`→`Option`,
unsupported), **E031** (mapper missing/not allowed/wrong arity), **E032**
(no statically known `Option`/`Result` enclosing return type — includes
the inside-a-lambda case), **E033** (`otherwise` type mismatch), **E035**
(`bail` operand isn't `Option(T)`/`Result(T)`), **E036** (`bail` used
directly as a `return` statement's expression).

---

### Interrupted calls — `fn.Interrupted(trail)`

A default-modifier `fn` that touches the world (does I/O, reads the clock,
uses a `static`/`global`, a driver, a stream: `docs/checkpoint-design.md`
§7) can be run by the scheduler on another node. If that node is lost
after the call started, the call may or may not have had its effect, and
the runtime can't decide on its own whether to run it again. That call
produces the outcome **`charge.Interrupted(trail)`**: *not recoverable by
the runtime*. What to do (reconcile, compensate, report) is the business
logic's decision. Calls to `sync`/`local` functions and to functions that
never touch the world never produce it. The outcome is not written in any
signature; `leonardo-c check --effects` and the editor hover say "can be
interrupted".

**Handling it where the call is made: arms under `bail`.** The arm's value
replaces the call's, and the function carries on; an arm never exits:

```
Receipt: rc = charge(order.card, p) bail to_checkout_error
    charge.Interrupted(trail) => reconcile(order.id, trail)

Receipt: r2 = charge_plain(order.card, p) bail         # plain-value callee
    charge_plain.Interrupted(_) => fallback_receipt(order)

Receipt: r3 = pr.await() bail                          # a future fn
    charge_async.Interrupted(trail) => reconcile(order.id, trail)
```

- `trail` is a `core.fault.Trail` (`steps()`, `root()`, `lost()`,
  `running()`, `describe()`); the module imports `core.fault` implicitly
  when an arm binds one.
- Arms follow a `bail` that ends its statement (a declaration, an
  assignment, an expression statement), one per line; the block ends the
  statement, like `when`. They can't be written inside brackets.
- On a plain-value call `bail` only introduces the arms (no mapper); it
  is then also allowed inside a lambda.

**In a `match`:** `Err(charge.Interrupted(t)) => ...`. `Err(e)` (typed or
not) never matches an outcome; `_` does.

**Not handled: it travels.**
- An outcome inside a `Result` value is just a value until something
  consumes it.
- `bail` (with or without a mapper; the mapper is never called on it),
  `otherwise` (the fallback doesn't apply), a `match` without an arm for
  it, and a plain-value call make it leave the enclosing function, as
  that function's `Err`, when that function returns `Result`.
- Where it can't (a function not returning `Result`, a lambda, a `do`
  block), the task aborts with a message naming the call and the trail,
  through the same path as an unhandled `raise`.
- `leonardo-c check --effects` lists those places; there is no
  compile-time warning.

**Names.**
- Inside a module an outcome keeps the name of the function that was
  interrupted.
- When it leaves a `public` function into another module, it becomes
  that function's own outcome: `checkout.Interrupted`, with `checkout`
  as the trail's new root.
- A caller in another module therefore only matches the functions it can
  call.

**Errors:**

| Code | Error |
|---|---|
| E052 | An arm on a call that can't be interrupted (`sync`/`local`, pure, not a call to a program function) |
| E053 | A `bail` arm naming a different function than the one called |
| E054 | The same outcome handled twice |
| E055 | An `Interrupted` pattern outside `Err(...)` |
| E033 | An arm's value not of exactly the call's type |

**Representation:** an `Err` box whose tag has a marker bit, its payload a
runtime record (the function's name and the trail). The return type
stays `Result(T)` (`docs/checkpoint-epic-b.md` B-D1).

**Testing:** `LEO_TEST_INTERRUPT=<qualified fn>[@n]` makes that function's
calls (or only its n-th) produce `Interrupted` in a single process: the
call runs, its answer is discarded.

**Implementation status:** the language side is implemented (epic B,
`docs/checkpoint-epic-b.md`). Real outcomes from lost nodes come with the
runtime's remote failure handling (epic C), and trails with more than the
interrupted call itself with the journal (epic D);
`docs/fault-recovery-guide.md` is the engineer's guide.

---

### `exception` — task abort

`exception` / `raise` is reserved for **non-recoverable** errors — conditions that should never occur in correct code. When an unhandled exception is raised, the task is aborted and the scheduler marks it as failed.

Semantics: like `panic!` in Rust or assertion failure in C.

```
exception ExceptionName
```

- Always **sync** by definition — the compiler does not accept modifiers
- Scope: module, function, block

**Namespaces:**

| Namespace | Description |
|---|---|
| `runtime.*` | system exceptions — predefined, not modifiable |
| custom | defined by the programmer |

**Raise and payload:**

```
raise ExceptionName
raise ExceptionName("message")
raise ExceptionName("field", 42, true)
```

**Local handling** (optional — for cleanup or logging before abort):

```
try
    result = process(data)
catch InvalidData(msg: String)
    log("abort: " + msg)
catch runtime.OutOfMemory
    log("OOM")
```

**Key rule:** if an error is something the caller could reasonably want to handle → use `Result`. If it is a bug in the program → use `exception`.

| Case | Mechanism |
|---|---|
| File not found | `Result(T, IOError)` |
| Node unreachable | `Result(T, NetworkError)` |
| Parse failed | `Result(T, ParseError)` |
| Index out of range (bug) | `exception IndexOutOfBounds` |
| Precondition violated (bug) | `exception AssertionFailed` |
| Out of memory | `runtime.OutOfMemory` |

---

## Agents — `ai module` and `agent`

**Status (0.6, milestones M1-M6 of `docs/agent-plan.md`): checked,
compiled, and run on AI nodes against the scripted driver**, persistent
agents, their `state` and streaming included ("Testing an agent" below).
Not yet: HTTP sessions (M7), fault recovery per step (M8) and the
llama.cpp driver (M9). The design, with the reasons behind every rule, is
`docs/agent-design.md`.

An **agent** is a function whose body a model carries out: it has a
role (`instructions`), a prompt, the **tools** the model may call, and a
**result variable** the model assigns when it is done. It compiles to an
ordinary default-modifier function (design AI-D0) and runs on an AI node.

```
ai module app.support model "gemma-3-4b"

import app.orders as orders

# The reply to the customer.
# field: text      what to tell the customer
# field: escalate  true when a person must take over
type Answer(text: String, escalate: Bool)

# Answers customer questions about their orders.
agent Support(customer_id: String, question: String) -> Result(Answer)
    instructions
        "You are ACME's support assistant. Be brief."
    max_steps 8
    result answer: Answer
    state
        Int: lookups = 0
    init
        return "The customer is " + customer_id + "."
    tools
        # Looks up one of the customer's orders.
        # param: order_id  the order's number
        status = orders.order_status(customer_id: customer_id) bail
        refund = orders.refund otherwise 0
        recent = fn(limit: Int) => orders.list(customer_id, limit) retry
    "Customer {customer_id} asks: {question}. Assign the reply to {answer}."
```

**The module.** Agents live in an `ai module`, which names its model once:
`ai module <path> model "<name>" [prompts "<file>"]`. The name is a logical
model name, matched against an AI node's settings. `ai`, `model`, `prompts`,
`agent` and the section names below are keywords only in these places;
everywhere else they are ordinary names.

**The body**, in this order: the sections, then the prompt.

| Section | Meaning |
|---|---|
| `instructions` | the agent's role, the same on every call: one or more string lines. **Required.** |
| `max_steps N` | tool calls before the agent stops (default 8) |
| `max_tokens N` | tokens generated in total (default 4096) |
| `timeout_ms N` | the agent's own time limit for the whole call (default 60000): see below |
| `parallel_calls` | the model may make several tool calls per turn |
| `result name: T` | the variable the model assigns; `T` is the `T` of `-> Result(T)`. **Required.** |
| `state` | variables of the agent that keep their values across its calls: `Type: name = value` |
| `init` | Leonardo code run once when the agent is created, with the parameters in scope; it returns a `String`, the conversation's opening context |
| `tools` | the tools, one per line |
| the prompt | string lines, last. **Required.** |

**`timeout_ms` is one deadline for the whole call**, from when the call
starts on the AI node (a persistent agent's prompt: from when it is
queued). It covers the wait for a free place on the model, every
generation and every step. The driver stops the model at the deadline
while it writes, before its next token, and the call returns `Err` of
kind `timeout`; a streamed call has the tokens already sent, then
`Err(timeout)` as the stream's last element. An answer the model had
finished writing is returned, however late. No tool starts after the
deadline, and none running is stopped: a slow tool finishes, then the
call returns `timeout`. A call started again on another AI node after a
node loss has a fresh deadline.

Limits are positive integer literals. An agent's parameters, its result,
its state and its tools' parameters and results all travel as JSON, so
they must be JSON-serializable: scalars, `Array`, `Option`, `JsonValue`,
and records of these.

**Tools.** Each line is `[name =] target failure`:
- the target is a function of this module, a `public` function of an
  imported module, another agent from an `ai module` with the **same
  model**, or a lambda with typed parameters (`fn(limit: Int) => ...`, or
  `fn(limit: Int) ->` and an indented block);
- `function(p: value)` **binds** parameter `p` by name; the model supplies
  only the others and never sees the bound ones;
- a tool returns `Option(T)` or `Result(T)`, and the entry says what a
  failure does: `bail` (the agent stops with `Err(AgentError)` of kind
  `tool_failed`), `otherwise v` (the model sees `v` as a normal result),
  or `retry` (the model sees the error and may try again; each attempt is
  a step). A trailing failure form belongs to the entry, also after an
  expression-bodied lambda; after a block lambda it goes on the next line;
- the doc comment above the entry is the tool's description for the
  model, and `# param: name text` lines describe its parameters.

**Templates.** In the prompt, `{name}` writes a parameter, a state
variable or a module `const`, and `{name.field}` a field of one; `{x}`
where `x` is the result variable writes its name. Anything else is a
compile error, and so is a call. `{{` and `}}` write literal braces.
Instructions are fixed text, cached per AI node, so their `{...}` may name
only module `const`s.

**The prompts file.** With `prompts "<file>"`, the module's long texts can
live in a JSON file next to its source, keyed by agent name, each entry
with `"instructions"` and/or `"task"` (the prompt). A value is a string or
an array of strings joined with newlines. Each text comes from the file or
from the code, never both. The compiler checks the file like inline text
and embeds it; nothing reads it at run time.

**Warnings.** **W007**: a function listed as a tool runs on the AI node,
not on a regular node, because it is `sync`/`local`, or because it isn't
`public` (only `public` functions leave their node; declare it `public fn`
to run it on a regular node). A lambda tool runs on the AI node by
design and isn't warned about. **W008**: `init` or a lambda tool uses
a module `static`, which is the AI node's own copy.

**Errors.**

| Code | Meaning |
|---|---|
| E060 | an `agent` outside an `ai module` |
| E061 | a section given twice, after `tools`, or after the prompt |
| E062 | a setting, instruction or prompt line that isn't a literal |
| E063 | no `instructions` or no prompt, or the same text both inline and in the prompts file |
| E064 | the result: not `-> Result(T)`, no `result`, a type other than `T`, or a name clash |
| E065 | a tool: no failure form, `bail` with a mapper, an unknown target, a parameter bound by position or that doesn't exist, a lambda without a name or a parameter type, two tools with one name, a return type that isn't `Option`/`Result` |
| E066 | a type that can't go through JSON |
| E067 | a template expression that names nothing the agent has, or is malformed |
| E068 | the prompts file: missing, not JSON, an unknown key or agent (with the file's line) |
| E069 | an agent used as a tool whose `ai module` has another model |
| E070 | `state` and `init`: a modifier or no initial value, `init` not ending with `return`, a state write from a lambda tool with `parallel_calls` |
| E071 | a `# param:` or `# field:` line naming no parameter or field |
| E073 | the code generated for an agent doesn't compile: a bug in Leonardo, never in the program |
| E074 | `keep alive` after something that isn't a call of an agent; `PersistentAgent(A)` naming no agent the module can see |
| E075 | `A.tokens(args)` on an agent whose result isn't a `String` |

A lambda tool's body must let the compiler tell what it returns (a call
to a function declared `-> Option(T)` or `-> Result(T)`); a build reports
E065 otherwise.

### Calling an agent

An agent is called like any function, and returns `Result(T)`:

```
match app.support.Support("c42", "Where is order 7?")
    Ok(a: Answer) => reply(a.text)
    Err(e: AgentError) => log(e.kind + ": " + e.message)
```

`AgentError(kind: String, message: String)` is `ai.core`'s public type:
`kind` is a stable code to match on, `message` text for people. The kinds
an agent on one node returns:

| `kind` | When |
|---|---|
| `tool_failed` | a `bail` tool failed: `tool 'status' failed: <its error>` |
| `max_steps` | `max_steps` calls without the result |
| `budget` | the model's token budget or context ran out |
| `timeout` | `timeout_ms` passed: while waiting for a free place on the model, while the model writes, or between steps |
| `init_failed` | `init` failed (an `Err`, or a `bail` in it): `init failed: <its error>` |
| `not_announced` | AI nodes exist, and none runs this agent |
| `node_full` | `keep alive`: the AI node holds as many persistent agents as it can |
| `evicted` | `prompt` on a persistent agent that is gone: idle too long, closed, or a handle with a wrong token |
| `prompt_queue_overflow` | `prompt`: `ai.core.PROMPT_QUEUE_DEPTH` (128) prompts are already waiting for this agent |
| `node_lost` | a streaming call's AI node was lost after its first token (or no AI node could finish it) |
| `interrupted` | a streaming call only: a tool that touches the world was lost, or the AI node after such a tool ran (below); `message` is the trail, in `core.fault`'s text form |
| `internal` | a result that passed the dispatcher and still didn't decode: a bug in Leonardo |

When no AI node is in the cluster, the call raises `LLMNodeNotAvailable`
(design AI-D9), as a runtime error does. A **pure** agent (no tool that
touches the world) whose AI node is lost starts again on another one
that runs the agent; with none left, it raises `LLMNodeNotAvailable`.

### When a node is lost: `Support.Interrupted(trail)`

An agent touches the world when one of its tools can (design F1); `check
--effects` lists it like a function, with the path through that tool:

```
app.support.Support   touches the world, can be interrupted   app.support.Support → app.support.refund → ...
app.support.Summary   pure
```

Such an agent has the outcome every function that touches the world has
(`docs/fault-recovery-guide.md` §4-§5):

```
match app.support.Support("c42", "Refund order 7")
    Ok(a: Answer) => reply(a.text)
    Err(app.support.Support.Interrupted(t)) => reconcile_refund(7, t)
    Err(e: AgentError) => log(e.kind)
```

It comes back `Support.Interrupted(trail)` in two cases:
- **a tool that touches the world was lost** (its node died after the
  call may have run, F2). `bail`, `otherwise` and `retry` don't apply:
  the model would call `refund` again while the first may have gone
  through. The loop stops;
- **the agent's AI node was lost** after the call started (F8). The call
  is not started again elsewhere, since a tool may have run.

**The trail is the agent's steps**, each named by its tool: a step done,
the one interrupted lost, and below it what that tool's own outcome knew.
`core.fault`'s `Trail` reads it:

```
app.support.Support            lost
    status                     done
    refund                     lost
```

Each step is journaled under the agent's task (design F4): *step started*
before its tool runs, waited for, and *step done* after. A journal that
refuses a started step (the task has been sealed: its caller decided
without it) or can't be reached stops the agent there, without running
the tool. So an AI node that is alive but cut off never starts a tool
after its caller has decided (F5).

A **persistent agent's** prompt has the outcome
`PersistentAgent.prompt.Interrupted(trail)`, the type's and the method's
name whatever the agent, as an interface method's
(`docs/fault-recovery-guide.md` §11). The interrupted turn is rolled
back: the conversation and the state are as before the prompt (design
§4.3). A lost AI node still loses its persistent agents
(`LLMNodeNotAvailable`, F7). A **streaming** call can't carry an outcome
in its elements: it ends with an `Err` of kind `interrupted`.

**Lambda tools** are function values: an outcome inside one aborts the
task, as in any lambda (`docs/checkpoint-epic-b.md` B-D7). Write a tool
that touches the world as a function.

**What the model reads when a tool fails** (`retry`), and what `bail`
puts in its message: the tool's error as text. An error that is a
`String` is the text itself, a record is its JSON, and an error whose type
the compiler can't see from the function's body (an error passed on from
another call) is "it returned an error"; `None` is "it returned nothing".
Arguments that don't decode give the codec's message, such as
`field 'order_id': expected a number`, and a tool name the model made up
gives "there is no tool 'name'". A result that doesn't decode goes back to
the model the same way, as for `retry`; every attempt is a step.

### Persistent agents: `keep alive`

Any agent becomes persistent when its caller says so (design §4.3):

```
PersistentAgent(Support): a = Support("c42", "Hi") keep alive bail
Answer: r1 = a.prompt("Where is my order?", []) bail
Answer: r2 = a.prompt("Cancel it", [order as JsonValue]) bail
Result(Bool): undone = a.forget_last()      # back to before r2's turn
Bool: gone = a.close()
```

- **`A(args) keep alive`** creates the agent on an AI node that runs it,
  runs its `init` and its prompt as the first turn, and returns
  `Result(PersistentAgent(A))`: the handle, or `Err` (`node_full`,
  `init_failed`, ...). The first turn's answer is not returned.
- **`h.prompt(text, values)`** is the next turn of the same conversation,
  on the same AI node, and returns `A`'s own `Result`. `values` is an
  `Array(JsonValue)` of context values the message carries. Prompts on
  one agent run one at a time, first come first served; at most
  `ai.core.PROMPT_QUEUE_DEPTH` (128) wait (`prompt_queue_overflow`). A
  prompt's `timeout_ms` counts from when it is queued: its wait for its
  turn and the turn itself together (`timeout`).
- **`h.prompt_tokens(text, values)`** is the same turn with its answer
  as a `Stream(Result(String))`, as `A.tokens` gives (below), for an agent
  whose result is a `String` (E075 otherwise): `Ok(token)` per piece, a
  last `Err(AgentError)` if the turn failed, then the close. The agent's
  tools run during the turn as for `prompt`. A lost AI node ends it with
  kind `node_lost`, before the first token too: the conversation was on
  that node, so no other node can take the turn.
- **`h.forget_last()`** puts the agent back as it was before its last
  prompt, its state and its conversation, in its turn like a prompt:
  `Ok(true)`, `Ok(false)` when there is nothing to take back (no prompt
  since `keep alive`, or the last one already forgotten), or `Err`
  (`evicted`, `timeout`). For a caller that checks an answer before
  anyone sees it: one it rejects can be forgotten, so the next turn
  doesn't build on it. A turn that ended with an agent error is
  remembered as far as it went, and can be forgotten too.
- **`h.close()`** evicts it at once: `true`, or `false` if it was gone.
- **`state` lasts the agent's life.** Its variables keep their values
  across prompts; a lambda tool writing them writes the agent's own
  variables. A plain call has state too, for its one call.
- **A turn that raises leaves the agent as it was before the turn**: the
  state and the conversation are put back (AI-D17). The raise itself
  aborts the caller's task, as any raise in a remote call does.
- **An idle agent is evicted** after the AI node's
  `persistentAgent.time` seconds (300 by default); its next prompt is
  `Err` of kind `evicted`. **A lost AI node loses its agents**: the next
  prompt raises `LLMNodeNotAvailable` (v1, AI-D18).
- **The handle is a record**, `(agent, node, id, token)`: it goes
  through JSON (`a as JsonValue`, `v as PersistentAgent(Support)`,
  `a.serialize_json()`), so that it can be kept in an HTTP session. It is
  a reference, not an owner: dropping it doesn't end the agent.

### Streaming: `A.tokens(args)`

An agent whose result is a `String` can stream its answer as the model
writes it (design AI-D14):

```
callable public fn ask(customer_id: String, question: String) -> Stream(Result(String))
    ask.rest_route(RestRoute("/ask/{customer_id}", "POST", "ask", false))
    return Support.tokens(customer_id, question)
```

- **`A.tokens(args)`** takes the agent's own arguments and returns
  `Stream(Result(String))` at once: `Ok(token)` for each piece of the
  answer, in order, then an `Err(AgentError)` as the last element if the
  call failed, then the stream's close. The tokens put together are the
  answer a plain call returns. An agent with another result type is E075:
  a structured result's tokens are JSON being written, so it arrives
  whole.
- **Read it like any stream**: `st.subscribe()`, then `read()` until
  `None`. No token is lost to a late subscriber.
- **`ai.core.prompt_tokens(text, model)`** is basic prompting's streaming
  form.
- **A lost AI node:** before the first token, the call starts again on
  another AI node, invisibly; after it, the stream's last element is
  `Err` of kind `node_lost`, since no other node can write the same
  answer. The app decides: ask again, or tell the user.
- **To a browser, as Server-Sent Events:** a `callable` returning
  `Stream(Result(String))` is served by the REST gateway as
  `text/event-stream`: `event: token` with the token as `data`, `event:
  error` with the `AgentError` as JSON, and `event: done` at the end. A
  browser reads it with `EventSource` or `fetch`. A client that
  disconnects changes nothing: the call runs to its end within its
  limits.

### What an agent compiles to

An agent compiles to an interface and ordinary functions, so that every
other part of Leonardo treats it like code a developer wrote (design
AI-D0, AI-D21, §3.4 P4). For `Support` the compiler generates, in the same
module (`compiler/src/agent_lower.rs`):

| Generated | Does |
|---|---|
| `Support__record` | the agent's record, an interface: its parameters, its `state` and its driver session are fields; its tools (`__tool_<name>`), dispatcher (`__dispatch`), spec (`__spec`, the `ai.core.AgentSpec` with a JSON Schema per tool and for the result), `init` (`__init`), first turn (`__first`) and later turns (`__next`) are methods |
| `Support` | the agent: checks that some node runs it, then calls `Support__run` |
| `Support__run` | a plain call, routed to an AI node: a temporary record, its one turn |
| `Support__keep`, `Support__create` | `keep alive`: the check, then the routed creation, whose record goes to the AI node's agent table |
| `Support__prompt`, `Support__prompt_run`, `Support__close`, `Support__close_run` | `prompt` and `close`, routed to the handle's AI node only |
| `Support__turn`, `Support__save`, `Support__restore`, `Support__forget` | what the AI node's agent table calls on a kept record |
| `Support__agent` | the handle record, `PersistentAgent(Support)` |
| `Support__tokens`, `Support__tokens_go`, `Support__tokens_run` | `Support.tokens(args)`: the stream on the caller's node, the call in a `future fn`, the routed streaming call |
| `Support__result_of`, `Support__decode`, `Support__make` | the result's decode, during and after the session; a new record |

These names start with the agent's name and two underscores; a module
shouldn't declare anything of its own with such names. `ai.core`'s loop
opens a session with the model's driver (`driver.ai`), hands each call
the model makes to the dispatcher, feeds the outcome back, and stops when
the model assigns the result variable.

### Testing an agent

The scripted driver is a `driver.ai` with no model
(`runtime/ai-driver-scripted-src/ai.leo`, built by `make -C runtime` into
`runtime/ai-driver-scripted/ai-driver-scripted.zip`): a JSON file says,
per agent, which calls the "model" makes and which result it assigns.

```json
{"app.support.Support": [
    {"expect_task": "Where is order 7?", "call": "status", "args": {"order_id": 7}},
    {"expect_fed": "status returned: {\"id\":7", "call": "answer",
     "args": {"text": "It shipped.", "escalate": false}}
]}
```

A step makes one call (`call`, `args`) or stops (`stop`). It may first
check what the agent sent, by substring: `expect_task`, `expect_context`
(what `init` returned), `expect_instructions`, `expect_tools` (the tools'
specs as JSON) and `expect_fed` (the last outcome, `"<tool> returned:
<json>"` or `"<tool> failed: <text>"`). A check that fails stops the
session, and the agent returns `Err` of kind `budget` with the difference
in its message. `repeat` makes a step several times, `sleep_ms` waits
before it. An agent's entry may also be a list of such lists, one per
call of the agent, in order; a persistent agent's every turn (its
creation, then each `prompt`) takes the agent's next run, the prompt's
text as its task. Two more checks are for those turns: `expect_values`
(the prompt's context values, as JSON) and `expect_history` (the
conversation so far: the first task, then each prompt's text, one per
line). A streaming call (`tokens`, `prompt_tokens`) gets a result step's
text token by token first: the step's `"tokens"` array, or else the
words of the reply, `sleep_ms` before each. A `prompts` key answers
`ai.core.prompt`:
`[{"expect_text": "<substring>", "reply": "<text>"}]`, the first entry
whose `expect_text` is in the prompt answering it (no `expect_text`: any
prompt).

An agent runs on an AI node: a node started with `--enable-ai`, which
loads the AI driver package and its settings, announces its agents and
models to the cluster, and never calls `run()`. The program itself runs
on a regular node that joins it. The scripted driver's settings name the
models it pretends to run and the script:

```json
{"models": [{"name": "gemma-3-4b", "sha256": "aaaa"}], "script": "script.json",
 "persistentAgent": {"time": 300, "max": 64}}
```

`persistentAgent` is the runtime's, whatever the driver: the idle timeout
in seconds and the most persistent agents the node holds (both optional,
these are the defaults).

```
leonardo-c build app.leo --cluster=enabled -o app.zip
PKGS="--pkg=runtime/sdk-lib/sdk.zip --pkg=runtime/default-driver/runtime-drivers.zip \
      --pkg=runtime/ai-driver-scripted/ai-driver-scripted.zip"
TLS="--ca=ca.pem --cert=server.pem --key=server.key"
# The AI node:
runtime/leonardo app.zip app.support --cluster=enabled $TLS --rpc-port=7000 \
    --node-id=ai --enable-ai --ai-config=ai.json $PKGS
# The program, on a node that joins it:
runtime/leonardo app.zip app.support --cluster=enabled $TLS --rpc-port=7002 \
    --node-id=app --gossip-node=127.0.0.1:7000 $PKGS
```

A node's `run()` starts before it has joined the cluster:
`ai.core.wait_for("app.support.Support", 60000)` waits until some node
runs the agent. `tests/run_agent_tests.sh` runs every test under
`tests/agents/` this way, and the cluster cases: no AI node (the call
raises `LLMNodeNotAvailable`), a model announced with two SHA256 (the
second AI node's join is refused), and an AI node killed mid-call (the
call starts again on the other one).

### Basic prompting

```
ai.core.prompt(text: String, model_name: String) -> Result(String)
```

One generation, with no agent and no tools: the text `model_name` writes
for `text`, on an AI node that announced that model (this node, if it is
one). `Err` of kind `not_announced` when AI nodes exist but none runs the
model; `LLMNodeNotAvailable` is raised when no AI node is known, or when
every one running the model failed. A call that fails on one AI node
starts again on the next: generating changes nothing outside the node.

## Execution Model

### Sequential semantics — transparent distribution

**The programmer writes sequential code.** All calls block the caller until return. Distribution is a scheduler detail, not a language concern.

```
fn compute(x: Int) -> Int
    Int: a = add(x, 10)         # caller blocks — scheduler may run on node X
    Int: b = multiply(a, 2)     # caller blocks — scheduler may run on node Y
    return b                    # b is guaranteed available here
```

"Async" means **the scheduler chooses the node** — not that the caller continues without waiting. The result is always ready before the next line.

### Call flow

1. The caller constructs a **thunk** with the function signature + arguments
2. Calls `leo_thunk_exec_sync(thunk, ...)` — blocks
3. The **scheduler** decides: run locally or on a remote node?
   - **Local**: executes the thunk on the local worker thread
   - **Remote**: serialises arguments → sends to node → waits for result → receives → deserialises
4. The result is written to the caller's result buffer
5. For `interface` types: if remote call, runs `patch` on the caller's fields
6. The caller resumes with the result available

### Lambda calls — same mechanism

Calls to `fn(T)->R` variables follow the same path as calls to named functions: they construct a **closure thunk** `{ run_fn, closure, args... }` and call `leo_thunk_exec_sync`. There are no raw indirect calls at IR level.

```
fn(Int) -> Int: f = fn(x: Int) => x * 2
Int: r = f(5)    # same thunk mechanism as any other call
```

### Task serialisation

Code is part of the bootstrap — already on all nodes. The scheduler serialises only data:

```
Task sent to node X
    fn reference  myapp.compute
    checksum      abc123
    arguments     { x: 5 }
    interface     { User: name="Alice", age=30 }   # scalar fields only
```

### Future parallelism — Block-level data-flow

**The long-term ambition is automatic block-level parallelism.**

Every indented block inside a function is a schedulable unit. The JIT builds a dependency graph from cross-block variable references and exploits every independence it finds.

```
fn process(data: Array(Int)) -> Int
    Array(Int): evens = filter(fn(x) => x % 2 == 0, data)   # __block_1
    Array(Int): odds  = filter(fn(x) => x % 2 != 0, data)   # __block_2
    Int: sum_e = sum(evens)                                   # __block_3 — depends on evens
    Int: sum_o = sum(odds)                                    # __block_4 — depends on odds
    return sum_e + sum_o                                      # __block_5 — depends on both
```

Dependency graph (DAG):
```
data ──► __block_1 (evens) ──► __block_3 (sum_e) ──┐
                                                     ├──► __block_5
data ──► __block_2 (odds)  ──► __block_4 (sum_o) ──┘
```

`__block_1` and `__block_2` have no mutual dependency → the scheduler runs them in parallel on different nodes. `__block_3` waits for `__block_1`, `__block_4` waits for `__block_2`. The programmer wrote sequential code; the JIT extracted the parallelism.

**Why Python-style syntax is structurally important here:**
Every indented block has unambiguous syntactic boundaries. The compiler assigns internal names to each block (`myapp.process.__block_1`, etc.) and registers them in the Symbol Table — exactly like anonymous functions (`__anon_N`). In a brace-delimited language, statements have no structural identity; in Leonardo every block *is already* a nameable unit.

**Correctness rule — cross-block references:**
If block B reads a variable written by block A, B cannot start until A has returned its result. The JIT builds the DAG at runtime from the write/read map of blocks and schedules only blocks with no incoming dependencies.

**Variables crossing block boundaries:**
Follow the same serialisation model as interfaces:
- Same node: pass by reference (zero overhead)
- Different nodes: serialise value → send → deserialise → serialise result on completion

**Current constraint — loops:**
Loop iterations are sequential by default. Each iteration can read variables written by the previous iteration (accumulator pattern). The JIT cannot parallelise loop iterations without first proving they are independent — more complex analysis, future work.

**This model requires:**
1. **Compiler**: assigns internal names to each block, registers in Symbol Table, annotates which variables each block writes and reads
2. **JIT**: builds the dependency DAG at runtime, dispatches independent blocks in parallel, resolves dependencies as results arrive
3. **Cross-block variables**: must be serialisable — same rules as interfaces (scalars, strings, arrays yes; function pointers no — those stay in the Symbol Table)

---

### `do` blocks — explicit structured fiber parallelism

The vision above is **automatic**: the JIT infers a dependency graph from
every indented block and exploits whatever independence it finds, with no
syntax marking which blocks are actually meant to run concurrently. It
remains unimplemented future work. `do` blocks are a different,
**explicit** mechanism that ships instead of it for v1 — the developer
marks exactly which blocks run concurrently, the compiler checks the
concurrency is actually safe at compile time (not inferred, and not
guessed at runtime), and nothing about this section supersedes or
implements the automatic vision above; they are two distinct primitives
that could, in principle, coexist later.

```
fn process_request(req: Request) -> Response
    do a
        return validate(req)
    do b
        return enrich(req)

    ValidationResult: v = a.await()
    EnrichedData: e = b.await()
    return combine(v, e)
```

`do <label>` opens an indented block that starts running concurrently
with the rest of its enclosing function, the instant its declaration is
reached — the same "fire, keep going" shape `future fn` already has, but
scoped to a block instead of a whole function. `label` is an ordinary
identifier scoped to the enclosing function; it is not a variable of the
block's result type, it only supports `.await()`.

**Why this is a genuinely different primitive from `future fn`, not sugar
over it.** A `do` block never needs to *suspend* mid-execution: blocking
I/O, `.await()` on anything, and nested `do` blocks are all compile-time
errors inside one (see restrictions below), so a `do` block always either
runs to completion on whichever worker picked it up, or hasn't started
yet. That means it needs none of `future fn`'s heavier machinery —
`Promise(T)` boxing, cross-node serialization, a joinable-task/abandonment
protocol — and runs on a small, fixed-size stack instead of an ordinary
frame. Concretely: a bounded-concurrency queue (capacity = the node's
physical core count, deliberately never auto-growing the way `future
fn`'s worker pool does — a `do` block is defined as small, short-lived,
CPU-only work, so there's no "might be blocked on a syscall" justification
for growth) serviced by the *same* worker pool `future fn` already uses,
not a second scheduler. See `docs/labeled-do-design.md` for the full
design rationale, including a discrete-event simulation validating that
neither queue starves the other under mixed load.

**The borrow window.** A `do` block reads and/or writes free variables
from its enclosing scope. From the moment a `do` block's declaration is
reached until its label's `.await()` is consumed, every free variable the
block touches — read or write, directly or through any `sync`/`local fn`
call it makes (those already pass by reference with no write-back
visible at the call site, per this spec's own call-semantics table) — is
**locked**: the enclosing function may not read or write it either, and
no *other* `do` block declared in that same window may touch it either.
This is full disjointness, not just "no conflicting writes," specifically
because a `sync`/`local fn` call can mutate through a reference with no
syntactic assignment at the call site — checked at compile time, not
guarded at runtime. Once `.await()` releases the lock, the block's result
is an ordinary immutable value, freely usable by any `do` block declared
afterward — so a sequential dependency between two blocks (`b` using `a`'s
already-awaited result) falls out naturally, no special-casing needed.

**Restrictions, all enforced at compile time:**
- **No nesting.** A `do` block's body may not contain another `do`. This
  is purely lexical — readability, and closing off nesting as a workaround
  for the stack budget below. Calling an ordinary function that itself
  contains its own `do` block is unrestricted: that inner block dispatches
  as an independent unit with its own budget, not extra depth on the
  caller's.
- **No `.await()` inside a `do` block**, on anything — not a sibling
  label, not a `future fn`'s `Promise(T)`. The enabling assumption behind
  the whole run-to-completion model above.
- **No blocking I/O** — sockets, file I/O, or anything else that can
  suspend the calling OS thread, **including through any function the
  block calls**: E041 names the path to the blocking operation
  (`app.helper → app.nap → runtime.core.ffi.Time.leo_sleep_millis`).
- **No unhandled `raise` escaping a `do` block.** `future fn`'s own
  `.await()` force-wraps its result as `Result(T, E)` specifically to give
  a cross-thread unhandled `raise` an `Err(...)` slot to land in (see
  "Deferred execution" above) — a `do` block has the same cross-thread
  hazard, but its result type isn't always `Result`-shaped, so there's no
  slot to reuse. A `do` block that can raise must catch it locally with
  `try`/`catch` before its result can be inferred.
- **A fixed, small stack budget, checked at compile time (E043).** The
  compiler sums a `do` block's own direct local-variable declarations
  against a small fixed budget (1024 bytes / 8-byte slot = 128
  declarations); exceeding it is a compile error, not a warning —
  overflowing a fixed stack is memory corruption, not a soft tradeoff.
  Counts only the block's own direct declarations, recursively through
  its own nested match/loop/try/sync statement lists — never a called
  function's own locals, which get their own frame and their own budget.
  Recursive calls inside a `do` block are *not* specially restricted and
  can still exceed this budget in a way the static estimate can't see —
  the same accepted, pre-existing risk unbounded recursion already is
  everywhere else in the language, not a new hard error.

**Result type — inferred, never declared.** A `do` block's result type is
inferred from its exit points (its tail expression, and every `bail`
site's own operand/mapper shape) in two passes: first collecting the
shape each exit point produces, then validating each `bail` site against
whatever the block converged on. If every exit point produces the same
shape, `.await()` yields an ordinary `Result(T,E)`/`Option(T)`, consumed
exactly like any other — including a further `bail` in the caller. If
exit points produce genuinely different shapes (e.g. one `bail` mapping to
`Result(String, FooErr)`, another to `Result(String, BarErr)`), the
compiler synthesizes an anonymous closed variant unique to that block —
one arm per shape actually proven reachable, nothing else representable —
consumed with an ordinary `match` against `Ok(...)`/`Err(...)`/
`Some(...)`/`None`, narrowed to whichever constituent shape actually
matches, and which arm matched tells the caller exactly which exit point
fired. Note: like every other `match` in Leonardo, this is **not**
compile-time exhaustiveness-checked — the language has no such check
anywhere (see `docs/labeled-do-design.md` §6's "Correction" note) — an
unhandled shape compiles cleanly and falls through to undefined behavior
if actually hit at runtime, same as an unhandled `Result`/`Option` arm
does today.

**Implementation status:** implemented, with one narrow, honestly-scoped
gap remaining. `do` blocks parse (the grammar above is real), the
borrow-window rule is enforced (**E037**/**E038**), and all five
restrictions above are enforced (**E039** nesting, **E040** external
`.await()`, **E041** blocking I/O, **E042** unhandled `raise`, **E043**
stack budget). The two-pass result-type inference is implemented and
validates `bail` sites against the block's own inferred type, and
`label.await()` types — a `DoHandle(T)` yields `T`
directly (never `Result`-wrapped, unlike `Promise(T)`), and `Ok`/`Some`/
`Err` patterns see through a synthesized `ClosedVariant` to the matching
constituent shape. The runtime dispatch is implemented:
`runtime/scheduler.c` has a bounded-concurrency `do`-block queue
(capacity-gated at the physical core count) serviced by the same worker
pool `future fn` already uses (`leo_do_submit`/`leo_do_await`/
`leo_do_drop`), validated by `runtime/sched_do_test.c` (plain +
ASan/UBSan). Codegen (`compiler/src/codegen.rs`'s `gen_do_block`/
`gen_do_await`) is implemented and compiles real `.leo` programs
end-to-end — `tests/sdk_do_block_test.leo`, JIT-executed for real, covers
scalar compute, sequential dependent blocks, captured-interface mutation
genuinely visible after `.await()` (true cross-thread aliasing, not a
copy), a Unit-returning block, **and a `do` block whose exits genuinely
diverge** (a synthesized `TypeExpr::ClosedVariant` — see the "Result
type" paragraph above): `alloc_closed_variant_tagged` widens
`alloc_tagged`'s strictly-binary tag byte to an N-ary `shape_idx` (bits
2-7, up to 64 shapes) so up to 64 divergent exit shapes share the
existing `{i8, i64}` box without tag-collision, and `gen_closed_variant_match`
decodes it on the consuming side, routed there by `gen_match` on the
scrutinee's own type. The one remaining codegen gap is narrow: a
divergent `do` block whose body also uses `bail` is rejected today with
a clear, loud error naming the real reason (`gen_bail`'s call sites lack
the type context to compute a shape index), not a silent miscompile —
every other combination, including the overwhelming common single-shape
case, is fully implemented. See `docs/labeled-do-design.md` §6/§7/§8 for
each diagnostic's implementation notes and §12 Phase 6 for
the full codegen write-up (including the `ClosedVariant` box layout and
the `bail` gap's own detailed note) and its staged implementation plan.

---

## Memory Management

The runtime manages memory autonomously based on:
1. Where the function runs
2. Who needs the data
3. The type of the data — from the Type Table

See `docs/ownership.md` for the developer-facing ownership model (what
aliases, what moves, what is cloned, and what the compiler optimises), and
`docs/memory.md` for the complete C implementation reference.

### Local vs distributed memory

- Local variables → memory on the executing node
- Data returned to caller → serialised and transferred over the network
- Module-level `static` → node-local memory, zero network (see "`static`
  vs `global`" below)
- Module-level `global` → cluster-distributed, driver-backed (see
  "`static` vs `global`" below)
- Function-level `static` → local node memory

### Frame-based allocation

The runtime uses a **frame-based allocator backed by jemalloc**. Every function call pushes a frame; every heap allocation is registered in the frame's `alloc_list`. On return, `leo_frame_free_full` walks the list and frees all surviving allocations. This eliminates temporary leaks without requiring explicit `free` calls.

For ownership transfer across call boundaries: `leo_ptr_escape` (callee removes from its frame before return) and `leo_ptr_adopt` (caller registers into its own frame after receiving).

---

## Checkpoint and Fault Recovery

### Trigger
Automatic checkpoint after every I/O operation — no explicit declaration required.

### What is saved
```
IP    → instruction pointer of the next instruction after the I/O
dump  → memory dump of the state up to that point
```

### Distribution
Sent to **2 adjacent nodes** — minimises traffic while maintaining redundancy.

### Recovery

| When the node fails | Behaviour |
|---|---|
| During I/O | resumes from the I/O's IP — operation re-executed |
| After I/O | resumes from the next IP |
| Before any I/O | resumes from the start of the function |

### Redundancy chain

```
Node A → checkpoint on Node B and Node C
Node A dies → Node B resumes
Node B → checkpoint on Node C and Node D
Node B dies → Node C resumes
...and so on
```

> Semantic correctness of re-runs is the programmer's responsibility.

---

## Distribution Package

```
Distribution Package
    Type Table      → master data for the memory manager
    Symbol Table    → master data for the scheduler and stream manager
    Code            → bootstrap for every node
```

### Type Table
For each type: qualified name, definition, size, metadata.

```
myapp.User                          # module → global
myapp.process.InputData             # function scope
myapp.process.loop1.Accumulator     # block scope
```

### Symbol Table
For each function, anonymous block, and stream: reference, checksum, metadata.

### Cluster synchronisation

```
new node joins
    Type Table checksum    → match? admitted : rejected
    Symbol Table checksum  → match? admitted : rejected
```

---

## Driver Architecture

| Component | Default | Custom example |
|---|---|---|
| **Filesystem driver** | local filesystem | S3, HDFS, etc. |
| **Memory driver** | local memory | Redis, shared mem, etc. |
| **Serialiser** | native binary format | JSON, Protobuf, etc. |

---

## Runtime — Components

```
Runtime
    Network layer       → cluster topology
    Filesystem driver   → storage
    Memory driver       → local and distributed memory
    Task Scheduler      → distributes tasks, maintains Task Table
    Stream Manager      → manages streams, cursors, and fault tolerance
```

---

## Complete Example — Distributed Word Count

```
module wordcount

import utils.string.split
import utils.math.add
import crypto.hashing
import core.datatype.HashMap

exception FileUnreadable

sync fn new_word_count_map() -> HashMap(String, Int)
    Array(Int): idx = []
    Int: i = 0
    loop
        match i >= 16
            true => break
            false => ()
        idx.append(0 - 1)
        i = i + 1
    return HashMap(hasher: fn(k) => crypto.hashing.hash_str(k), index: idx, keys: [], vals: [], count: 0, cap: 16)

local fn count_words(tokens: Array(String), map: HashMap(String, Int)) -> HashMap(String, Int)
    match tokens
        []           => map
        [w, ...rest] =>
            Int: count = map.get(w).unwrap_or(0)
            map.set(w, count + 1)
            return count_words(rest, map)

fn process_file(path: String) -> HashMap(String, Int)
    try
        HashMap(String, Int): result = new_word_count_map()

        stream s(String)
            loop
                match read_line(path)
                    Some(line: String) => push line
                    None               => close

        s.start
        ptr = s.subscribe()

        loop
            match ptr.read()
                Some(line: String) =>
                    Array(String): tokens = split(line, " ")
                    result = count_words(tokens, result)
                None => ()

        return result
    catch runtime.StreamError(msg: String)
        raise FileUnreadable(path, msg)

public fn run(files: Array(String)) -> HashMap(String, Int)
    Array(HashMap(String, Int)): results = map(process_file, files)
    return merge(results, fn(a: HashMap(String, Int), b: HashMap(String, Int)) =>
        merge_maps(a, b, add)
    )
```

`HashMap` is a `sync` interface (see [`type` vs `interface`](#type-vs-interface)):
`set` mutates the receiver in place and returns `()`, so `count_words` mutates
`map` and passes the same reference forward rather than threading a returned
map through the recursion.

---

## Status and Roadmap

The foundational work this section used to list as "next steps" — the
formal grammar (`docs/leonardo-grammar.ebnf`), lexer, parser, AST,
semantic analysis, and both the single-node and distributed runtime — is
long since implemented; presenting it as not-yet-started would be
actively misleading at this point in the project. For current state and
backlog, see `docs/roadmap.md`; for the day-to-day history of what
changed and why, see `docs/status.md`.

---

## `static` vs `global` — Module-Level Variables

Two distinct module-level variable modifiers exist, with different scope —
see also "Variable Declarations" above.

### `static` — node-local (no network involved)

`static Int: counter = 0` compiles straight to a plain per-node LLVM global
(`@module.counter`). Reads and writes are ordinary local memory accesses —
no command log, no cross-node notification, no network round-trip. Each
node has its own independent copy of the value; nothing keeps them in
sync across the cluster.

Within the node, a `static` is shared by every thread: streams and the
worker threads running other tasks. Each read and each write of a
mutable `static` is a single relaxed atomic access, so a value written by
one thread is seen by a loop polling it in another (the stop-flag
pattern in `docs/fault-recovery-guide.md` §13). It is not a lock: a
read-modify-write such as `counter = counter + 1` run by two threads at
once can still lose an update. A `Bool` static is stored as one byte.

A `static String` (the one heap type a static can hold: its initializer
is a literal) is read as a **copy**, which belongs to the reading
function like any other value it computed. A write replaces the value
and frees the old one; reads copy under the lock writes swap under, so a
value read on one thread can never be freed by a write on another. The
cost is a string copy per read: read a static once into a local when a
loop needs it many times.

> Note for readers of earlier revisions of this document: `static` was
> previously (incorrectly) described here as cluster-wide-consistent via
> a "global memory manager" (`runtime/memory_global.c`) implementing
> Add/Update/Get/Notify. That never matched the implementation — codegen
> never calls any of those primitives for a `static` variable, and
> `leo_global_notify()` in the runtime is a no-op stub. `static` has
> always been, and remains, node-local.

### `global` — cluster-distributed, driver-backed

`global Int: counter = 0` is the actual cluster-wide construct: reads and
writes dispatch to a runtime-selected **driver** package
(`leo_driver_var_get`/`leo_driver_var_set`/`leo_driver_var_add` — see
`docs/driver-model.md` for the full design). Every node runs a driver
that resolves each `global` variable's owner and serves reads/writes
consistently across the cluster; without the cluster option enabled, a
`global` variable behaves like `static` (all access served locally, zero
network) since there is only one node to route to.

```
static Int: counter = 0   # node-local, zero network
global Int: total = 0     # cluster-distributed, driver-backed
```

> `static`/`global` variables live for the program's entire lifetime —
> there is no delete/deallocate operation for either.

---

## Local Memory Manager

The runtime uses a **frame-based allocator backed by jemalloc**. See `docs/memory.md` for full details.

Every function call pushes a frame on entry and pops it on exit. All heap allocations during a call are registered in the frame's `alloc_list` with type-aware destructors. On frame teardown, all registered allocations are freed automatically.

**Key design properties:**
- **Deterministic** — teardown triggered only on function exit, never continuously
- **Precise** — knows exactly what to free; the boundary is the function frame itself
- **Predictable** — no unexpected pauses during execution
- **Type-aware** — complex types (arrays, maps) register custom destructors

---

## Stream Memory Manager

### Two separate components

| Component | Management |
|---|---|
| **Stream body** | same as functions — frame allocation |
| **Data buffer** | dedicated allocation per stream |

### Data buffer

Each stream has a **dedicated buffer** shared across the cluster via the Stream Manager:

```
Stream prices
    ├── body   → memory as function frame
    └── buffer → dedicated buffer
                 [0x00] value1
                 [0x08] value2
                 [0x10] value3  ← cursor consumer A
                 [0x18] value4  ← cursor consumer B
                 [0x20] latest push
```

### Buffer properties

- Fixed size — configurable at startup
- Shared across all cluster nodes
- Consumer cursors point to positions in the buffer
- When full → LIFO — new pushes overwrite the oldest data
- Slow consumers lose unread data

### Lifecycle

```
Bootstrap       → buffer allocated for each declared stream, empty and paused
start stream    → body begins execution, pushes write to buffer
consumer        → subscribe receives a cursor, read advances the cursor
stream full     → LIFO overwrite, slow cursors lose data
close           → buffer remains in memory until program termination
```

---

## Compile Errors

Compile errors must be easy to understand — they indicate the problem, explain why it is an error, and always suggest the solution.

```
Error [E018] — C-ABI type not allowed here
  → src/myapp.leo, line 5

   5 | fn read_chunk(fd: CInt) -> CInt
                      ^^^^^^

  The C-ABI type 'CInt' is only valid in 'extern' signatures, 'sync'/'local' fn
  signatures, or local variables — 'fn' (default/public/protected) may be
  scheduled remotely and can't serialize a C-ABI type.
  Suggestion: use 'Int' instead, or mark the function 'sync'/'local' if it must
  accept a C-ABI type directly.
```

(Note: `local sync fn` — combining two mutually-exclusive execution
modifiers — is rejected by the parser itself, not the type checker: there
is no `FnModifier::LocalSync` to represent it, so `local` is consumed and
the parser then expects `fn` but finds the leftover `sync` token,
producing a generic "expected 'fn', found 'sync'" parse error rather than
a dedicated error code.)

```
Error [E002] — Modifier not allowed in this scope
  → src/utils/math.leo, line 8

   9 |     private Int: x = 0
           ^^^^^^^

  'private' is not valid inside a function.
  Suggestion: remove 'private'
```

```
Error [E003] — Missing return
  → src/myapp.leo, line 17

  17 |     y + 1
             ^^^

  Indented block requires explicit 'return'.
  Suggestion: write 'return y + 1'
```

These are a small sample, not the complete set. The compiler now defines
error codes from `E002` through `E055` (with a handful of numbers
retired/never assigned) plus warnings `W001`–`W004`, each raised at a
specific, real check in `compiler/src/semantic.rs`/`typeck.rs`/
`codegen.rs`/`any_lint.rs`. There is no single dedicated error-codes
reference document — codes are documented at their point of use
throughout this spec, and in `docs/cli-reference.md`/`docs/status.md`.

**E076 — a name declared twice in one function body.** See "Variable
Declarations", "No shadowing".

**E077 — a value from a function that returns `()`.** See "Functions",
"No return type means `()`".

**E044 — non-public `interface`/`type` referenced from another module.**
An `interface` or a `type` is visible outside its own module only when
declared `public interface`/`public type` (same rule as `public fn`;
`type` gained this distinction later than `interface` did — see
docs/status.md, both default private now). Referencing it by name from a
DIFFERENT module — as a parameter type, return type, field type, or
nested inside a generic type argument (`Array(Foo)`, `Option(Foo)`, …) —
without `public` is a compile error, not a silent miscompile: before this
check existed for `interface`, the compiler had no diagnostic for it at
all, and a non-public interface used as a structural-conformance
("trait") bound across a module boundary was silently never wired up for
dynamic dispatch, corrupting data at runtime instead; before `type`
gained a public/private distinction at all, every `type` was
unconditionally cluster-wide regardless of intent. See `docs/status.md`'s
CustomMetric and `type`-migration writeups and `compiler/src/typeck.rs`'s
`check_named_type_visibility` for the full mechanism.

---

## Debugging

### Distributed stack trace

Every error shows the full path across nodes:

```
Abend — Unhandled exception: InvalidData("negative value")

Distributed stack trace:
  → [node-3] myapp.validate, line 24
  → [node-1] myapp.process, line 15
  → [node-1] myapp.run, line 8

State at time of error:
  x: Int = -5
  path: String = "/data/input.csv"
```

### Three tools

| Tool | Description |
|---|---|
| **Distributed log** | every node contributes; the runtime orders chronologically |
| **Replay** | checkpoints with IP and memory dump allow step-by-step execution reconstruction — deterministic debugger |
| **Inspect** | query the state of a `global` variable at any time via its driver (see "`static` vs `global`" above) |

> The runtime already has everything needed — IP, memory dump, Task Table, Symbol Table. Debugging is almost free if integrated well.

Implementation details will be defined during development.

---

## Project Architecture

### Components

```
Frontend (Rust + inkwell)
    myapp.leo
        → Lexer
        → Parser
        → AST
        → Semantic Analysis
        → LLVM IR

LLVM Backend
    LLVM IR
        → optimisation
        → native code

Runtime (C)
    independent library
        → memory_local.c
        → memory_global.c
        → memory_stream.c
        → scheduler.c
        → stream_manager.c
        → network.c
        → checkpoint.c
```

The three components are completely independent:
- **LLVM IR** — contract between frontend and backend
- **C ABI** — contract between compiled code and runtime

### Project structure

```
leonardo/
    WORKSPACE                   → Bazel workspace
    BUILD                       → root target
    compiler/
        BUILD
        src/
            main.rs
            lexer.rs
            parser.rs
            ast.rs
            semantic.rs
            codegen.rs
    runtime/
        BUILD
        memory_local.c
        memory_global.c
        memory_stream.c
        scheduler.c
        stream_manager.c
        network.c
        checkpoint.c
    include/
        leonardo_runtime.h
    Cargo.toml
```

### Build System — Bazel

```python
# runtime/BUILD
cc_library(
    name = "runtime",
    srcs = [
        "memory_local.c",
        "memory_global.c",
        "memory_stream.c",
        "scheduler.c",
        "stream_manager.c",
        "network.c",
        "checkpoint.c",
    ],
    hdrs = ["//include:leonardo_runtime.h"],
)

# compiler/BUILD
rust_binary(
    name = "leonardoc",
    srcs = ["src/main.rs"],
    deps = [
        "@inkwell//:inkwell",
        "@llvm//:llvm",
    ],
)
```

### Implementation order

1. **Lexer** — tokenises the `.leo` source
2. **Parser** — builds the AST from the grammar
3. **Semantic Analysis** — type checking, scope, validations
4. **Codegen** — generates LLVM IR
5. **Base runtime** — single node, local memory, simple scheduler
6. **Distributed runtime** — multi node, global memory, stream manager
7. **Leonardo SDK** — standard library written in Leonardo (after the language is stable)

---

## Design Decisions — Notes

### Leonardo SDK (standard library)

The standard library of Leonardo will be written **in Leonardo itself**, not in C or Rust. It is part of the runtime/SDK distributed with the compiler.

**Motivations:**
- SDK code is distributed automatically like any other Leonardo module
- Validates the language's ability to self-host
- Does not mix C semantics with Leonardo semantics
- SDK modules follow the same visibility and distribution rules as user code

**Timing:** to be implemented after the language is sufficiently stable — not now.

---

### Compiler — `--strict` flag

`--strict` promotes `Any`-related warnings to compile errors. Recognised by
`check`, `compile`, `run`, and `build` (see `docs/cli-reference.md` §1.2a
for the full reference).

**Without `--strict` (default):** the compiler flags every use of `Any` it
considers risky but never blocks compilation over it:
- **W002** — an `Any` written explicitly by the developer (parameter,
  variable, return type, cast, typed pattern) — `compiler/src/any_lint.rs`.
- **W003** — the type checker (or codegen's own independent inference)
  couldn't determine a more precise type and fell back to `Any` on its
  own — `TypeChecker::warn_any_inferred` / `CodeGen::warn_any_inferred`.

**With `--strict`:** the mere presence of either warning becomes a compile
failure — same warning text (`Warning [W0XX]`, `Attenzione [W0XX]` with
`--lang it`), followed by a
`--strict: N 'Any'-related warning(s) ... promoted to a compile error`
summary line and a non-zero exit. Scope differs slightly by command:
`check`/`compile`/`run` only enforce it against the entry file (never the
SDK modules it transitively imports); `build` enforces it against exactly
the files/folder named on the command line (again, never SDK dependencies
auto-discovered to resolve cross-module calls). Without `--strict`,
nothing changes from today's default behaviour — the warnings still
print, compilation still succeeds.

This is not the whole-program "any type ambiguity anywhere is an error"
switch one might imagine from the name — it is scoped precisely to the
two warning classes above, which already exist and are already precisely
located. Broader ambiguity classes, if any turn up, are future work.

---

### Runtime JIT — Distribution at Runtime

The Leonardo runtime is **JIT** (Just-In-Time). Distribution decisions do not happen at compile time but at runtime, based on profiling and node capacity.

**Flow:**

```
Compile time
    → LLVM IR with uniform thunk dispatch
    → no distribution decisions — the compiler does not know which nodes exist

JIT bootstrap
    → profiles call frequency
    → monitors node capacity in the cluster
    → knows the network topology

JIT runtime
    → hot functions running locally → optimise/inline the thunk (zero overhead)
    → functions that benefit from distribution → inject serialisation code
    → node fails → deoptimise to thunk path → re-route via checkpoint
```

**Architecture implications:**

- The thunk-based calling convention is NOT overhead — it is the JIT's interception point
- The Symbol Table and Type Table are the JIT's map: what can be distributed and how to serialise it
- The checkpoint system is the deoptimisation mechanism: roll back to last checkpoint, re-route to another node
- The JIT can speculate "local execution" and optimise, then deoptimise if conditions change

This model is analogous to the HotSpot JVM approach (speculative optimisation + deoptimisation) applied to distribution.

---

### Error Handling — Coexistence of Result and Exception

Leonardo maintains both mechanisms:

- `exception` cannot cross node boundaries — if a remote function raises an unhandled exception, the caller's task raises in turn, with a reason naming the exception and its `String` payload, as a local body that raised would (docs/checkpoint-design.md). A `future fn`'s raise arrives at `.await()` as `Err` with that reason as a `String`. There is no `RemoteException` type (E021 names it if written)
- Java/Kotlin developers use `try/catch`; distributed code uses `Result`
- The two models are additive, not conflicting
