# Leonardo SDK — Developer Guide

**Audience:** application developers writing Leonardo programs.
**Not this doc:** language syntax (see `docs/leonardo-spec.md`), the ownership/memory model (see `docs/ownership.md` — read it once before writing serious Leonardo code), the C runtime/ABI internals (see `docs/sdk-runtime.md`), the distributed-scheduler design (see `docs/distributed-scheduler-architecture.md` and `docs/driver-model.md`), build history (see `docs/status.md`).

This is a task-oriented tour of the standard library: what each module does, how to import and call it, and the handful of conventions and gotchas that apply across the whole SDK. Every example on this page is real Leonardo syntax, checked against the current compiler.

**Updated for release `0.1.dist`** — this pass adds everything shipped since `0.1`: distributed clusters and `global` variables (§19), plus `core.strings`, `core.regex`, serialization, `crypto.encoding`, `core.binary`, `core.compress`, `core.uuid`, `net.tls`, `Stream(T)`, and seven more `core.datatype` containers.

---

## Table of Contents

1. [Conventions](#1-conventions)
2. [core.bytes — String ⇄ Array(Byte)](#2-corebytes--string--arraybyte)
3. [core.strings — string toolkit](#3-corestrings--string-toolkit)
4. [core.json — JSON parsing](#4-corejson--json-parsing)
5. [core.regex — regular expressions](#5-coreregex--regular-expressions)
6. [core.math — math functions](#6-coremath--math-functions)
7. [core.datatype — containers](#7-coredatatype--containers)
   - [HashMap(K, V)](#hashmapk-v)
   - [Vector(T)](#vectort)
   - [SortedArray(T)](#sortedarrayt)
   - [ArrayList(T)](#arraylistt)
   - [Stack(T)](#stackt)
   - [Deque(T)](#dequet)
   - [BinaryIndex](#binaryindex)
   - [LRUCache(K, V)](#lrucachek-v)
   - [PriorityQueue(T)](#priorityqueuet)
   - [RingBuffer(T)](#ringbuffert)
   - [Set(T)](#sett)
   - [Trie](#trie)
   - [BloomFilter(T)](#bloomfiltert)
   - [Graph(V, E)](#graphv-e)
   - [Which container do I want?](#which-container-do-i-want)
8. [Serialization: `.serialize()` / `.patch()` / `.deserialize()`](#8-serialization-serialize--patch--deserialize)
9. [crypto.hashing — hash functions](#9-cryptohashing--hash-functions)
10. [crypto.encoding — hex and base64](#10-cryptoencoding--hex-and-base64)
11. [core.binary — fixed-width packing](#11-corebinary--fixed-width-packing)
12. [core.compress — zlib compression](#12-corecompress--zlib-compression)
13. [core.uuid — UUIDs](#13-coreuuid--uuids)
14. [net.tcp and net.http — networking](#14-nettcp-and-nethttp--networking)
15. [net.tls — mutual-TLS sockets](#15-nettls--mutual-tls-sockets)
16. [Stream(T) — async data flow](#16-streamt--async-data-flow)
17. [os.* — filesystem, process, shell, time, random](#17-os--filesystem-process-shell-time-random)
18. [io.console — console I/O](#18-ioconsole--console-io)
19. [Distributed Leonardo — clusters, `global` variables, remote execution](#19-distributed-leonardo--clusters-global-variables-remote-execution)
20. [Error handling: Result vs exception](#20-error-handling-result-vs-exception)

---

## 1. Conventions

**Importing.** Every SDK module is imported by its full dotted path, and called through that path (or a local alias):

```
import core.math
import core.datatype.Vector as Vector

Float: r = core.math.sqrt(2.0)
Vector(Int): v = Vector([1, 2, 3])
```

**Everything here is pure Leonardo.** No SDK module (except the thin `runtime.core.ffi.*` wrappers around actual OS syscalls — sockets, files, processes, clocks, TLS, zlib) is backed by C. `core.json`, `core.math`, `core.strings`, `core.regex`, `crypto.hashing`, every `core.datatype.*` container, and the entire cluster/driver layer (§19) are ordinary Leonardo source you can open and read.

**Almost every function here is `sync`.** Pure, deterministic, single-thread-only logic (hashing, parsing, arithmetic, container operations) has no business being a distribution candidate, so the SDK marks it `sync` throughout. You don't need to do anything about this as a caller — it's just why you won't see the scheduler try to place a `Vector.push()` call on another node. §19 is the one place this changes: a `global` variable's reads/writes and an explicit `remote_call` genuinely do cross node boundaries by design.

**Generic containers take their comparator/hasher as an inline lambda, not a named function.** This isn't a style preference — passing a plain top-level `fn` reference where the SDK expects a `fn(...) -> ...` value doesn't work correctly today:

```
# Do this:
SortedArray(Int): sa = SortedArray(fn(a: Int, b: Int) => a - b, [])

# Not this — compiles, but crashes the first time the comparator is
# actually called:
sync fn my_cmp(a: Int, b: Int) -> Int
    return a - b
SortedArray(Int): sa = SortedArray(my_cmp, [])   # DON'T
```

Every constructor below that takes a comparator or hasher shows the inline-lambda form — always write it that way.

**Result vs exception.** SDK functions that can fail in a way you're expected to handle return `Result(T)` or `Option(T)`. Functions that raise `exception` are signaling a caller bug (index out of range, a domain error like `sqrt(-1)`), not a recoverable condition — see [§20](#20-error-handling-result-vs-exception).

---

## 2. `core.bytes` — String ⇄ Array(Byte)

Converts between `String` and `Array(Byte)`. This is the one place raw bytes and text meet — every module that needs to build a string from bytes (`core.json`'s escape decoding) or send text over a socket (`net.http`) goes through here.

```
import core.bytes

Array(Byte): raw = core.bytes.from_string("hello")
String: back = core.bytes.to_string(raw)
```

| Function | Signature | Notes |
|---|---|---|
| `from_string(s)` | `String -> Array(Byte)` | |
| `to_string(b)` | `Array(Byte) -> String` | |
| `is_digit(b)` | `Int -> Bool` | `sync`. `b` is a byte value (e.g. from `.byte_at(i)`), true for ASCII `'0'`–`'9'` (48–57). Shared by `core.json` and `net.http` for number parsing. |

---

## 3. `core.strings` — string toolkit

`String` itself is a compiler builtin, like `Array(T)` — there's no way to attach new methods to it from SDK code, so this is a module of plain functions (`core.strings.trim(s)`), not an `interface String`. Built entirely on the compiler primitives `core.json`/`net.http` already use: `.len()`, `.byte_at(i)`, `.substring(from, to)`, and `core.bytes` for the `Array(Byte)` bridge.

```
import core.strings

Bool: yes = core.strings.starts_with("hello world", "hello")     # true
String: t = core.strings.trim("  padded  ")                       # "padded"
Array(String): words = core.strings.split_whitespace("a  b\tc")   # ["a", "b", "c"]
String: msg = core.strings.format("{} is {} years old", ["Ada", "36"])
```

**ASCII-only by design.** `to_upper`/`to_lower` map `'a'-'z' <-> 'A'-'Z'` only, and `reverse()` reverses raw bytes — correct for ASCII, but it will corrupt any multi-byte UTF-8 sequence (byte order within a multi-byte codepoint gets scrambled). There's no UTF-8 decoding primitive in the language yet to do this properly for arbitrary Unicode text.

### Search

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

### Split / join

| Function | Signature | Notes |
|---|---|---|
| `split(s, sep)` | `(String, String) -> Array(String)` | Keeps empty segments (`"a,,b".split(",")` is `["a", "", "b"]`); empty `sep` returns `[s]` unchanged |
| `split_whitespace(s)` | `String -> Array(String)` | Splits on runs of space/tab/`\n`/`\r`, discards empty segments — the shell/awk-style "words" split |
| `lines(s)` | `String -> Array(String)` | Splits on `\n`, trims a preceding `\r` (so both `\n` and `\r\n` work); no trailing empty line for a string ending in `\n` |
| `join(parts, sep)` | `(Array(String), String) -> String` | |

### Trim / pad

| Function | Signature | Notes |
|---|---|---|
| `trim(s)` / `trim_start(s)` / `trim_end(s)` | `String -> String` | Whitespace = space/tab/`\n`/`\r` |
| `pad_left(s, width, pad)` / `pad_right(s, width, pad)` | `(String, Int, String) -> String` | `pad` is treated as a single character — only its first byte is used |

### Case / transform

| Function | Signature | Notes |
|---|---|---|
| `to_upper(s)` / `to_lower(s)` | `String -> String` | ASCII only |
| `reverse(s)` | `String -> String` | Byte reverse — ASCII only |
| `repeat(s, n)` | `(String, Int) -> String` | `""` for `n <= 0` |
| `replace(s, from, to)` | `(String, String, String) -> String` | Replaces every occurrence |
| `replace_first(s, from, to)` | `(String, String, String) -> String` | |
| `format(template, args)` | `(String, Array(String)) -> String` | Replaces each `{}` in order with the corresponding (already-stringified) element of `args`; extra `{}` past the end of `args` are left literal |

---

## 4. `core.json` — JSON parsing

A recursive-descent JSON parser. One entry point, one value type.

```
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

### `parse(text) -> Result(JsonValue)`

Parses a complete JSON document. `Err(JsonError(message))` for malformed input or trailing data after the value — there's no "parse what you can" mode.

### `JsonValue` — reading a parsed document

| Method | Returns | Notes |
|---|---|---|
| `.is_null()` / `.is_bool()` / `.is_number()` / `.is_string()` / `.is_array()` / `.is_object()` | `Bool` | Tag check. |
| `.len()` | `Int` | Element count for an array, key count for an object, `0` otherwise. |
| `.get(key)` | `Option(JsonValue)` | Object field lookup by name. `None` if not an object or key missing. |
| `.at(i)` | `Option(JsonValue)` | Array element by index. `None` if not an array or out of range. |
| `.as_string()` | `Option(String)` | `None` if this value isn't a string. |
| `.as_number()` | `Float` | `0.0` if this value isn't a number — check `.is_number()` first if that distinction matters to you. |
| `.as_bool()` | `Bool` | `false` if this value isn't a bool — same caveat as `.as_number()`. |
| `.keys()` | `Array(String)` | Field names in parse order; empty array for a non-object. |

### Writing JSON

| Function | Signature | Notes |
|---|---|---|
| `stringify(v)` | `JsonValue -> String` | Encodes a parsed value back to JSON text. |
| `escape_string(s)` | `String -> String` | Escapes `s` for use inside a JSON string literal (quotes, backslash, control characters); doesn't add the surrounding quotes. |

To build a document from your own values, concatenate with `escape_string`:

<!-- check-snippet: core.json -->
```
String: name = "Ada \"the first\""
Int: n = 3
String: doc = "{\"name\": \"" + core.json.escape_string(name) + "\", \"n\": " + (n as String) + "}"
```

---

## 5. `core.regex` — regular expressions

A Thompson-NFA (Pike's VM) engine — deliberately **not** a backtracking engine. It compiles a pattern to small bytecode and simulates every live thread in lockstep, guaranteeing O(pattern × input) time. No backreferences, no lookaround, but also **no ReDoS**: a pathological pattern can never blow up, which matters more for a distributed-systems language than PCRE-compatibility does. Differential-tested against Python's `re` (471/476 exact matches across 107 patterns).

Supported: literals, `.`, character classes `[abc]`/`[^abc]`/ranges, shorthand classes `\d \D \w \W \s \S`, anchors `^ $`, quantifiers `* + ? {n} {n,} {n,m}` (greedy only), alternation `|`, groups `(...)` / `(?:...)` / `(?<name>...)`, an optional verbose mode and case-insensitive flag. UTF-8 byte-safe: `.` and any class covering the full non-ASCII byte range never split a match across a multi-byte sequence.

```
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

        Array(String) : parts = re.split("a1b22c333d")
        # parts == ["a", "b", "c", "d"] for pattern "[0-9]+"
    Err(e: RegexError) =>
        io.console.println(e.describe())
```

### `compile(pattern) -> Result(Regex)` / `compile_with_options(pattern, verbose, ignore_case) -> Result(Regex)`

`RegexError` has `message: String` and `pos: Int` (the byte offset where compilation failed); `.describe()` formats both.

### `Regex` methods

| Method | Signature | Notes |
|---|---|---|
| `.is_match(s)` | `String -> Bool` | |
| `.find(s)` | `String -> Option(Match)` | Leftmost match anywhere in `s` |
| `.find_all(s)` | `String -> Array(Match)` | Every non-overlapping match |
| `.replace_all(s, replacement)` | `(String, String) -> String` | |
| `.split(s)` | `String -> Array(String)` | Splits on every match |

### `Match` methods

| Method | Signature | Notes |
|---|---|---|
| `.match_start()` / `.end()` | `-> Int` | Byte offsets. (Named `match_start`, not `start` — `x.start` is unconditionally parsed as the `Stream(T)` start operator regardless of receiver type.) |
| `.text()` | `-> String` | The whole match |
| `.group(i)` | `Int -> Option(String)` | `0` is the whole match; `None` for a non-participating group |
| `.group_named(name)` | `String -> Option(String)` | For `(?<name>...)` groups |

### `Regex.scan(input, callback)` — compiler special form

Not a declared method — a special form the compiler recognizes on a `Regex` receiver. Matches `input`, then calls `callback` with the captured groups bound positionally to the lambda's own declared parameter types (`Int`/`Float`/`String`), returning `Option` of whatever `callback` returns:

```
match core.regex.compile("([0-9]+)-([0-9]+)")
    Ok(re: Regex) =>
        match re.scan("10-20", fn(a: Int, b: Int) => a + b)
            Some(sum: Int) => io.console.println("sum = " + (sum as String))   # 30
            None => io.console.println("no match")
    Err(e: RegexError) => ()
```

Raises `ScanMismatch` (not a normal "no match" — that's `None`) specifically when the pattern matches but a captured group the callback expects is either absent or doesn't parse as that parameter's declared type.

---

## 6. `core.math` — math functions

Constants, basic numeric helpers, and transcendental functions — all implemented as pure Leonardo numerical algorithms (Newton-Raphson for `sqrt`, range-reduced Taylor series for `exp`/`ln`/`sin`/`cos`), not libm bindings.

```
import core.math

Float: hyp = core.math.sqrt(3.0 * 3.0 + 4.0 * 4.0)          # 5.0
Float: area = core.math.pi() * r * r
Int: g = core.math.gcd(48, 18)                               # 6
```

### Constants

`PI` and `E` aren't directly importable as values (a cross-module `const` reference isn't resolvable today) — call them as functions instead:

| Function | Returns |
|---|---|
| `pi()` | `Float` — π |
| `e()` | `Float` — Euler's number |

### Basic

| Function | Signature |
|---|---|
| `abs_int(x)` / `abs_float(x)` | `Int -> Int` / `Float -> Float` |
| `min_int(a, b)` / `max_int(a, b)` | `(Int, Int) -> Int` |
| `min_float(a, b)` / `max_float(a, b)` | `(Float, Float) -> Float` |
| `sign_int(x)` / `sign_float(x)` | `-> Int` — `-1`, `0`, or `1` |
| `clamp_int(x, lo, hi)` / `clamp_float(x, lo, hi)` | clamps `x` into `[lo, hi]` |
| `floor(x)` / `ceil(x)` / `round(x)` / `trunc(x)` | `Float -> Float` — `round` is half-away-from-zero (`round(2.5) == 3.0`, `round(-2.5) == -3.0`) |

### Number theory

| Function | Signature | Notes |
|---|---|---|
| `gcd(a, b)` | `(Int, Int) -> Int` | Euclidean algorithm; handles negative inputs. |
| `lcm(a, b)` | `(Int, Int) -> Int` | `0` if either input is `0`. |
| `pow_int(base, exp)` | `(Int, Int) -> Int` | Exponentiation by squaring. `raise InvalidArgument` for `exp < 0`. |
| `factorial(n)` | `Int -> Int` | `raise InvalidArgument` for `n < 0`. |

### Transcendental

| Function | Signature | Domain errors |
|---|---|---|
| `sqrt(x)` | `Float -> Float` | `raise InvalidArgument` for `x < 0` |
| `exp(x)` | `Float -> Float` | none |
| `ln(x)` / `log2(x)` / `log10(x)` | `Float -> Float` | `raise InvalidArgument` for `x <= 0` |
| `pow(base, y)` | `(Float, Float) -> Float` | Integer-valued `y` (even negative, e.g. `pow(-2.0, 3.0) == -8.0`) goes through exact integer exponentiation; a genuinely fractional `y` requires `base > 0` (`raise InvalidArgument` otherwise), since it routes through `exp(y * ln(base))` |
| `sin(x)` / `cos(x)` / `tan(x)` | `Float -> Float` | none — accurate for any `x`, not just small angles (range-reduced internally) |

All domain errors are `raise InvalidArgument(...)` — a caller bug (see [§20](#20-error-handling-result-vs-exception)), not a `Result`. Wrap in `try`/`catch` if you need to recover from a value you can't validate up front:

```
try
    Float: r = core.math.sqrt(user_input)
    io.console.println("sqrt = " + (r as String))
catch InvalidArgument()
    io.console.println("input must be >= 0")
```

---

## 7. `core.datatype` — containers

Fourteen containers beyond the `Array(T)` builtin, covering the gaps `Array(T)` itself leaves: keyed lookup, maintained order, arbitrary-position insert/remove, both-ends queues, prefix-sum queries, bounded caches/buffers, priority ordering, set algebra, prefix search, probabilistic membership, and graphs.

Every one of them stores its data in a private field and exposes only methods — direct field access from outside the interface isn't possible (and isn't offered).

### `HashMap(K, V)`

Open-addressing hash map. Generic over both key and value type; you supply the key hasher at construction.

`index` is a fixed-size open-addressing table that must start pre-filled with `cap` sentinel `-1` entries (empty slot) — use the module's own `empty_index(cap)` helper rather than writing that loop yourself:

```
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

For `Int` keys, use `crypto.hashing.hash_int` instead in your own equivalent `new_int_..._map()` helper.

| Method | Signature | Notes |
|---|---|---|
| `len()` | `-> Int` | |
| `has(k)` | `K -> Bool` | |
| `get(k)` | `K -> Option(V)` | |
| `set(k, v)` | `(K, V) -> ()` | Insert or overwrite. Grows automatically at 3/4 load. |
| `remove(k)` | `K -> Bool` | Tombstone-based deletion: the key's index slot is marked removed and the dense `keys`/`vals` arrays are compacted (swap-with-last). Returns `false` if `k` was not present. |
| `key_list()` | `-> Array(K)` | Independent copy — safe to mutate. |
| `value_list()` | `-> Array(V)` | Independent copy. |

### `Vector(T)`

The container to reach for when you want dynamic-array behavior with the operations `Array(T)` itself doesn't offer: insert/remove at an arbitrary position, `pop`, `contains`, `reverse`.

```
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
| `push(v)` | `T -> ()` — append |
| `pop()` | `-> Option(T)` — remove and return the last element |
| `insert(i, v)` | `(Int, T) -> ()` — insert at position `i` |
| `remove_at(i)` | `Int -> T` — remove and return the element at `i` |
| `contains(v)` / `index_of(v)` | `T -> Bool` / `T -> Option(Int)` |
| `reverse()` | `-> ()` — in place |
| `clear()` | `-> ()` |
| `to_array()` | `-> Array(T)` — a read-only view of the backing array |

Every position-changing operation (`insert`, `remove_at`, `pop`, `reverse`) is O(n) — same cost `Array(T)` itself would pay, just packaged with the missing vocabulary.

### `SortedArray(T)`

Stays sorted as you insert. Trades O(n) insert/remove for O(log n) search over a dense, cache-friendly array — the opposite trade a balanced tree makes.

```
import core.datatype.SortedArray

SortedArray(Int): sa = SortedArray(fn(a: Int, b: Int) => a - b, [])
sa.insert(5)
sa.insert(1)
sa.insert(3)
# sa.to_array() == [1, 3, 5]

Bool: has3 = sa.contains(3)                # true
match sa.index_of(5)
    Some(i: Int) => io.console.println("5 is at index " + (i as String))
    None => ()

sa.remove(1)
```

The comparator follows the C `strcmp` convention: negative if `a < b`, zero if equal, positive if `a > b`. **Must be an inline lambda** — see [§1](#1-conventions).

| Method | Signature |
|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` |
| `get(i)` | `Int -> T` |
| `min()` / `max()` | `-> Option(T)` |
| `contains(v)` | `T -> Bool` |
| `index_of(v)` | `T -> Option(Int)` |
| `insert(v)` | `T -> ()` — O(log n) to find the slot, O(n) to shift |
| `remove(v)` | `T -> Bool` — `false` if `v` wasn't present |
| `clear()` | `-> ()` |
| `to_array()` | `-> Array(T)` |

For strings, sort by comparing bytes:

```
SortedArray(String): names = SortedArray(fn(a: String, b: String) => (a.byte_at(0) as Int) - (b.byte_at(0) as Int), [])
```

(A full lexicographic string comparator needs a byte-by-byte loop — this compares only the first byte as a minimal example. Note the parens around each `as Int` cast — without them, the parser reads the whole `a.byte_at(0) as Int - b.byte_at(0)` as a single cast target.)

### `ArrayList(T)`

An unrolled linked list: a sequence of bounded 32-element `Array(T)` chunks instead of one giant array. Insert/remove only ever shift elements within a single chunk, so a middle insert on a large sequence is much cheaper than `Vector(T)`'s O(n) shift — at the cost of O(chunks) instead of O(1) positional access.

Reach for this over `Vector(T)` when you're doing many inserts/removals in the middle of a large sequence and don't need fast random access.

```
import core.datatype.ArrayList

ArrayList(String): log = ArrayList([], 0)

Int: i = 0
loop
    match i >= 1000
        true => break
        false =>
            log.append("event " + (i as String))
            i = i + 1

log.insert_at(500, "urgent event")   # only shifts within one 32-element chunk
String: first = log.get(0)
Array(String): flat = log.to_array()
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `get(i)` / `set(i, v)` | `Int -> T` / `(Int, T) -> ()` | `raise IndexOutOfBounds` if `i` is out of range |
| `append(v)` | `T -> ()` | |
| `insert_at(i, v)` | `(Int, T) -> ()` | Splits the owning chunk if it would overflow 32 elements |
| `remove_at(i)` | `Int -> T` | |
| `to_array()` | `-> Array(T)` | Flattens all chunks into one array |
| `clear()` | `-> ()` | |

### `Stack(T)`

A thin, purpose-named LIFO wrapper — push/pop/peek.

```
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
| `peek()` | `-> Option(T)` — top element without removing it |
| `clear()` | `-> ()` |
| `to_array()` | `-> Array(T)` |

### `Deque(T)`

Double-ended queue — push/pop/peek at both the front and the back.

```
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
| `pop_back()` / `pop_front()` | `-> Option(T)` | `pop_front` is O(1); `pop_back` is O(n) — there's no "drop last" primitive to build it on, the one asymmetry between the two ends |
| `peek_back()` / `peek_front()` | `-> Option(T)` | |
| `clear()` | `-> ()` | |
| `to_array()` | `-> Array(T)` | |

### `BinaryIndex`

A Fenwick tree (Binary Indexed Tree): built from an existing `Array(Int)` in O(n), then O(log n) point updates and prefix/range sum queries. Concrete over `Int` — this is the tool for frequency tables, running totals, and order-statistics over counts, not a general container.

```
import core.datatype.BinaryIndex

BinaryIndex: bi = core.datatype.BinaryIndex.build([3, 1, 4, 1, 5, 9, 2, 6])

Int: total = bi.range_sum(0, bi.len() - 1)    # sum of the whole array: 31
Int: first_three = bi.prefix_sum(2)           # sum of indices [0, 2]: 8

bi.add(0, 7)         # value at index 0 becomes 3 + 7 = 10
bi.set(1, 100)       # value at index 1 becomes 100 (absolute, not a delta)
```

| Function / Method | Signature | Notes |
|---|---|---|
| `build(values)` | `Array(Int) -> BinaryIndex` | Top-level function, not a constructor — call as `core.datatype.BinaryIndex.build(...)`. O(n). |
| `.len()` | `-> Int` | |
| `.get(i)` | `Int -> Int` | Value at position `i` |
| `.add(i, delta)` | `(Int, Int) -> ()` | Adds `delta` to the element at `i` |
| `.set(i, value)` | `(Int, Int) -> ()` | Sets the element at `i` to an absolute value |
| `.prefix_sum(i)` | `Int -> Int` | Sum of `[0, i]` inclusive; `i = -1` gives `0` |
| `.range_sum(lo, hi)` | `(Int, Int) -> Int` | Sum of `[lo, hi]` inclusive |

### `LRUCache(K, V)`

A bounded cache: `get`/`put` are O(1) amortized (same hash-table layout as `HashMap`/`Set`); once `len()` reaches `capacity`, the next `put()` of a new key evicts the least-recently-used entry first. Reading a key via `get()` counts as a use and moves it to the most-recently-used end; `peek()` reads without affecting recency.

```
import core.datatype.LRUCache
import core.datatype.HashMap
import crypto.hashing

sync fn new_cache(capacity: Int) -> LRUCache(Int, String)
    return LRUCache(hasher: fn(k) => crypto.hashing.hash_int(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], live: [], order: [], count: 0, used: 0, cap: 16, capacity: capacity)

LRUCache(Int, String): c = new_cache(3)
c.put(1, "a")
c.put(2, "b")
c.put(3, "c")
c.get(1)          # touches 1 — now least-recently-used is 2
c.put(4, "d")     # cache full: evicts 2 (the LRU entry), not 1
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `contains(k)` | `K -> Bool` | |
| `get(k)` | `K -> Option(V)` | Counts as a use |
| `peek(k)` | `K -> Option(V)` | Doesn't affect recency |
| `put(k, v)` | `(K, V) -> ()` | Insert/overwrite; evicts the LRU entry first if at `capacity` |
| `remove(k)` | `K -> Bool` | |
| `keys_by_recency()` | `-> Array(K)` | Oldest first |
| `clear()` | `-> ()` | |

### `PriorityQueue(T)`

A binary heap. `cmp(a, b) < 0` means `a` comes out of the queue **before** `b` (a min-heap by convention — pass a comparator that flips the sign for a max-heap). `push`/`pop` are O(log n).

```
import core.datatype.PriorityQueue

PriorityQueue(Int): pq = PriorityQueue(cmp: fn(a, b) => a - b, items: [])
pq.push(5)
pq.push(1)
pq.push(3)
match pq.pop()
    Some(smallest: Int) => io.console.println("smallest = " + (smallest as String))   # 1
    None => ()

# Build from an existing array + one heapify() call — O(n), not n pushes' O(n log n):
PriorityQueue(Int): hp = PriorityQueue(cmp: fn(a, b) => a - b, items: [7, 3, 9, 1, 5, 2])
hp.heapify()
```

| Method | Signature | Notes |
|---|---|---|
| `len()` / `is_empty()` | `-> Int` / `-> Bool` | |
| `peek()` | `-> Option(T)` | Root element without removing it |
| `push(v)` | `T -> ()` | |
| `pop()` | `-> Option(T)` | |
| `heapify()` | `-> ()` | Establishes the heap invariant over `items` in O(n) |
| `to_array()` | `-> Array(T)` | Heap order, not sorted order |
| `clear()` | `-> ()` | |

### `RingBuffer(T)`

A bounded circular buffer: fixed `capacity`, O(1) push either way. While not yet full, `push()` just appends and returns `None`. Once full, `push()` overwrites the oldest live element in place and returns `Some(evicted)`. Complements the `Stream(T)` language primitive (§16) rather than replacing it — this is a plain synchronous "keep the last N of something" data structure (rolling metrics windows, recent-history logs) with no stream involved.

```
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
| `get(i)` | `Int -> T` | Logical index, `0` = oldest |
| `peek_oldest()` / `peek_newest()` | `-> Option(T)` | |
| `push(v)` | `T -> Option(T)` | `Some(evicted)` only once full |
| `to_array()` | `-> Array(T)` | Oldest to newest |
| `clear()` | `-> ()` | |

### `Set(T)`

A hash set — same dense-array + sparse open-addressing layout as `HashMap`, including the same tombstone-based `remove()`.

```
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
| `remove(x)` | `T -> Bool` | `false` if not present; tombstones the slot |
| `union(other)` / `intersection(other)` / `difference(other)` | `Array(T) -> Array(T)` | Set-algebra against a plain array, returned as a plain array |
| `to_array()` | `-> Array(T)` | |
| `clear()` | `-> ()` | |

### `Trie`

A prefix tree over `String`. Not generic — Leonardo has no char/rune type, only `String.byte_at(i)`, so this indexes UTF-8 bytes (correct for ASCII text).

```
import core.datatype.Trie

Trie: tr = Trie(child_bytes: [[]], child_next: [[]], is_end: [false], word_count: 0)
tr.insert("cat")
tr.insert("car")
tr.insert("card")

Bool: has = tr.contains("car")            # true
Bool: prefix = tr.starts_with("ca")       # true — matches cat/car/card
tr.remove("car")                          # unmarks end-of-word; "card" still present
```

| Method | Signature | Notes |
|---|---|---|
| `count()` | `-> Int` | Number of complete words stored |
| `is_empty()` | `-> Bool` | |
| `insert(word)` | `String -> Bool` | `false` if already present |
| `contains(word)` | `String -> Bool` | |
| `starts_with(prefix)` | `String -> Bool` | Any stored word has this prefix |
| `remove(word)` | `String -> Bool` | Unmarks end-of-word; does not compact now-unreachable nodes |
| `clear()` | `-> ()` | |

### `BloomFilter(T)`

A probabilistic set-membership filter: a fixed-size bit array plus `k` probe positions per element (derived from a single hash call via Kirsch/Mitzenmacher double hashing, not k independent hash calls). `might_contain()` can false-positive but never false-negatives. The classic guard in front of an expensive or remote lookup — check the filter first, skip the round-trip when it says "definitely not present."

```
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
Bool: probably_not = bf.might_contain(7)  # false, unless a rare collision
```

| Function / Method | Signature | Notes |
|---|---|---|
| `add(x)` | `T -> ()` | |
| `might_contain(x)` | `T -> Bool` | False positives possible, false negatives never |
| `load_factor()` | `-> Float` | Fraction of bits set — rises with false-positive risk |
| `clear()` | `-> ()` | |
| `recommended_bits(expected_items, false_positive_rate)` | `(Int, Float) -> Int` | Top-level function — call as `core.datatype.BloomFilter.recommended_bits(...)` |
| `recommended_hashes(expected_items, bits)` | `(Int, Int) -> Int` | |

### `Graph(V, E)`

Adjacency-list graph. Vertices are dense `Int` ids (`0..vertex_count()-1`); `V` is arbitrary data attached to each vertex, `E` is an arbitrary edge weight/label type. `directed` picks whether `add_edge()` also adds the reverse edge.

```
import core.datatype.Graph

Graph(String, Int): g = Graph(directed: false, vertex_data: [], adj_to: [], adj_weight: [])
Int: a = g.add_vertex("Alice")
Int: b = g.add_vertex("Bob")
Int: c = g.add_vertex("Carol")
g.add_edge(a, b, 1)
g.add_edge(b, c, 1)

Array(Int): order = g.bfs(a)             # [a, b, c]
Bool: connected = g.has_edge(a, b)       # true
```

| Method | Signature | Notes |
|---|---|---|
| `vertex_count()` | `-> Int` | |
| `add_vertex(data)` | `V -> Int` | Returns the new vertex's id |
| `vertex_data_of(v)` | `Int -> V` | |
| `degree(v)` | `Int -> Int` | |
| `neighbors(v)` | `Int -> Array(Int)` | |
| `add_edge(from, to, weight)` | `(Int, Int, E) -> ()` | Adds the reverse edge too unless `directed` |
| `has_edge(from, to)` | `(Int, Int) -> Bool` | |
| `edge_weight(from, to)` | `(Int, Int) -> Option(E)` | |
| `bfs(src)` | `Int -> Array(Int)` | Breadth-first visit order from `src` |
| `dfs(src)` | `Int -> Array(Int)` | Depth-first visit order from `src` |

### Which container do I want?

| I need to... | Use |
|---|---|
| Look values up by a key | `HashMap(K, V)` |
| A dynamic array with insert/remove anywhere, `pop`, `contains` | `Vector(T)` |
| Keep values in sorted order as I add them | `SortedArray(T)` |
| Many inserts/removes in the middle of a large sequence | `ArrayList(T)` |
| LIFO push/pop | `Stack(T)` |
| Push/pop at both ends (queue, sliding window) | `Deque(T)` |
| Fast running totals / range sums over a numeric array | `BinaryIndex` |
| A bounded cache that evicts the least-recently-used entry | `LRUCache(K, V)` |
| Always pop the smallest/largest element next | `PriorityQueue(T)` |
| Keep only the last N of something | `RingBuffer(T)` |
| Deduplicated membership + set algebra (union/intersection) | `Set(T)` |
| Prefix search over strings (autocomplete, dictionaries) | `Trie` |
| Cheap "definitely not present" checks before an expensive lookup | `BloomFilter(T)` |
| Model relationships/networks, run BFS/DFS | `Graph(V, E)` |

---

## 8. Serialization: `.serialize()` / `.patch()` / `.deserialize()`

Every `type` and `interface` gets three compiler-generated methods for free — no SDK import, no annotation, just declare the type:

```
type Point(x: Int, y: Int)

Point: p = Point(x: 3, y: 4)
Array(Byte): wire = p.serialize()
Point: back = Point.deserialize(wire)     # back == p

Point: p2 = Point(x: 0, y: 0)
p2.patch(wire)                            # overwrites p2's fields from wire, in place
```

| Method | Signature | Notes |
|---|---|---|
| `.serialize()` | `-> Array(Byte)` | Every scalar (`Int`/`Float`/`Bool`/`Byte`/`String`), `Array(T)`, nested `type`/`interface`, and `Option(T)` field is supported. |
| `TypeName.deserialize(bytes)` | `Array(Byte) -> TypeName` | Call on the type name itself, not an instance. |
| `.patch(bytes)` | `Array(Byte) -> ()` | Overwrites only the receiver's fields from `bytes` — doesn't reconstruct the object. |

This is what the cluster RPC layer (§19) uses to move every request/response type across the wire — you don't need to call it yourself for `global` variables or `remote_call`, but it's there directly whenever you need to persist or transmit your own types (writing to a file, sending over `net.tcp`, etc.).

---

## 9. `crypto.hashing` — hash functions

Covers two different jobs: fast non-cryptographic hashing for internal use (hash-table probing), and real cryptographic digests (SHA-256, SHA-1).

**Fast hashes** — FNV-1a string/int hashing and a splitmix64 integer finalizer. Two flavors of the same functions, chosen by modifier:

- **Key hashes** (`hash_str`, `hash_int`) are `sync` — nanosecond-scale primitives meant for hot paths like `HashMap`'s probe loop. Use these as the `hasher` argument when constructing a `HashMap`/`Set`/`LRUCache`/`BloomFilter`.
- **Digests** (`fnv1a64_str`, `fnv1a64_ints`) are plain (default/async) `fn` — for larger payloads where the value of letting the scheduler place the work elsewhere outweighs dispatch overhead.

```
import crypto.hashing

Int: h1 = crypto.hashing.hash_str("hello")     # sync, for hot paths / HashMap
Int: h2 = crypto.hashing.fnv1a64_str("hello")  # same algorithm, same result, distribution-eligible
```

| Function | Signature | Modifier |
|---|---|---|
| `hash_str(s)` | `String -> Int` | `sync` |
| `hash_int(x)` | `Int -> Int` | `sync` |
| `fnv1a64_str(s)` | `String -> Int` | default |
| `fnv1a64_ints(data)` | `Array(Int) -> Int` | default |

`hash_str`/`hash_int`/`fnv1a64_str`/`fnv1a64_ints` are **not cryptographic** — FNV-1a and splitmix64 are fast, well-distributed general-purpose hashes, not designed to resist deliberate collision attacks. For that, use the module's actual cryptographic digests below.

**Cryptographic digests** — full SHA-256 and SHA-1 implementations, written in pure Leonardo, over `Array(Byte)`:

| Function | Signature | Modifier |
|---|---|---|
| `sha256(data)` | `Array(Byte) -> Array(Byte)` | default — returns a 32-byte digest |
| `sha1(data)` | `Array(Byte) -> Array(Byte)` | default — returns a 20-byte digest |

```
import crypto.hashing
import crypto.encoding

Array(Byte): digest = crypto.hashing.sha256(core.bytes.from_string("hello"))
String: hex = crypto.encoding.to_hex(digest)
```

---

## 10. `crypto.encoding` — hex and base64

Binary-safe text encodings for exactly the gap `core.json`/`net.http` leave: both stop at `String`, so a JSON/HTTP payload carrying binary data (hashes, keys, file contents) needs a text-safe encoding first. All four functions are `sync` — pure arithmetic over `Array(Byte)`/`String`.

```
import crypto.encoding

String: hex = crypto.encoding.to_hex([222 as Byte, 173 as Byte, 190 as Byte, 239 as Byte])
# hex == "deadbeef"
Array(Byte): back = crypto.encoding.from_hex(hex)

String: b64 = crypto.encoding.to_base64(core.bytes.from_string("hello"))
Array(Byte): raw = crypto.encoding.from_base64(b64)
```

| Function | Signature | Notes |
|---|---|---|
| `to_hex(data)` | `Array(Byte) -> String` | Lowercase hex digits |
| `from_hex(s)` | `String -> Array(Byte)` | Ignores a trailing odd character |
| `to_base64(data)` | `Array(Byte) -> String` | Standard alphabet, `=` padding |
| `from_base64(s)` | `String -> Array(Byte)` | Assumes well-formed input (multiple of 4 chars, standard alphabet) — best-effort, not a validator |

### `crypto.sealed` — data sealed to a key pair

Anyone with the public key can seal; only the private key opens (ECIES on P-256 with AES-256-GCM). A node's secrets file is sealed this way (`leonardo-c secrets`, `docs/cli-reference.md`). A sealed text that was changed, or the wrong key, fails to open: never a wrong plaintext.

<!-- check-snippet: io.console core.bytes -->
```
import crypto.sealed

SealKey: k = crypto.sealed.new_key()
match crypto.sealed.seal(core.bytes.from_string("secret"), k.public_key)
    Ok(sealed: String) =>
        match crypto.sealed.open(sealed, k)
            Ok(plain: Array(Byte)) => io.console.println(core.bytes.to_string(plain))
            Err(e: SealedError) => io.console.println(e.message)
    Err(e: SealedError) => io.console.println(e.message)
```

| Function | Signature | Notes |
|---|---|---|
| `new_key()` | `() -> SealKey` | `SealKey` has `private_key` and `public_key`, from OS randomness |
| `seal(plain, recipient)` | `(Array(Byte), Array(Byte)) -> Result(String)` | `recipient` is a public key; the result is JSON text |
| `open(sealed, key)` | `(String, SealKey) -> Result(Array(Byte))` | |
| `key_to_text(k)` / `key_from_text(text)` | `SealKey -> String` / `String -> Result(SealKey)` | The key as text: keep it secret |
| `public_key_text(k)` / `public_key_from_text(text)` | `SealKey -> String` / `String -> Result(Array(Byte))` | The public half |

---

## 11. `core.binary` — fixed-width packing

Network-byte-order (big-endian) integer packing for binary wire formats — the fixed-width complement to `crypto.encoding`'s text-safe encodings.

```
import core.binary

Array(Byte): wire = core.binary.pack_u32(1234)
Int: back = core.binary.unpack_u32(wire, 0)     # 1234
```

| Function | Signature |
|---|---|
| `pack_u16(n)` / `pack_u32(n)` | `Int -> Array(Byte)` |
| `unpack_u16(bytes, offset)` / `unpack_u32(bytes, offset)` | `(Array(Byte), Int) -> Int` |

---

## 12. `core.compress` — zlib compression

A one-shot wrapper over zlib — no streaming, no dictionaries, default compression level. The one module in this SDK section backed by a real C library (the raw compression algorithm isn't something to reimplement in Leonardo), via `runtime.core.ffi.Zlib`.

```
import core.compress

Array(Byte): packed = core.compress.compress(core.bytes.from_string("some payload"))
Array(Byte): original = core.compress.decompress(packed)
```

| Function | Signature |
|---|---|
| `compress(data)` | `Array(Byte) -> Array(Byte)` |
| `decompress(data)` | `Array(Byte) -> Array(Byte)` |

This is what the cluster RPC layer (§19) uses to compress every response body over the wire.

---

## 13. `core.uuid` — UUIDs

RFC 4122 version 4 (random) UUIDs — 16 random bytes with the version/variant nibbles forced per spec, formatted as the standard 8-4-4-4-12 hex-with-dashes string. On-brand for a distributed-by-default language: nodes that need to mint identifiers without coordinating with each other (request IDs, idempotency tokens) need collision-free IDs generated purely locally.

```
import core.uuid

String: id = core.uuid.generate()             # e.g. "3fa85f64-5717-4562-b3fc-2c963f66afa6"
Array(Byte): raw = core.uuid.generate_bytes()  # the same 16 bytes, unformatted
Bool: ok = core.uuid.is_valid(id)              # true
```

| Function | Signature | Notes |
|---|---|---|
| `generate()` | `-> String` | |
| `generate_bytes()` | `-> Array(Byte)` | The raw 16 bytes — needed wherever a UUID is a binary wire field (e.g. the cluster protocol's caller/task IDs) rather than a display string |
| `nil()` | `-> String` | The all-zero UUID, conventionally a sentinel "no id" value |
| `is_valid(s)` | `String -> Bool` | Structural check (length, dash positions, hex digits) — doesn't verify version/variant nibbles, so it accepts UUIDs from other sources too |

---

## 14. `net.tcp` and `net.http` — networking

### `net.tcp`

Raw TCP sockets. Both the client and server sides are `Result`-returning — there's no exception-based connection API.

```
import net.tcp
import core.bytes

# Client
match net.tcp.connect("example.com", 80)
    Ok(conn: TcpConnection) =>
        conn.send_bytes(core.bytes.from_string("hello\n"))
        Array(Byte): reply = conn.recv_bytes(1024)
        conn.close()
    Err(e: NetError) =>
        io.console.println("connect failed: " + e.message)

# Server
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
| `connect_timeout(host, port, timeout_ms)` | `(String, Int, Int) -> Result(TcpConnection)` — `connect`, with `Err(NetError("timed out: ..."))` if no connection is established within `timeout_ms` (a host that never answers, instead of the OS's ~2 minute wait). A refused connection still fails at once with `"cannot connect ..."`. Resolving the name counts against it too. |
| `listen(port)` | `Int -> Result(TcpListener)` |
| `TcpListener.accept()` | `-> Result(TcpConnection)` |
| `TcpConnection.send_bytes(data)` | `Array(Byte) -> Int` — bytes sent |
| `TcpConnection.recv_bytes(n)` | `Int -> Array(Byte)` — up to `n` bytes; empty array on EOF |
| `.close()` | `-> Int` — on either `TcpConnection` or `TcpListener` |

Plain TCP only — no TLS, no chunked framing; TLS is `net.tls` (§15) one layer up, and HTTP framing is `net.http` below.

### `net.http`

An HTTP/1.1 client built on `net.tcp` and `net.tls`: `https://` URLs are dispatched over `net.tls.connect_client(...)` (system-trust-store TLS, not the CA-pinned mTLS `net.tls.connect` uses for cluster peers — see §15), with `https://` defaulting to port 443 the same way `http://` defaults to port 80. `Transfer-Encoding: chunked` responses are decoded automatically. Still no keep-alive — each request opens and closes its own connection.

<!-- check-snippet: io.console core.bytes -->
```
import net.http

match net.http.get("http://example.com/")
    Ok(resp: HttpResponse) =>
        io.console.println("status: " + (resp.status as String))
        io.console.println("body: " + core.bytes.to_string(resp.body))
    Err(e: HttpError) =>
        io.console.println("request failed: " + e.message)

# Bounded: Err(HttpError("timed out: ...")) if the whole response
# hasn't arrived 2 s after the request was sent.
Array(Byte): no_body = []
match net.http.request_with_timeout("GET", "http://example.com/", "", no_body, 2000)
    Ok(resp: HttpResponse) => ()
    Err(e: HttpError) => io.console.println(e.message)

match net.http.post("http://example.com/api", "{\"key\": \"value\"}")
    Ok(resp: HttpResponse) => ()
    Err(e: HttpError) => ()
```

| Function | Signature | Notes |
|---|---|---|
| `get(url)` | `String -> Result(HttpResponse)` | |
| `post(url, body)` | `(String, String) -> Result(HttpResponse)` | |
| `request(method, url, headers, body)` | `(String, String, String, Array(Byte)) -> Result(HttpResponse)` | `headers`: extra lines already formatted `"Key: Value\r\n"` each, or `""` for none. `body` is `Array(Byte)`, not `String` — use `core.bytes.from_string(s)` to send text. Use `request` for methods other than GET/POST, or to add headers. Waits as long as the server takes. |
| `request_with_timeout(method, url, headers, body, timeout_ms)` | `(String, String, String, Array(Byte), Int) -> Result(HttpResponse)` | `request`, with `Err(HttpError("timed out: ..."))` if the complete response hasn't arrived `timeout_ms` after the request was sent. The bound covers the whole response, not each read, so a server sending slowly can't stretch it. The same deadline covers connecting, so an unreachable host or an HTTPS handshake that never completes also ends in `"timed out: ..."`; a refused connection fails at once with `"cannot connect: ..."`. Resolving the name counts against it too. `timeout_ms <= 0` means no bound. |
| `request_with(method, url, headers, body, options)` | `(String, String, String, Array(Byte), HttpOptions) -> Result(HttpResponse)` | `request` with an `HttpOptions(connect_ms, timeout_ms, ca)`, below. |
| `open_stream(method, url, headers, body, timeout_ms)` | `(String, String, String, Array(Byte), Int) -> Result(HttpStream)` | Returns once the status line and headers are in (`timeout_ms` bounds that, connecting included); the body is then read a piece at a time. See below. |
| `open_stream_with(method, url, headers, body, options)` | `(String, String, String, Array(Byte), HttpOptions) -> Result(HttpStream)` | `open_stream` with an `HttpOptions`. |
| `find_header(resp, name)` | `(HttpResponse, String) -> Option(String)` | Case-insensitive header lookup. |

`HttpResponse` has three fields: `status: Int`, `headers: Array(HttpHeader)` (`HttpHeader(name: String, value: String)`), and `body: Array(Byte)` — binary-safe, so read text with `core.bytes.to_string(resp.body)`. `Err(HttpError("unsupported or missing scheme..."))` for anything not starting with `http://` or `https://`.

**`HttpOptions(connect_ms: Int, timeout_ms: Int, ca: String)`**: `timeout_ms` bounds the whole request, as in `request_with_timeout` (for a stream: until its headers). `connect_ms` bounds connecting alone, the name's lookup and the TLS handshake included: `Err(HttpError("cannot connect: ..."))` when it passes; `timeout_ms` wins when it would pass first (`"timed out: ..."`). Use it for a server that may work a long time before it answers, whose machine being gone should show in seconds. `<= 0` is no bound, for either. `ca` is the file (PEM) of the only CA to trust for `https://`, for a server whose certificate a private CA signed; `""` is the system's trust store, and a `ca` on an `http://` URL is an error. The certificate must still name the host.

<!-- check-snippet: io.console -->
```
import net.http

Array(Byte): none = []
match net.http.request_with("GET", "https://gpu-1.internal:8443/health", "", none, HttpOptions(5000, 120000, "/etc/ssl/our-ca.pem"))
    Ok(resp: HttpResponse) => io.console.println("status: " + (resp.status as String))
    Err(e: HttpError) => io.console.println(e.message)
```

**Streaming a response.** For a body produced as it is sent (a model's tokens, server-sent events), `open_stream` reads it as it arrives, `Transfer-Encoding: chunked` decoded on the fly:

<!-- check-snippet: io.console -->
```
import net.http

Array(Byte): no_body = []
match net.http.open_stream("GET", "http://example.com/events", "Accept: text/event-stream\r\n", no_body, 10000)
    Ok(s: HttpStream) =>
        loop
            match s.read_event(60000)
                Ok(next: Option(SseEvent)) =>
                    match next
                        Some(ev: SseEvent) => io.console.println(ev.data)
                        None => break
                Err(e: HttpError) =>
                    io.console.println(e.message)
                    break
        s.close()
    Err(e: HttpError) => io.console.println("request failed: " + e.message)
```

| `HttpStream` method | Returns | Notes |
|---|---|---|
| `status()`, `headers()`, `header(name)` | `Int`, `Array(HttpHeader)`, `Option(String)` | Any status opens a stream: read a 4xx/5xx body the same way |
| `read_line(timeout_ms)` | `Result(Option(String))` | The next line; `None` at the end |
| `read_event(timeout_ms)` | `Result(Option(SseEvent))` | The next server-sent event (`event`, `data`, `id`); `None` at the end |
| `read_some(timeout_ms)` | `Result(Option(Array(Byte)))` | Whatever bytes have arrived, at least one; `None` at the end |
| `read_rest(timeout_ms)` | `Result(Array(Byte))` | The rest of the body; `timeout_ms` bounds the whole call |
| `close()` | `()` | Drops the connection, at the end or before it |

Each read takes its own `timeout_ms` (`<= 0`: none), so a stream may stay quiet between pieces; a read that times out leaves the stream usable. A body cut short is an `Err`.

---

## 15. `net.tls` — mutual-TLS sockets

TLS over `net.tcp`, backed by OpenSSL (`runtime.core.ffi.Tls`) — the transport the entire cluster layer (§19) runs on. Client and server both present and verify a certificate (mutual TLS, not just server-side like a browser's HTTPS): every peer in a Leonardo cluster authenticates with a cert signed by a CA every other node also trusts.

```
import net.tls
import core.bytes

match net.tls.connect("node2.example.com", 9443, "ca.pem", "client.pem", "client.key")
    Ok(conn: TlsConnection) =>
        conn.send_bytes(core.bytes.from_string("hello\n"))
        Array(Byte): reply = conn.recv_bytes(1024)
        io.console.println("peer: " + conn.peer_subject())   # e.g. "/O=leonardo-cluster/CN=node2"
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
| `connect_client(host, port)` | `(String, Int) -> Result(TlsConnection)` | Server-only TLS against the system trust store (what `net.http` uses for `https://`). |
| `connect_client_timeout(host, port, timeout_ms)` | `(String, Int, Int) -> Result(TlsConnection)` | `connect_client`, with `Err(NetError("timed out: ..."))` if connecting (the name's lookup included) and the handshake together take longer than `timeout_ms`. |
| `connect_client_ca(host, port, ca_path, timeout_ms)` | `(String, Int, String, Int) -> Result(TlsConnection)` | `connect_client_timeout`, trusting only the CA in the file `ca_path` (PEM); the certificate must still name the host. `timeout_ms <= 0`: no bound. |
| `TlsListener.accept()` | `-> Result(TlsConnection)` | |
| `TlsConnection.send_bytes(data)` / `.recv_bytes(n)` | same shape as `net.tcp` | |
| `TlsConnection.peer_subject()` | `-> String` | The verified peer certificate's subject DN — cluster membership checks are built on top of this |
| `.close()` | `-> Int` | |

Reuses `net.tcp`'s `NetError` rather than a duplicate type — a failed TLS connect/listen/accept is still just "couldn't establish a connection" from the caller's point of view. Generating test/throwaway certs: `runtime/gen_test_certs.sh <output-dir>` produces a CA plus signed server/client leaf certs.

---

## 16. `Stream(T)` — async data flow

Leonardo's built-in async data-flow construct — declared with the `stream` keyword, not an SDK import. A stream has its own backing buffer (`runtime/memory_stream.c`, LIFO when full: slow consumers lose old data rather than blocking the producer) and its own subscriber cursors, so multiple readers can each consume at their own pace.

```
module app

stream ticker(Int)
    push 1
    push 2
    push 3
    close

public fn run() -> Int
    Any: cur = ticker.subscribe()   # subscribe BEFORE start — nothing pushed is missed
    start stream ticker

    loop
        match cur.read()
            Some(v: Int) => io.console.println("tick: " + (v as String))
            None => break            # stream closed
    return 0
```

`.read()` **blocks** (via a condition variable, not polling) until either new data arrives or the stream closes — no sleep/poll loop needed to synchronize a consumer with the producer. Subscribing before `start`/`.start` guarantees the cursor sees every push from the very first one.

| Construct | Shape | Notes |
|---|---|---|
| `stream name(T) ... ` | declaration | Module-level or inline inside a function. Body calls `push value` to emit and `close` to end the stream (both are statements, not calls on `name`). |
| `start stream name` (module-level) / `name.start` (inline) | statement / postfix | Spawns the stream's producer thread. |
| `pause stream name` / `name.pause` (inside the stream's own body) | statement | Stops the producer; a `push` after a self-`pause` is silently discarded. |
| `name.subscribe()` | `-> Any` | Registers a new reader, returns its cursor (typed `Any` — bind it and call `.read()` on it, don't introspect it further). Multiple independent cursors on the same stream each see every push. |
| `cursor.read()` | `-> Option(T)` | Blocks until the next push or the stream closing; `None` means closed, not "nothing yet." |

This is a language primitive, not an SDK module — for the equivalent plain synchronous "keep the last N values" behavior without any stream/thread involved, see `core.datatype.RingBuffer(T)` (§7).

---

## 17. `os.*` — filesystem, process, shell, time, random

### `os.fs`

```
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

### `os.process`

| Function | Signature |
|---|---|
| `pid()` | `-> Int` |
| `env(name)` | `String -> Option(String)` |
| `exit(code)` | `Int -> ()` |

### `os.shell`

```
import os.shell

match os.shell.run("ls -la")
    Some(r: ShellResult) =>
        io.console.println(r.output)
        io.console.println("exit code: " + (r.exit_code as String))
    None =>
        io.console.println("failed to launch")
```

`run(cmd) -> Option(ShellResult)`, `ShellResult` has fields `output: String` and `exit_code: Int`.

### `os.time`

| Function | Signature |
|---|---|
| `now_millis()` | `-> Int` — wall-clock Unix epoch milliseconds |
| `monotonic_millis()` | `-> Int` — for measuring elapsed time, unaffected by clock adjustments |
| `sleep_millis(ms)` | `Int -> ()` |

### `os.random`

| Function | Signature |
|---|---|
| `seed(s)` | `Int -> ()` |
| `int()` | `-> Int` |
| `range(min, max)` | `(Int, Int) -> Int` |
| `float()` | `-> Float` |

---

## 18. `io.console` — console I/O

```
import io.console

io.console.println("hello")
io.console.eprintln("warning: something")

match io.console.read_line()
    Some(line: String) => io.console.println("you said: " + line)
    None => io.console.println("EOF")
```

| Function | Signature |
|---|---|
| `print(s)` / `println(s)` | `String -> ()` — stdout, with/without trailing newline |
| `eprint(s)` / `eprintln(s)` | `String -> ()` — stderr |
| `read_line()` | `-> Option(String)` — `None` on EOF |

**A gotcha specific to long-running cluster nodes:** stdout is fully buffered when it isn't a TTY and is never flushed for a process that doesn't exit normally (a node killed by `SIGTERM`/`SIGKILL`, or one waiting on `leonardo-c cluster shutdown`). Use `eprintln` (stderr, unbuffered) rather than `println` for any log/status line in a cluster node that needs to actually appear before the process ends.

---

## 19. Distributed Leonardo — clusters, `global` variables, remote execution

This is the headline of release `0.1.dist`: Leonardo programs run unmodified on a single node **or** across a peer-to-peer cluster of nodes, with no developer-written networking code. Turning distribution on is a runtime flag, not a code change — the same compiled program becomes a cluster node.

**The short version, if you read nothing else in this section:** declare a variable `global` instead of a plain module-level `static`, run your program on 2+ machines with `--cluster=enabled` and a handful of TLS/networking flags, and that variable is now shared, consistent state across every node in the cluster — reads and writes route automatically to whichever node owns that key. Run it on one machine with no cluster flags at all, and it behaves exactly like `static` — zero code changes either way.

### 19.1 `global` variables

A `global` variable is declared exactly like `static`, at module level, with a compile-time literal initializer:

```
module app

global Int: counter = 0
global String: greeting = "hello"

public fn run() -> Int
    counter = counter + 1              # read-modify-write, transparently routed
    greeting = greeting + ", world"
    return counter
```

No import, no driver setup, no explicit RPC calls — a plain read or assignment on a `global` variable is enough. Under the hood, every read/write is packed and dispatched through the active **driver** (the default one, `driver.globalmemory`, ships with the compiler); see `docs/driver-model.md` for the full mechanism if you're curious, but you don't need it to use the feature.

**Routing: memcached-style rendezvous hashing.** For key `K`, every node scores itself and every peer it currently knows about with a hash of `K + node_id`; the highest-scoring node owns `K` for that read/write. This is computed independently by each node from its own peer list — no coordinator, no broadcast.

**Single-node behavior falls out for free.** With no peers, the candidate set is just the node itself, so every key trivially resolves to "self" — same latency and failure characteristics as `static`, zero network path. You can write and test `global`-variable code entirely on your laptop before ever running a real cluster.

**What happens when a node leaves.** This is a cache, not a source of truth: a departed node's data is simply gone — there's no replication, no migration. Membership itself, though, converges cleanly: a graceful `leonardo-c cluster shutdown` notifies every peer immediately, and a crash/network partition is detected and evicted from the remaining nodes' peer lists within one gossip round, so routing decisions don't keep aiming at a dead node forever. A read for a key whose owner just departed re-routes to the new owner and raises a normal `GlobalVarError` ("no value") if that node never had it — a clean, well-defined error, never a hang.

**Errors.** A failed read/write raises `GlobalVarError`, catchable with a message field:

```
try
    Int: v = some_global_that_might_not_be_set
catch GlobalVarError(message: String)
    io.console.println("global var access failed: " + message)
```

This can happen if the owning node is genuinely unreachable, or (for a key nobody has ever written) after ownership moves to a node that never received it — see the peer-departure note above.

### 19.2 Running a cluster

Compile and run your program exactly as usual, adding `--cluster=enabled` plus mTLS credentials and a handful of networking flags — no code in your program has to know it's running in a cluster:

```
# generate throwaway test certs (real deployments use a real CA)
./runtime/gen_test_certs.sh /tmp/mycerts

# node A — the seed, no --gossip-node needed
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
| `--cluster=enabled` | Turns cluster mode on at all. Every flag below is ignored/defaulted without this. |
| `--ca=` / `--cert=` / `--key=` | mTLS credentials — every node presents `--cert`/`--key` and trusts peers signed by `--ca`. |
| `--rpc-port=` | Port this node's cluster RPC listener binds. |
| `--node-id=` | This node's identifier — must be unique in the cluster. |
| `--cluster-id=` | Logical cluster name (default: `"default"`) — nodes with different values refuse to join each other. |
| `--gossip-node=host:port` | Join an existing node (the seed) at startup. Omit on the very first node. |
| `--gossip-node2=host:port` | Optional second seed — join it too, so a small (3+ node) cluster reaches full mesh with a bounded number of direct joins instead of relying on peer-list propagation, which the gossip protocol doesn't do transitively. |
| `--gossip-interval-ms=` | How often the background gossip ticker refreshes peer telemetry (default 3000). |
| `--obs-port=` | Optional read-only HTTP observability endpoint (§19.4) — omitted means no extra port opened. |
| `--global-driver=<path.zip>` | Use a different `global`-variable driver than the shipped default. **Every node in a cluster must run the byte-identical driver build** — a mismatch is rejected at join time with a clear error, not silently tolerated. |

Every node in the cluster runs the same compiled program — there's no separate "coordinator" build.

### 19.3 Admin CLI

`leonardo-c cluster <list|shutdown|inspect>` talks to a running node over the same mTLS channel as any other cluster traffic:

```
leonardo-c cluster list    --node=127.0.0.1:9000 --ca=ca.pem --cert=client.pem --key=client.key
leonardo-c cluster inspect --node=127.0.0.1:9000 --ca=ca.pem --cert=client.pem --key=client.key
leonardo-c cluster shutdown self --node=127.0.0.1:9000 --ca=ca.pem --cert=client.pem --key=client.key
leonardo-c cluster shutdown all  --node=127.0.0.1:9000 --ca=ca.pem --cert=client.pem --key=client.key
```

`list` shows every peer the target node currently knows about. `inspect` prints peer/token/task counts. `shutdown self` stops just the targeted node; `shutdown all` fans out and stops every peer it knows about too.

### 19.4 Observability

With `--obs-port=` set, a node serves a small **read-only, plain-HTTP** (not mTLS — it's diagnostic, not part of the trust boundary) endpoint:

| Path | Returns |
|---|---|
| `/metrics` | JSON: `peer_count`, `token_count`, `task_count` |
| `/peers` | JSON array of known peers (`node_id`, `host`, `port`, `rtt_ms`, `capacity`, `last_seen_ms`) |
| `/tasks` | JSON array of in-flight remote tasks this node is tracking |

### 19.5 Inspecting cluster state from your own code

If your own program wants to make a decision based on cluster membership (rather than just relying on `global` variables' automatic routing), `cluster.state` exposes a small read-only surface:

```
import cluster.state

Int: n = cluster.state.peer_count()
Array(PeerInfo): peers = cluster.state.list_peers()
match cluster.state.get_peer("node-b")
    Some(p: PeerInfo) => io.console.println(p.node_id + " at " + p.host + ":" + (p.port as String))
    None => ()
```

| Function | Signature | Notes |
|---|---|---|
| `peer_count()` | `-> Int` | |
| `peer_exists(node_id)` | `String -> Bool` | |
| `get_peer(node_id)` | `String -> Option(PeerInfo)` | |
| `list_peers()` | `-> Array(PeerInfo)` | `PeerInfo` fields: `node_id`, `host`, `port`, `rtt_ms`, `capacity`, `last_seen_ms` |

This works with or without `global` variables — it's the same peer ledger the routing/gossip machinery itself reads.

### 19.6 Explicit remote execution (advanced)

For most programs, `global` variables (§19.1) are the whole story — you get cross-node shared state without ever naming a target node. If you need to explicitly run a specific function on a specific peer instead, `cluster.scheduler.remote_call` marshals arguments and the return value for you (no hand-written packing):

```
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

`remote_call(peer, token_id, task_id, fn_ref, timeout_ms, args...)` compiles a wire thunk for the referenced function, dispatches the call, and returns `Result` of the function's own real return type — not a raw byte payload. This is lower-level plumbing than `global` variables (you need a `Peer` and a capacity token from `cluster.rpc.request_slot` first) — see `docs/distributed-scheduler-architecture.md` §17 for the full mechanism.

---

## 20. Error handling: `Result` vs `exception`

The SDK follows the language's own rule consistently: **`Result`/`Option` for anything a caller could reasonably want to handle; `exception` for a bug in the calling code.**

| This SDK situation | Mechanism | Example |
|---|---|---|
| File doesn't exist | `Result` | `os.fs.open_read` |
| Host unreachable | `Result` | `net.tcp.connect` / `net.tls.connect` |
| Malformed JSON | `Result` | `core.json.parse` |
| Malformed regex pattern | `Result` | `core.regex.compile` |
| Key not found in a map | `Option` | `HashMap.get` |
| Owning node unreachable for a `global` variable | `exception` | `GlobalVarError` (§19.1) |
| `sqrt` of a negative number | `exception` | `core.math.sqrt` |
| Index out of range | `exception` | `ArrayList.get` |
| Negative `factorial`/`pow_int` exponent | `exception` | `core.math` |
| Regex pattern/callback shape mismatch in `.scan()` | `exception` | `ScanMismatch` (§5) |

Handle a `Result`/`Option` with `match`, the way every example above does. Handle an `exception` with `try`/`catch` only when you genuinely can't validate the input ahead of time — the normal expectation is that you don't call `core.math.sqrt` with a value you haven't already checked is non-negative:

```
try
    Int: n = core.math.factorial(count)
    io.console.println((n as String))
catch InvalidArgument()
    io.console.println("count must be >= 0")
```

An unhandled `exception` aborts the task — it does not propagate across a node boundary the way `Result` does, since there's no stack to unwind on another machine. If an error is something a remote caller should be able to react to, it has to be a `Result`, never an `exception`. This is exactly why a `global` variable's driver-level failures surface as `GlobalVarError` (an `exception`, since the failure is local to this node's attempt to reach the owner) while `remote_call`/`cluster.rpc` operations return `Result` (since a caller across the wire needs to be able to inspect and react to the failure).
