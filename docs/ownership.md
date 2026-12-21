# Leonardo — The Ownership Model

**Audience:** application developers writing Leonardo programs.
**Not this doc:** the C allocator internals (see `docs/memory.md`), the
compiler's code-generation details (see `docs/sdk-runtime.md`), or the
distributed scheduler design (see `docs/distributed-scheduler-architecture.md`).

This model is called **Bottega** (hierarchical frame ownership; the name
and the mechanism are in `docs/memory.md`).

Bottega is **deterministic** and **autonomous**. Deterministic: memory is
freed when its owner ends, at a point you can read from the source.
Autonomous: you write no memory code, in any module or between modules: a
value you pass to another module, receive from the SDK, or send to another
node needs no `free`, no `dispose`, no annotation on either side. (Files
and sockets are still closed through their API: those are resources, not
memory.)

Leonardo has no garbage collector, and reference counting is not how it
manages memory. Memory is managed **deterministically**: every heap value
is owned by exactly one scope, and is freed exactly once, at a point you
can predict by reading the source. A reference count appears only inside
that ownership, where one owner legitimately holds the same value twice:
two fields of the same interface instance (`self.a = self.b`, §6), and the
runtime's own handles (an array shared within one owner, a `Promise`).
The count never decides when an owner's memory goes: it goes when the
owner does. You never call `free`, and you never annotate lifetimes — the
compiler derives ownership from the shape of your code.

This is not just a memory-management choice. Leonardo is a distributed
language: the scheduler may run a function on another core or another node,
and a value that crosses that boundary is *serialised and copied* — there is
no shared heap between nodes for a garbage collector to trace. Deterministic,
locally-reasoned lifetimes are what make "can this value be shipped to
another node?" a question the compiler can answer by looking at one function
at a time. The model also deliberately rewards the style Leonardo wants you
to write anyway: **small, short functions**, each of which cleans up
everything it created the moment it returns.

---

## Table of Contents

1. [The one-page summary](#1-the-one-page-summary)
2. [Scopes own what they create](#2-scopes-own-what-they-create)
3. [Assignment is an alias, never a copy](#3-assignment-is-an-alias-never-a-copy)
4. [`return` transfers ownership](#4-return-transfers-ownership)
5. [Constructor arguments: move or clone](#5-constructor-arguments-move-or-clone)
6. [Objects own their fields](#6-objects-own-their-fields)
7. [`Option`/`Result` values own their payload](#7-optionresult-values-own-their-payload)
8. [`match` and ownership](#8-match-and-ownership)
9. [Function calls: reference locally, copy remotely](#9-function-calls-reference-locally-copy-remotely)
10. [What the compiler optimises for you](#10-what-the-compiler-optimises-for-you)
11. [Practical guidance](#11-practical-guidance)
12. [Current restrictions](#12-current-restrictions)
13. [Definition-of-done for new ownership-sensitive code](#13-definition-of-done-for-new-ownership-sensitive-code)
14. [`Promise(T)`: results that arrive on a delay](#14-promiset-results-that-arrive-on-a-delay)
15. [`do` blocks: captured variables and the closed-variant box](#15-do-blocks-captured-variables-and-the-closed-variant-box)
16. [`==`: comparing borrows](#16--comparing-borrows)

---

## 1. The one-page summary

| You write | What happens |
|---|---|
| `String: s = build()` | the value returned by `build()` is now owned by the current function; freed when it returns |
| `a = b` (heap types) | `a` aliases `b`'s value — no copy, no transfer; the object is still freed exactly once, at scope exit |
| `return x` | ownership moves to the caller — zero-copy on the same node, serialised copy across nodes; a value someone else still owns (a field, a parameter, an element) comes back as the caller's own copy |
| `User(name: n)` where `n` is a variable | the new object receives its **own deep copy** of `n`; your variable is untouched |
| `User(name: make_name())` | the fresh call result is **moved** into the object — no copy |
| `self.a = self.b` | safe aliasing inside one instance; both fields usable, value freed once |
| `match some_call()` | the temporary is consumed by the match |
| `match my_var` | non-consuming: `my_var` remains valid after the match |
| `a == b`, a `== expr` match arm | both sides only read, never consumed; nothing is copied (§16) |
| function returns | *everything* the function allocated and still owns is freed — no leaks, no lingering temporaries |

Scalars (`Int`, `Float`, `Decimal`, `Bool`, `Byte`) are plain values — copied
on every assignment, no ownership involved. Everything below concerns heap
values: `String`, `Array(T)`, `type` and `interface` instances, `Option(T)`,
`Result(T,E)`, and the SDK containers built from them.

---

## 2. Scopes own what they create

Every function, lambda, stream body, and indented `sync` block pushes a
**frame** on entry. Every heap value allocated while that frame is active is
registered to it. When the scope exits, the frame frees everything it still
owns — in one pass, deterministically, with the right destructor for each
type (an `Array(Array(Int))` frees its nested arrays; an `interface`
instance frees its fields; and so on).

```
fn summarise(input: String) -> Int
    Array(String): parts = core.strings.split(input, ",")   # owned by this frame
    String: upper = core.strings.to_upper(input)            # owned by this frame
    return parts.len()
    # ← frame exit: `parts` and `upper` freed here, exactly once, always
```

There is no "later". No collector pause, no finaliser queue. A value's
lifetime *is* its owning scope's lifetime, unless one of the explicit
transfer points below moves it.

Two consequences worth internalising:

- **A short function is a tight memory bound.** Everything it builds dies at
  `return`. This is the model's designed pressure toward small functions: the
  longer a function runs, the longer its temporaries live.
- **You cannot leak by forgetting.** Forgetting to "clean up" is not a
  concept — the frame does it. The whole compiler test suite runs under
  valgrind with zero errors and zero definite leaks; that guarantee is the
  release bar for the code generator itself.

The frame box exists for values whose death the compiler *cannot* pin down
statically — a user-declared variable might be read anywhere between here
and scope exit, so "free at scope exit" is the safe default. It is not the
only lifetime the compiler knows: a value the code generator can already
*prove* is dead at a specific point — a compiler-synthesized intermediate
with no user-visible name, consumed by the very next operation and never
referenced again — is freed right there instead of being registered into
the frame box at all. Two concrete cases: a nested String `+`/numeric-cast
intermediate (`"a" + (i as String) + "b"` — each inner result is released
immediately after the outer `+` consumes it, not held until the enclosing
function returns), and a `match` binding on an `Option`/`Result` payload
that the arm's body never references (§8). Skipping the frame box for these
is what keeps a tight loop built from either shape at O(1) frame-list
growth per iteration instead of accumulating one dead entry per iteration
until scope exit — see `docs/status.md`, "Root cause found and fixed: two
distinct O(n²) frame-teardown bugs", for the concrete bug this fixed. A
genuinely user-declared variable, or a real expression result the arm
actually uses, is never affected — it keeps the frame-box lifetime
documented throughout this file.

---

## 3. Assignment is an alias, never a copy

For heap types, plain assignment copies the *pointer*, not the value, and
does **not** move ownership:

```
fn demo() -> Int
    Inner: a = Inner(1)     # frame owns Inner(1)
    Inner: b = Inner(2)     # frame owns Inner(2)
    a = b                   # a now aliases Inner(2); Inner(1) is dead and reclaimed
    a = b                   # still fine — aliasing is idempotent
    return b.n              # b is valid; a is valid; same object
    # ← frame exit: Inner(2) freed once. No double free, no leak.
```

The rules, precisely:

1. **No ownership change.** After `a = b`, the object is still owned by the
   frame that created it. `a` and `b` are two names for one value.
2. **Freed exactly once.** However many names point at an object, the frame
   frees it a single time at scope exit.
3. **The old value of the left-hand side is reclaimed early when it's safe.**
   If `a` was the *sole* owner of its previous value (it held a freshly
   constructed or freshly returned object), reassigning `a` frees that old
   value immediately — this is what keeps a loop that builds a fresh
   `String`/`Array` per iteration at O(1) memory instead of accumulating
   every iteration's garbage until return. If the old value might be aliased
   by another name, the compiler skips the early free and lets the frame
   reclaim it at scope exit. Either way: exactly one free, ever.

You never need to know which of these cases you're in — both are correct.
The distinction only affects *when* memory is reclaimed (immediately vs. at
scope exit), never *whether*.

---

## 4. `return` transfers ownership

`return x` is the fundamental ownership-transfer point:

```
fn make_name() -> String
    String: s = "leo" + "nardo"
    return s          # ownership of s moves to the caller
    # frame exit frees everything EXCEPT s

fn caller()
    String: n = make_name()   # caller's frame now owns the string
    return ()
    # ← n freed here
```

On the same node this is **zero-copy**: the pointer is handed across the
call boundary and re-registered in the caller's frame (the runtime's
escape/adopt pair). When the scheduler has placed the callee on a *different
node*, the returned value is serialised, shipped, and rebuilt in the
caller's memory — a copy, by physical necessity. Your code is identical in
both cases; only the cost differs. This symmetry — "a return is a copy in
the worst case" — is why the rest of the model is allowed to prefer copies
at object boundaries (§5): code that is correct under copy semantics is
correct everywhere the scheduler may place it.

**Returning a borrowed value hands back a copy.** The pointer handoff above
works only for a value this frame owns. Some values are borrowed from
something else that owns them: a `match` binding on a named value (§8), or
an array element. An array element is `arr.get(i)` or `arr[i]` (§5), or a
local bound to one. For these, `return` gives the caller its own deep copy.
This applies directly, through a cast, as one of a `when`'s values, or as
an `otherwise` fallback:

```
fn first(doc: JsonValue) -> String
    return fields_of(doc).get(0)   # the caller gets a copy: the
                                   # temporary array dies with this frame
```

**A returned parameter is a copy too.** A function returning one of its
own parameters (`return m`, `_ => m` in a `when`, or `m` as an
`otherwise` fallback) gives the caller a copy. The same goes for an
expression lambda `fn(m) => m`. The argument may itself be borrowed:
`f(all.get(i))` passes an element `all` owns. Handing it back uncopied
gave the caller an alias it treated as a new value. An `Array` parameter
is the exception: it still comes back as the same array, by the aliasing
contract of §7.

**A returned field is a copy too.** A method returning one of its
instance's fields (`return sid`, `return tag`, `return names`) gives the
caller a copy: the instance keeps its field, the caller owns what it got,
and nothing the instance does later (a method that reassigns the field)
can reach the caller's value. This holds for a `String`, a record, an
`Array` and an `Option`; a `Cursor`, a `Stream` and a `*T` are handles to
shared runtime state and come back as the same handle. Until 0.6 a
returned field was lent, not copied, and `String: before = h.id()`
followed by `h.regenerate()` (which does `sid = fresh`) left `before`
pointing at freed memory (`tests/repro_returned_field_reassigned.leo`).
Changing the instance through a returned field was never valid anyway:
when the scheduler runs the method on another node, the field arrives as
a copy.

An inline `stream s(T)` handle is not owned by its frame: the
producer may outlive the frame. Since 0.7.5 a handle that provably stays in
its scope (only `start`ed once outside a `loop`, `subscribe`d and paused)
is freed by the runtime after the last of: the frame's teardown, the
producer's exit, the last cursor's release (`docs/memory.md`, "When an
inline stream is freed"). A handle that is returned, passed, stored,
rebound or captured keeps the stream alive for the process. A `Cursor` is
always freed with `leo_cursor_release`, never a bare `free`: the stream
tracks its live cursors.

**Moving a record from one array into another copies it.** `filter`
keeps source elements. `map` with a body that names existing storage
(`fn(m) => m`, a field, an element) yields one. The runtime's append
copies a foreign `String` or `Array` itself, but for a record or an
`Option`/`Result` box it has no clone and would only alias it, so the
compiler copies those before appending.

`fold` follows the same rule. When the accumulator has the element type,
the reducer can return an element (`fn(acc, o) => o`). So `fold` hands
back its own copy of the final value, whether the array is a local or a
temporary such as `keys.map(...).fold(...)`.

Before this rule, the escape found the element in no frame and left it in
the array. The array was freed with the frame, and the caller read freed
memory. See `docs/status.md`, "an array element returned from a function
came back as freed memory".

---

## 5. Constructor arguments: move or clone

When you construct a `type` or `interface` value, the new object must end up
**owning** every one of its heap-typed fields — a self-contained tree, with
no field secretly aliasing some caller variable. (This is also the
precondition for the object ever being serialisable to another node: a value
that borrows someone else's memory is not a value.)

The compiler picks between two strategies per argument:

**Move (zero-copy)** — when the argument is provably the object's alone:

```
Outer: o = Outer(Inner(42))        # nested fresh constructor → moved in
Outer: o = Outer(make_inner(42))   # fresh call result, no way it's aliased → moved in
```

**Deep clone** — when the argument is a named variable (or anything else
that might still be referenced):

```
Inner: x = make_inner(42)
Outer: o1 = Outer(x)     # o1 gets its OWN deep copy of x
Outer: o2 = Outer(x)     # so does o2 — three independent objects now exist
x.touch()                # x is still yours, untouched, valid
```

The clone is recursive: `String` fields, `Array(T)` fields (element by
element where needed), nested `type`/`interface` fields, and `Option(T)`
fields are all independently copied. After construction, mutating `x` never
affects `o1` or `o2`, and each of the three is freed independently by
whoever owns it.

**Why clone rather than share?** Two reasons. First, correctness you can see:
after hundreds of assignments and constructions you always know what a name
refers to — your variable is yours, the object's field is the object's.
Second, distribution: if `o1` is shipped to another node, its fields are
serialised — a copy — anyway. Sharing would buy nothing there, and would
make "who frees this?" a cluster-wide question instead of a local one.

**Performance note:** if a clone at a hot construction site matters, restructure
so the value is born inside the constructor call (`Outer(make_inner(42))`),
which the compiler turns into a move. Passing named variables is the
convenient default; nesting fresh values is the fast path.

**The same rule applies to plain field assignment inside a method**, not
just construction:

```
interface Holder
    String: name

    fn set_name(n: String)
        name = n           # n is a parameter (a named value, not fresh) → cloned
        return ()

sync fn run() -> Int
    String: shared = build_greeting()
    Holder: h = Holder("")
    h.set_name(shared)     # h.name gets its OWN copy of shared
    return shared.len()    # shared is still yours — h didn't take it
```

`name = other_field` (assigning from a **sibling field of the same
instance**) is the one exception — that's move-by-alias with a refcount, not
a clone, per §6 below, since both fields genuinely belong to the same
object already.

**The same move-or-clone rule applies to a `type`/`interface` value placed
into an array** — a literal (`[x]`), `.append(x)`, or the single-element
`arr + [x]`/`[x] + arr` fast path — not just constructor arguments. This
matters most for the "array element" producer row of `docs/
ownership-test-matrix.md`'s matrix: `arr.get(i)` returns a **borrowed**
alias (owned by `arr`'s own internal ledger, never by any stack frame), so
feeding it straight into a second array without cloning leaves that second
array holding a raw pointer it never actually took ownership of — invisible
as long as the first array stays alive, a real use-after-free the moment it
doesn't (an ordinary "rebuild an array from an old one" pattern, not an
edge case). Fixed in `gen_array_literal`/`gen_binop`'s single-element fast
path/`.append()`'s codegen — see `docs/status.md`, "Bug found and fixed:
`Array(T).get(i)`'s result, fed into ANOTHER array, was a silent untracked
alias for `type`/`interface` elements — not a clone", for the full
repro and the regression test (`tests/repro_array_element_clone.leo`).

**…and to every other heap element type too: `String`, `Array(T)`,
`Option`/`Result`, generics.** An array owns its elements, so a value
placed into it must be the array's alone:

```
fn remember(name: String) -> Int
    Array(String): seen = []
    seen.append(name)        # name is the caller's: seen gets its OWN copy
    seen = seen.copy(0, 0)   # frees seen's copy, never the caller's string
    return 0

String: s = "a" + "b"
Array(String): xs = [s]      # s is named: cloned
Array(String): ys = [s + "!"]  # a fresh concatenation: moved, no copy
```

- **Cloned:** a variable or parameter, a field, an index (`arr[i]`) or a
  method call (`arr.get(i)` hands back a borrowed alias). For `.set(i, x)`
  only a variable or a field: `items.set(i, items.get(j))` is the
  runtime's refcounted same-array case.
- **Moved:** a literal, a concatenation, a call, a constructor.
- **What it fixes.** The runtime takes an element out of whichever frame
  holds it, searching the whole caller chain (`leo_frame_take_deep`). Before
  this rule, `[s]` or `xs.append(s)` with `s` named moved `s` into the
  array. Once the array was freed or reassigned, `s` was freed under its
  owner: the caller's own variable, for a parameter.
- Found through `driver.journal`'s trail walk; see `docs/status.md`, "Two
  array-element use-after-frees", and
  `tests/repro_array_named_element_ownership.leo`.

**`a.concat(b)` and `a + b` leave both operands as they were.** They build
a new array; the runtime fills it by moving the operands' owned elements
(records, interfaces, `Option`, `Result`, `String`, nested arrays). An
operand that names existing storage, by the same rule as above (a
variable, a parameter, a field, an index, a method call other than one
building a fresh array: `concat`, `filter`, `map`, `flatten`, `copy`), is
deep-cloned first, and the runtime moves the clone's elements; a literal,
a call or a constructor moves at no cost. The runtime clones a receiver of
`String`/`Array` elements itself, so only its argument is cloned there.
Before this rule (to 0.7.2) the named operand was emptied, silently:
`extended = log.concat([..])` left `log` with no elements.
`CodeGen::concat_operand`; `tests/repro_concat_keeps_operands.leo`.

**A local bound to an element borrows it.** `String: top = xs.get(i)` (or
`xs[i]`) is an alias into `xs`'s ledger, not a copy. So reassigning `xs`
while `top` is still read must not free the old array:

```
interface Stack
    Array(String): items

    sync fn pop() -> String
        String: top = items.get(items.len() - 1)
        items = items.copy(0, items.len() - 1)   # the old array is kept...
        return top                               # ...and the caller gets a copy
```

- **A local array** (`xs = xs.copy(...)`): the old value is left to the
  frame's teardown instead of the early release of §3 rule 3.
- **A field of `self`** (`items = ...`): the field store hands the old
  value to the method's frame (`leo_interface_field_defer`) instead of
  freeing it, so it lives until the method returns.
- **`return top`** clones the borrowed element, because the array it came
  from may die with the method's frame.

---

## 6. Objects own their fields

A `type` or `interface` instance is itself an owner — a private ledger of its
heap-typed fields, exactly like a frame. When the instance is freed (by the
frame that owns it, or by an owning outer object), its fields are freed with
it, recursively.

Field assignment inside `interface` methods follows the same spirit as §3:

```
interface Machine
    Array(Int): work_a
    Array(Int): work_b

    sync fn swap_phase()
        work_a = work_b       # same-instance aliasing — safe
        return ()
```

Aliasing one field into another field *of the same instance* is safe and
supported (the instance tracks the sharing internally; the value is freed
once, when the instance no longer references it). Assigning a *fresh* value
to a field transfers that value into the instance's ownership, and the
field's previous value is released if the instance was its last owner.

Remember the visibility rule: interface fields are private — only the
interface's own methods touch them — so all field-ownership reasoning is
local to the file that declares the interface.

---

## 7. `Option`/`Result` values own their payload

`Some(x)`, `Ok(x)` and `Err(x)` build a small box around the payload, and
that box follows the same self-containment rule as objects in §5:

- A **fresh** payload (`Some(make_thing())`, `Ok("literal" + s)`) is moved
  into the box.
- A payload the box cannot take over — a named variable, an array element
  (`Some(arr.get(i))`), a value borrowed from elsewhere — is **deep-cloned**
  into the box for `String` and `type`/`interface` instances (nested
  `Option` clones recursively too).
- **`Array(T)` is the one exception, and it's intentional**: an array
  handle has its own internal owned/refcount mechanism, so `Some(arr)`
  genuinely *aliases* `arr` rather than cloning it — mutating `arr`
  afterward is visible through the box, and that's by design, not a bug.

Either way the box leaves the function as one self-contained value that can
be returned, stored in a field, or serialised, without any hidden tie to the
frame that created it.

**An `Option`/`Result` field is copied with its object, every time.**
Cloning an object (a named argument to a constructor, §5) clones each
`Option` field with its payload: the copy owns its own string, array or
object, however many times the value has been cloned before.

```
Effect: e = make_effect()            # Effect(reaction: Option(String))
Chip: c = Chip(id, label, e)         # c.effect is a copy; so is its reaction
```

Until a team's report (`docs/status.md`, "An `Option` field read back as
freed memory"), a field that had already been cloned once was shared by
its next clone, and freeing `e` freed `c.effect.reaction`.
`tests/repro_option_field_reclone.leo` checks it.

---

## 8. `match` and ownership

`match` on an `Option`/`Result` distinguishes two cases by the shape of the
scrutinee:

**Matching a temporary consumes it.** The box exists only for the match; the
matched arm extracts the payload (your binding takes ownership of it in the
current frame) and the box itself is reclaimed on the spot:

```
match core.regex.compile(pattern)      # call result: a temporary
    Ok(re: Regex) => use(re)           # re is yours, frame-owned
    Err(e: RegexError) => report(e)
```

If the arm's body never references the binding at all —
`Some(v: String) => count = count + 1`, where `v` exists only because the
pattern names it — the payload is freed immediately instead of sitting
frame-owned until the enclosing function returns; see §2's note on
compiler-provable temporaries. This is invisible to the arm: nothing in
its body could ever have read `v` anyway. A binding the arm *does* use is
completely unaffected and keeps the frame-owned lifetime below.

**Matching a named variable does not consume it.** The variable still holds
the same value after the match, and you may match it again or keep using it:

```
Option(Array(Int)): matched = None
loop
    ...
    matched = Some(slots)
    match matched                      # inspect — does NOT free the box
        Some(_) => break
        None => ()
return matched                          # still valid: the variable was never consumed
```

This still holds when the arm **binds** the payload, not just for wildcard
arms — the bound variable is a borrowed alias into the box's own payload
for the arm's duration, exactly like a `const` parameter, and the box (and
the variable that names it) is untouched afterward:

```
Option(String): m = Some(build())
match m
    Some(x: String) => log(x)          # x borrows m's payload — reads it, doesn't own it
    None => ()
return m                                # still valid — m was never consumed, x never freed it
```

This pair of rules is load-bearing: the temporary-consuming case is what
keeps `match f()` in a loop from accumulating dead boxes; the
variable-preserving case (wildcard or binding) is what makes the
inspect-then-keep-using idiom above (the standard "search loop with an
`Option` accumulator" shape) safe.

**Nested constructor patterns** (`Ok(Some(t: Thing)) => ..`,
`Some(Ok(x: Int)) => ..`, however deep) follow this SAME contract at
every nesting level — `consuming` is decided ONCE, from the outermost
scrutinee, and threaded unchanged through every level of decomposition;
a value reachable only through a still-live named variable's own box is
borrowed all the way down, never independently owned partway through.
A payload that's discarded by a bare `_` at ANY depth (e.g.
`Ok(Some(_)) => ..`) is never separately frame-tracked — the enclosing
box's own destructor cascade-frees it, exactly like a top-level
`Ok(_) => ..`/`Some(_) => ..` already does, so a fully-discarded nested
match inside a hot loop doesn't pin memory until function exit.
Implemented by `gen_pattern_dispatch` (`compiler/src/codegen.rs`) — see
`docs/status.md`'s task #191 entry for the bug this fixes (a nested
constructor pattern type-checked but failed at codegen before this) and
its task #202-207 entry for the fix itself. `Result(T)`'s `Err` side is
the one exception: it has no statically tracked type at ANY nesting
depth, so a nested pattern inside `Err(...)` is a compile error rather
than something this recursion can soundly decompose — annotate the
whole payload with an explicit type instead (`Err(e: YourType)`).

---


**Returning a borrowed binding returns a copy.** A binding from a match on
a named value borrows the box's payload, and it is legal to return it:

```
fn show(o: Option(String)) -> String
    match o
        Some(s: String) => return s      # the caller gets its own copy of s
        None => return "-"
```

The caller owns what it gets, and `o`'s box keeps its payload. Before the
fix (`docs/status.md`, same entry), `return s` moved the payload out of
the box. A caller that then dropped the result, such as
`"<" + show(c.effect.reaction)`, freed the string while `c.effect` still
pointed at it.

## 8b. `when`, `is`, `bail`, `otherwise` need no new rule

`when` (`docs/leonardo-spec.md` "`when` — Expression-Level Guard
Dispatch") and its `is` pattern-test operator look, on the surface, like
a new match-arm shape — exactly the kind of thing §13's definition-of-done
says to check against every producer/consumer combination before calling
it done. They don't need that check, and it's worth spelling out *why*
rather than leaving a future maintainer to re-derive it:

**`when` itself never calls an ownership-transferring primitive.** Every
arm's right-hand side is a single expression, and `when`'s own value is
exactly that expression's value — nothing intervenes. `String: msg = when
... => build_message() ... ` behaves, ownership-wise, identically to
`String: msg = build_message()` written directly: whichever arm's
producer-shape it is (fresh temporary, named variable, field, array
element) is handled by the *ordinary* assignment/return rules (§3, §4),
the same ones that already apply to every other expression in the
language. `when` doesn't introduce a box, doesn't hold a value across
statements, and doesn't have a lifetime of its own to manage — it desugars
away completely once the winning arm is chosen. There is no new consumer
here for the matrix in `docs/ownership-test-matrix.md` to gain a column
for.

**`is`'s pattern binding reuses `match`'s existing binding-arm mechanism,
not a new one.** `expr is Some(x)` performs exactly the same scrutinee
inspection a `match expr { Some(x: T) => ... }` binding arm already does
— `x` is a borrowed alias into the box's payload, and the scrutinee
itself follows the identical temporary-consumes / named-doesn't-consume
split described above. `is` doesn't add a new producer shape or a new
consumer; it's `match`'s scrutinee-consumption logic invoked from a
different syntactic position, sharing the same codegen path
(`gen_option_match`/`gen_result_match`), not a parallel one. (Precisely
*where* `x` stays visible — the rest of the enclosing `when_arm`, not
just its right-hand side — is a scoping detail, not an ownership one;
see `docs/leonardo-spec.md`'s `is` section.)

**A real hazard this pairing surfaces, ownership-adjacent but distinct
from the consuming/non-consuming split above: `when` has no shared
scrutinee, so testing the same expression with `is` in more than one
arm evaluates — and, if it's a fresh temporary, allocates and frees —
it once per arm, not once total.** `match`'s single scrutinee is
evaluated exactly once regardless of how many arms inspect it; two
`is` tests against two *separate* calls to the same fallible function
are two separate temporaries, each independently box-allocated and
consumed by its own arm — correct per-arm, by the rules above, but
wasteful, and actively unsafe if the calls aren't guaranteed to agree
(a network fetch is the obvious case). Not a correctness bug in the
ownership model itself — each individual `is` test is still safe — but
worth hoisting the shared expression into a variable before the `when`
regardless, both for the ownership cost (one allocation instead of N)
and the correctness one. Planned warning W004 (`docs/leonardo-spec.md`)
flags the repeated-expression shape; not yet implemented.

Net effect: no new row, no new column, no new fuzz-ownership shape. If a
future change ever makes `when`/`is` do something *beyond* what's
described here (e.g. an arm gains its own local bindings, or `is` grows a
form that doesn't route through the existing match-scrutinee codegen),
that change is the point where §13's checklist applies — not this one.

**`bail` and `otherwise` (`docs/leonardo-spec.md` "`bail` and `otherwise`
— flattening `Result`/`Option` chains") are the same argument again, on
a different pair of keywords.** Both operators' success path — unwrap
`Ok(v)`/`Some(v)` to `v` — is `match`'s own scrutinee-consumption logic
called from a new syntactic position, exactly like `is` above: same
temporary-consumes/named-doesn't-consume split, same codegen path, no
new producer shape. Neither has a failure path that introduces a new
owner either: `bail` on failure does exactly what a hand-written
`return Err(mapper(e))` (or `return None`) already does — the mapper
call itself is an ordinary function call, its result an ordinary
temporary handed to an ordinary `return`; `otherwise` on failure
evaluates a plain fallback expression and yields it, exactly as if that
expression had been written directly at the use site. Neither operator
holds a value across statements or has a lifetime independent of the
expression it desugars into.

**A genuine special case, not a new rule: bare `bail`'s `Result`→`Result`
propagation (no mapper) doesn't even construct a new box.** Since
`Result(T)`'s error side is untracked, an already-tag-checked `Err(...)`
box is bit-for-bit identical to what a fresh `Err(e)` construction would
produce — same `{tag, i64}` shape, same payload representation,
regardless of `e`'s real type. `gen_bail` (codegen.rs) returns the
*original* box pointer directly through `emit_early_return_value` (the
exact tail `gen_return` itself uses, including the safe-param-passthrough
check), rather than unboxing and reboxing. This is a zero-allocation
passthrough, not a shortcut that skips ownership bookkeeping — the box's
existing owner (whichever the temporary-consumes/named-doesn't-consume
split above already determined) is escaped into the caller's frame
exactly as any other returned pointer would be.

Net effect, same as above: no new row, no new column, no new
fuzz-ownership shape for either.

---

## 9. Function calls: reference locally, copy remotely

All calls block until the callee returns — "async" in Leonardo means *the
scheduler chooses the node*, not that your code continues concurrently. What
varies is how arguments travel:

| Call | Arguments travel as |
|---|---|
| `sync fn` | reference — same memory, same thread |
| `local fn` | reference — same node |
| `fn` (default), executed locally | reference |
| `fn` (default), executed remotely | serialised copy → callee works on it → fields serialised back → caller's object patched |

Two annotations shape this:

- **`const` parameters** are read-only: no write-back happens even on a
  remote call. Mark parameters `const` whenever the callee only reads —
  it halves the remote traffic and documents intent.
- **`sync`** promises the call is pure local computation; the whole
  reference-passing question collapses to "same memory". The SDK marks
  nearly everything `sync` for exactly this reason.

The write-back ("patch") for a mutable interface argument on a remote call
overwrites the caller's *fields* with the callee's final values — it does not
replace the object. Your variable keeps pointing at the same instance; its
contents are updated. Ownership never crosses the wire; only bytes do.

**This row describes `remote_call` specifically** (the explicit `cluster.
scheduler.remote_call(...)` special form) — and, worth being honest about:
it was documented here before it was actually built. `gen_wire_thunk`'s
`.__wire` companion (the code that runs on the receiving peer for every
remote invocation) deserializes a mutable interface argument into its OWN
frame, calls the real function — which receives it by reference and takes
no ownership, per this table's own local-execution row — packs ONLY the
return value, then unconditionally frees its frame, discarding whatever the
callee mutated before there was ever a chance to read it back out.
`remote_call`'s own caller-side codegen never read anything back either.
Fixed by giving `remote_call` a dedicated peer-side companion (`.__wire_rc`,
generated only for functions that need it — see `docs/status.md`'s
write-up for the fix and why it's a *separate* symbol from `.__wire`, not a
change to it) that appends each mutated argument's current fields to the
response before its frame tears down, and teaching the caller to apply
them via the interface's own `.__patch`.

**Scope**: write-back now covers **arbitrary nesting** of `Array`/`Option`/
`Interface` — `Interface`, `Array(Interface)`, `Option(Interface)`,
`Array(Option(Interface))`, and so on, with no depth limit — via a single
recursive descriptor, `leo_wb_node_t` (`runtime/leo_wb.c`,
`docs/sdk-runtime.md` for the maintainer-level ABI). `wb_node_for_ty`
(`codegen.rs`) walks a write-back-eligible parameter's declared type once
and builds a small tree of these nodes shaped exactly like the type
itself; `leo_wb_apply_node` walks that same tree at write-back time,
recursing through `Array`/`Option` layers and bottoming out at each
`Interface` leaf:

| Node kind | Behavior |
|---|---|
| `Interface` leaf | `.__patch` — overwrites the caller's instance's own fields in place |
| `Array` node, same length on both sides | element-wise: recurse into each slot via the array's stable slot accessor, patching aliased elements' own fields in place — no restriction on what the element type nests |
| `Array` node, length differs | falls back to `leo_array_swap_contents` — splices the peer's returned final ctrl/data/length into the caller's own stable handle, keeping the handle's pointer identity (this is also the ONLY path for `Array(T)` with an interface-free `T`, which has no leaf to recurse into) |
| `Option` node | no-op if `elem` is unset, or if either side is `None`; otherwise recurses into both sides' unboxed payloads |

This replaced an earlier, more restrictive design: a non-`const`
parameter that nested an interface inside `Array`/`Option` — `Array(
Interface)`, `Option(Array(Interface))`, and similar — used to be
rejected by `remote_call` at compile time, because the write-back
mechanism at the time (three fixed, independently-coded shapes: bare
interface, interface-free `Array(T)`, `Option(Interface)`) had no way to
patch an *aliased element's own fields* in place once an interface was
nested inside another container. The recursive descriptor removed that
restriction generically — every new container combination is a new shape
`wb_node_for_ty` already knows how to build, not new codegen to write.
Mark a parameter `const` if the callee never needs to mutate it; write-
back still only applies to non-`const` parameters.

**Concurrent-mutation guard**: every write-back-eligible parameter is
checksummed (FNV-1a 64-bit, `leo_array_content_hash`, over its full
`emit_serde_pack_field`-packed wire representation) once right before
dispatch and again right before the write-back is applied on return. A
mismatch raises the existing `ConcurrentArrayMutation` exception instead
of applying a write-back that would silently discard whatever changed the
argument locally while the call was in flight — this is the mechanism
`leo_array_swap_contents`'s own structural guard (rejecting a shared or
borrowed handle) does NOT cover: the temporal question of "did the
content change during the round trip," not "is it safe to free right
now." See `docs/status.md` for the design discussion and a documented
finding from trying to build a live-fire regression test for it: as of
this writing, no mechanism in the language — `static` (literal-only
initializers), `future fn` (deep-clones its arguments), or RPC dispatch
(always deserializes a fresh copy) — lets two concurrently-scheduled
tasks hold the *same* live interface pointer, so this specific race is
not currently constructible from ordinary Leonardo code. The guard is
verified structurally instead (generated-IR block shape, the raised
exception id matching the runtime's own `LEO_EXC_CONCURRENT_ARRAY_
MUTATION` constant) and via the happy path (a matching checksum correctly
falls through to the write-back, confirmed over all six real 2-node
`remote_call` write-back demos in `runtime/demo_remote_call_*writeback*.sh`,
covering every node kind above — bare interface, interface-free `Array(T)`,
`Option(Interface)`, `Array(Interface)` at both matching and differing
lengths, and the two-level nested `Array(Option(Interface))`) — a genuine
live-fire proof remains open, most plausibly unblocked by a future unsafe
pointer-identity primitive, not by test engineering alone.

The default modifier's OWN transparent remote fallback (`docs/distributed-
scheduler-architecture.md` §14 — no explicit `remote_call` needed at all,
the scheduler decides whether a given call goes remote) now shares this
fix too: a function with a non-const interface-shaped parameter used to
be excluded from gateway eligibility ENTIRELY (both the `const` and
non-`const` cases) because the gateway had no write-back mechanism of
its own. `leo_remote_gateway_run` (`runtime/scheduler.c`) now builds a
`leo_wb_entry_t` per write-back-eligible parameter straight from the
thunk's own argument-slot addresses (no fresh scratch allocation needed,
unlike `remote_call`'s own call-site codegen — a thunk argument slot is
already a stable address) and applies write-back via the SAME
`leo_remote_apply_writeback` recursive descriptor `remote_call` uses,
after dispatching through `leo_remote_dispatch_call` — the identical
transport `remote_call`'s own caller-side codegen goes through. From an
application developer's perspective this means an ORDINARY, unmarked
default-modifier call with a mutable interface argument now behaves
consistently whether the scheduler happens to run it locally (by
reference, as this table's own default-local row already promised) or
transparently offloads it to another node (serialised copy → mutated
there → write-back patches the caller's own instance in place) — no
`remote_call` needed to get the correct behavior either way. Proven over
a real 2-node load-generation demo (`runtime/demo_gateway_writeback_
dispatch.sh`) confirming both a genuine remote execution (observed on the
peer's own log) and every call's caller-side instance reflecting the
correct value regardless of which node actually ran it.

---

## 9b. Structural interface conformance needs no new rule

`interface`-typed parameters that are declared as **traits** (a zero-field
interface with at least one method, matched Go-style by method set alone —
`docs/leonardo-spec.md`, `typeck.rs`'s `structurally_conforms`/
`interface_is_trait`) look, on the surface, like a case this doc's
function-call table (§9) doesn't cover: the parameter's *declared* type
(the trait) and the *actual* argument's type (some unrelated conforming
interface) genuinely differ, with no shared declaration or explicit
"implements" tying them together. It still needs no new row here, and
it's worth spelling out why rather than leaving a future maintainer to
re-derive it.

**Monomorphization changes which function gets called, never how the
argument travels to it.** This is a compile-time-resolved call, not a
runtime dispatch: a trait-typed parameter's own body can't call methods on
a value whose static type is the trait (the trait has no real method
bodies to call into — see its own "placeholder body" note in
`docs/leonardo-spec.md`). So instead of dispatching at runtime,
`ensure_fn_monomorphized`
(`codegen.rs`) generates a concrete specialization of the whole callee —
same body, same modifier, the trait-typed parameter's declared type simply
rewritten to the argument's actual concrete type — once per distinct
concrete type ever passed at a call site. This is exactly what
`ensure_monomorphized` already does for a generic interface's own methods
(`CLAUDE.md`'s "Codegen — Monomorphization lazy" section), just one level
up: function, not interface.

**The call site itself is unchanged.** After picking (or lazily
generating) the specialization's mangled symbol, `gen_call`/
`gen_cross_module_call` fall straight through to the *same*
argument-value generation (`gen_expr` + `coerce_call_arg`) and the *same*
`gen_direct_call`/`gen_dispatch_call` dispatch every ordinary call already
uses — driven by the specialization's own modifier (`sync`/`local`/
default), inherited unchanged from the original declaration. §9's table
already answers the only question that matters here — reference locally,
serialise-and-patch remotely, `const` skips the write-back — because this
feature only picks *which* symbol answers a call, never how the argument
crosses that call's boundary. No new escape/adopt handoff, no new
clone-or-move decision, nothing for `docs/ownership-test-matrix.md`'s
producer × consumer table to gain a cell for.

Net effect, same conclusion as §8b: no new row, no new column, no new
`fuzz_ownership` shape — see `docs/ownership-test-matrix.md` for the
matching note.

**Scope of this section: the argument-travels-to-a-known-call-site case
only.** Everything above holds exactly as written when the concrete type
is still statically known at the point the call is emitted — a trait-typed
*parameter* qualifies, because the caller always supplies a concrete
argument expression right there. It stops holding the instant a
conforming value is stored somewhere with a *static* trait type and read
back from a point that no longer knows the concrete type — see §9c.

---

## 9c. Trait objects: dynamic dispatch for values that outlive the call site

§9b's monomorphization mechanism has nothing to fall back on once a
structurally-conforming value crosses through a slot whose declared type
is the trait and the concrete type is gone by the time something calls a
method on it. The motivating shape: `Array(CustomMetric)` holding two
different concrete metric types, read back by index —
`metrics.get(i).name()` has no call-site argument expression to
monomorphize against; `i` is only known at runtime. Before this section's
mechanism existed, this silently called the *trait's own placeholder
body* (e.g. `""`, `-1`) instead of the concrete override — no error, no
crash, just wrong data, because nothing gated the array-element case the
way the call-site case is (correctly) unconstrained.

**Where boxing happens.** `.append()` into a trait-typed `Array(T)` is
currently the only production site: `codegen.rs`'s `.append()` codegen
checks whether the target array's element type `is_trait_interface`, and
if so routes the appended value through `emit_trait_box` instead of
storing it directly. A heterogeneous array literal
(`[ConcreteA(...), ConcreteB(...)]`) assigned straight to `Array(Trait)`
does not reach this path — array-literal element-type unification only
widens from the literal's own elements, not to a separately-declared
trait (E005) — so today boxing is only reachable by building the array
with individual `.append()` calls, matching the existing convention that
structural-conformance coercion happens at a call boundary, not inside a
literal.

**The representation.** A trait box is a 2-word (16-byte)
`leo_interface_alloc`'d cell: `{ vtable: ptr, data: ptr }`. The vtable is
a lazily-emitted LLVM `constant [N x ptr]` global,
`@__vtable.{concrete}.{trait}` — one function pointer per trait method, in
the trait's own declaration order — generated once per `(concrete, trait)`
pair actually boxed (`ensure_trait_vtable`, idempotent via the
`trait_vtables: HashSet<(String, String)>` guard on `CodeGen`, the same
role `monomorphized_ifaces` plays for generic-interface monomorphization).

**Dispatch.** A method call whose receiver is still trait-typed at the
call site (`is_trait_interface(&type_name)` on the resolved receiver type)
loads the box's vtable field, GEPs into the vtable at the method's
canonical index (`trait_method_index`), loads the function pointer, and
calls it indirectly. Every other method call (receiver's static type is a
concrete interface, or a trait-typed *parameter* per §9b) is completely
unaffected — it keeps using the original direct-call path. `gen_direct_call`
is reused unchanged for both the direct and the indirect case: LLVM's
opaque-pointer call syntax, `call {ret_ty} <callee>(...)`, is identical
whether `<callee>` is a `@global` symbol or a `%register` holding a loaded
function pointer, so no new call-emission code was needed — only a new way
to produce the callee value.

**Ownership contract — the box's `data` field is a plain, non-adopted
alias, not a new owner.** This is the one place this mechanism actually
touches the ownership model, so it gets its own rule: `emit_trait_box`
stores the concrete instance's pointer into the box's `data` slot without
calling `leo_interface_field_adopt` or `leo_ptr_detach` on it. The
concrete instance's real ownership already belongs to whichever frame
originally constructed it — boxing doesn't move or share that ownership,
it just remembers where to find it and how to call through it. This is a
deliberate departure from `gen_constructor_call`'s existing fallback for
a *nested*-interface constructor field (where the field's incoming value
is never freed by the instance holding it — an accepted leak-on-construction,
safe only because a constructor runs once per instance): that fallback
cannot be reused here, because a trait box is reconstructed on every
`.append()` — for a Prometheus-style scrape loop that runs repeatedly,
leaking one instance's worth of memory per append would be a real,
unbounded leak, not a one-time cost. Reusing `leo_interface_field_adopt`'s
refcounted adopt/release pair (the mechanism `try_store_interface_field`
uses for same-instance field aliasing, e.g. `self.a = self.b`) was
considered and rejected too: that mechanism's safety argument depends on
aliasing being confined to fields of the *same* instance, which does not
hold for a box aliasing a constructor's argument value. Since the box
never adopts, it also never frees `data` — the box cell itself is freed
normally as an ordinary `leo_interface_alloc` allocation when its owning
frame tears down; the concrete instance it points at is freed independently
by whatever already owned it. Verified empirically: a standalone valgrind
run (`--leak-check=full --track-origins=yes`) of
`tests/sdk_trait_object_test.leo` — which specifically constructs a
3-element heterogeneous array with a repeated concrete type, to catch a
pointer-aliasing bug between array elements — shows no leak or invalid-access
report attributable to the new code; the two leak stacks present in its
valgrind output (`WritableMemoryBuffer::getNewUninitMemBuffer` during LLVM
object-file writing, and `hashbrown`/`SymbolTable::insert` during
symbol-table construction) are pre-existing compiler-internal artifacts —
confirmed by running the identical valgrind invocation against an unrelated
test file with no trait-typed array at all
(`tests/sdk_structural_conformance_test.leo`) and observing the same stacks
with a comparable magnitude.

**No runtime changes.** Every primitive used —
`leo_interface_alloc`, indirect `call` — already existed; the vtable is a
compile-time-constructed LLVM constant, not a new runtime data structure.
`runtime/*.c` is untouched by this feature.

**A second bug, found extending this to a `Stream(Array(Trait))`: the
trait's own auto-generated `.__clone` is wrong for a boxed value, and
nothing routed around it.** Every `type`/`interface` gets a generated
`TypeName.__clone(ptr) -> ptr` (`gen_clone_fn`) — a genuine field-by-field
deep copy, sized from `type_fields.get(name)`. For a trait, that field
list is empty by definition (a trait is "an interface with zero fields
and at least one method"), so its generated clone allocates a zero-byte
struct and returns it **without ever touching its argument** — correct
for the pre-trait-object world, where a trait-typed value only existed as
a monomorphized call-site parameter and never needed cloning at all;
silently wrong now that a trait-typed value is a real `{vtable, data}`
box that other code paths clone like any other pointer-typed value.

The path that reaches it: `cur.read()` on a `Stream(Array(Trait))`
returns a **borrowed alias** into the stream's own ring buffer (§14's
sibling contract, "the stream ring-buffer ownership" writeup in
`docs/status.md`) — reading it doesn't transfer ownership. Wrapping that
borrowed value in `Some(...)` (`alloc_tagged`'s `owned=0` fallback,
documented in `docs/ownership-test-matrix.md`'s "Array element... Safe —
`owned=0` fallback already clones" row) therefore clones it first, so the
box can safely outlive the stream buffer's own bounded-window contract.
For `Array(Trait)`, that clone walks each element through
`emit_deep_clone_ptr`'s generic `Named` branch — which, before this fix,
called the trait's own bogus `.__clone`, discarding the real box and
replacing it with 16 bytes of adjacent heap garbage read back as if they
were `{vtable, data}`. `.get(i)` itself never crashed (it just returns
whatever pointer is stored, valid-looking or not, same as ever); only the
first genuine *dereference* — the vtable-field load inside a dispatched
method call — did, as a NULL-pointer SIGSEGV. The exact same array read
directly, with no stream/clone in between, worked fine — which is what
made this a second, independent bug rather than a flaw in the vtable
mechanism itself: `tests/sdk_trait_object_test.leo`'s original (non-stream)
cases were never wrong, they just never exercised a clone.

**Fix**: `emit_trait_box_clone` (`codegen.rs`) — `emit_deep_clone_ptr`'s
`Named` arm now checks `is_trait_interface` *before* falling into the
generic per-type-clone branch (a trait also satisfies
`type_fields.contains_key`, registered with an empty field list, so it
would otherwise silently take the wrong path). For a trait, it allocates
a fresh 2-word box and copies **both** fields verbatim from the source:
the vtable pointer (a compile-time LLVM constant — sharing it across
boxes is always safe, there's nothing to own) and the data pointer (a
**plain alias**, the exact same rule `emit_trait_box` itself already
established — a trait box never owns what its data field points at, so
two boxes safely sharing one underlying instance is correct by
construction, not merely convenient). No recursive per-field clone logic
is needed here, unlike a real interface's `.__clone` — this is the one
place cloning a trait-typed value is genuinely *simpler* than cloning a
concrete one. `clone_option_field` (used for `Option(T)`-typed fields'
own clone path) delegates to `emit_deep_clone_ptr` for its inner-payload
clone, so `Option(Trait)` inherits this fix automatically — no separate
patch needed there. Still entirely compiler-side; `runtime/*.c` untouched
by this fix either.

**No dedicated `fuzz_ownership`/`monkey_fuzz` shape yet** for either
trait-object bug — both were found and fixed via targeted, hand-written
repros (a minimal `Array(Trait)` round-trip, and the stream-crossing
case), the same way this file's own earlier features were validated
before broader campaign coverage existed for them.

**Test coverage.** `tests/sdk_trait_object_test.leo`: single-element
`Array(Trait)` round-trip, a 3-element heterogeneous array (with a
repeated concrete type, to catch data-pointer aliasing between array
elements), a loop-driven render matching the real
render-a-Prometheus-endpoint shape, and (added for the clone bug above) a
single element pushed through and read back from a real
`Stream(Array(Trait))`, dispatched after the crossing.
`tests/sdk_structural_conformance_test.leo` (pre-existing, unmodified)
continues to cover the §9b call-site case, confirming no regression
there.

Net effect for `docs/ownership-test-matrix.md`: `.append()` into a
trait-typed `Array(T)` is a genuinely new producer shape (a value that
gets *boxed*, not just moved/cloned/aliased directly) — see that file's
own note for the matching row.

**A third bug, found extending this further still**: a trait-boxed
element's underlying CONCRETE INSTANCE can be freed out from under a
surviving box/array when the instance was built as a temporary inside a
function that then `return`s the array — `emit_trait_box`'s `data` field
is a plain alias (correct, per this section's own reasoning above), but
nothing was taking ownership of the thing it aliases. `leo_array_own`
correctly takes ownership of the BOX pointer on `.append()`, keeping the
box (and array) alive across the `return`; it never touched the box's
`data` field, so the aliased instance stayed registered in whichever
frame constructed it and died at that frame's own teardown — invisible
same-module or with immediate use (freed-but-unreused memory reads back
fine for a while), reliably reproducible once a `return` crossed into a
cross-module call whose extra argument marshalling stomped the freed
bytes before the next read. **Fix**: `.append()`'s trait-boxing branch
now ALSO calls `leo_array_own` on the raw, pre-boxing instance pointer —
a second, independent ledger entry in the same array, using the exact
same `leo_frame_take_deep` deep-search this codebase already trusts for
every other owned array element. See `docs/status.md`, "Fourth bug in the
CustomMetric feature," for the full repro/debugging narrative.

**A fourth, related bug in a wholly different mechanism — closures
captured into a background `stream`**: `gen_stream_inline`'s free-variable
capture aliased every pointer-shaped captured value (via `box_to_i64`'s
bare `ptrtoint`) with no ownership transfer — correct for `gen_lambda`
(synchronous, same call chain) but wrong for an inline stream's producer
body, which runs on a detached thread that routinely outlives the
function whose frame captured it. A `fn(...)->...`-typed parameter
(itself a small heap box holding the real function pointer, built as a
temporary in the CALLER's frame) captured this way stayed owned by that
caller and was freed the instant the caller returned — while the
background stream, still running, kept calling through the now-dangling
alias, eventually jumping through a NULL/corrupted function pointer.
Same underlying shape as the trait-box bug just above (a long-lived
consumer holding a bare alias into a frame with no reason to outlive its
own return), just in a different subsystem. **Fix**: every pointer-shaped
inline-stream capture is now deep-detached (`leo_frame_take_deep`, not
the shallow `leo_ptr_detach` — a captured parameter lives in an ANCESTOR
frame, not the current one) from its current owner before being boxed
into the closure, transferring ownership to the stream for good (a
bounded leak if the stream never closes, the same tradeoff this codebase
already accepts elsewhere for a producer that never reaches `close`).
See `docs/status.md`, "Fifth bug," for the full narrative — including a
stale `target/release/leonardo-c` binary that made the fix look like it
had done nothing for a while, a second, non-compiler pitfall worth
knowing about independently of this bug's actual root cause.

**A refinement to that same fix, found triaging `monkey_leak_sweep.sh`'s
own unfiltered findings**: unconditionally deep-detaching every captured
value was correct for the `poll`-shaped case above (a temporary, never
read again by the capturing function after the stream starts) but wrong
for a captured **named variable still read again later in the SAME
enclosing function** — `String: s1 = ...; stream s(...) push s1 close;
... s1.len()`. Free-variable capture, by construction, always reads a
named binding, so `leo_frame_take_deep` on the raw captured value doesn't
merely fail to find a registration when something's off — a capture is
never a fresh temporary, so it always finds the ORIGINAL variable's own
real registration and steals it outright. The enclosing function's own
local slot keeps the same pointer value (nothing ever nulls it out), so
it reads on as if nothing happened, while the memory itself now belongs
to the producer's closure and gets freed the instant the producer body
reaches `close` (or falls off its own end) — on its own detached
background thread, racing the enclosing function's next read of that
name. **Fix**: for every type with a working generic clone strategy
(String, Array, Cursor, Generic, Option, Fn-closure, clonable/trait
interfaces — `emit_deep_clone_ptr`'s own supported set), `gen_stream_
inline`'s capture loop now clones the captured value FIRST and deep-
detaches the CLONE instead — mirroring `alloc_tagged`/`gen_variadic_
box_arg`'s own `producer_is_named` clone-vs-move gate, just applied to a
capture site where EVERY producer is, by construction, a named binding.
The original variable's own frame registration is left completely
untouched, so its normal (much later) teardown is correct and the
enclosing function can go on reading it freely afterward. A handful of
types have no generic clone strategy at all (`Result`, `VariadicParam`,
`Stream`, `*T`, `Promise`, `do`-block handles, closed-variant boxes) —
those keep the original steal-the-name behavior, the same latent hazard
if re-read afterward, deliberately out of scope: cloning a raw
`Stream`/`Promise`/pointer handle isn't a meaningful operation to begin
with, and no known SDK/test code captures one of these into a stream
body and reads it again afterward. See `tests/repro_stream_capture_
named_reuse.leo` and `docs/status.md` for the full writeup.

**A sixth, unrelated bug in the exception mechanism — a raised
TEMPORARY crossing into a different function's `catch`**: `raise
ExcName(expr)`'s payload crosses the raise/catch boundary through a bare
thread-local `i64` slot, not the escape/adopt pair `return` uses
(`gen_raise_arg_encode`, `compiler/src/codegen.rs`). For a bare named
variable, the payload is cloned (the same `producer_is_named` gate
`alloc_tagged` uses); for a fresh temporary (e.g. `raise FuzzError(
"crossraise" + "")`, a `leo_str_concat` result), it's detached instead —
via a throwaway scratch frame pushed purely so `leo_ptr_adopt`/
`leo_ptr_detach_checked` have somewhere to operate without touching
`self.frame_var`. That scratch frame was a PLAIN `leo_frame_alloc`
frame (`is_block == 0`) — but `leo_ptr_detach_checked`'s search
(`_frame_unregister`, the same shallow, `is_block`-bounded walk §9c's
"load-bearing distinction" describes) stops at the first non-block
frame. With a plain scratch frame on top, the search checked only its
own (always empty) alloc list and reported "not found" immediately,
never reaching `->caller` — the RAISING function's real frame, where the
temporary was actually registered. The payload stayed registered there;
when the exception unwound past that frame (`leo_exc_pop`'s
`leo_frame_unwind_to`, which tears down every frame between the raise
point and the catching `try`), it got freed like any other unclaimed
local — out from under the thread-local slot the catch clause still
reads from. A genuine, deterministic use-after-free whenever a raised
temporary's payload crosses a real function-call boundary before being
caught (same-function raise/catch never allocates a scratch frame at
this call site to begin with, so it was unaffected). **Fix**:
`leo_block_frame_alloc()` instead of plain `leo_frame_alloc` for the
scratch frame — `is_block == 1`, so the shallow search correctly
continues into the caller frame and finds the temporary there, exactly
as the surrounding comment always intended. See `tests/repro_raise_
temporary_cross_fn_catch.leo` and `docs/status.md` for the full
writeup.

---

## 10. What the compiler optimises for you

Everything above describes *semantics* — what you may rely on. Below is what
the compiler does underneath, so you know what's free and what costs:

**Move instead of clone whenever provably safe.** Constructor arguments and
box payloads that are freshly built expressions (nested constructors, call
results that cannot be aliased) are moved, not copied (§5, §7). The clone
only happens where sharing would otherwise be observable.

**Early reclamation on reassignment.** Reassigning a variable that solely
owns its old value frees that value immediately (§3, rule 3) — loops that
build a fresh string/array per iteration run at constant memory. The
compiler statically detects the aliased case and defers to scope exit there
instead; both paths free exactly once.

**Release-at-last-use for a genuinely dead local (§16).** A local declared
once in a function's own top-level body, never reassigned, and never
referenced again after some point, is released right there — not held for
the rest of a long function just because its own frame hasn't returned
yet. Conservative: it only fires when the compiler can prove no later
statement, at any nesting depth, ever reads the name again, and it never
fires across a call the value was passed into (see §16 for why).

**Zero-copy returns.** A locally-executed `return` hands the pointer to the
caller's frame; nothing is copied or reallocated (§4).

**Array fast paths.** `Array(T)` is a compiler builtin with a flat layout:
element reads/writes compile to direct indexed loads/stores; `.append()` has
an inlined fast path for the common no-grow case, and closed append loops
get a cursor that skips repeated bounds/state reloads. Use
`Array.with_capacity(n)` when you know the size — it removes growth
reallocations entirely.

**`sync` collapse.** `sync` functions never touch the scheduler; private
`sync` functions are internalised so LLVM can inline and constant-fold
across them. Pure helper functions are effectively free abstractions.

**Lambda devirtualisation.** A lambda bound once and called locally is
called directly (no indirect dispatch) where the compiler can prove the
binding never changes.

**Adaptive dispatch (JIT placement).** For default (`fn`) calls, the runtime
profiles real core/node load and flips each call site between "run inline"
and "dispatch to the pool" at runtime. You write sequential code; placement
is the scheduler's problem — and a call that stays local pays essentially a
function call, not a scheduling round-trip.

None of these change observable behaviour. If you ever see a difference in
*values* (not timing/memory) between an optimised and unoptimised path,
that's a compiler bug — report it.

---

## 11. Practical guidance

- **Write small, short functions.** It's the unit of both scheduling and
  memory reclamation. A 10-line function's temporaries live for 10 lines.
- **Mark pure logic `sync`, parameters `const` where possible.** Cheaper
  locally, dramatically cheaper remotely, and self-documenting.
- **Don't fear `a = b`.** Aliasing locals is free and safe; the frame frees
  each object once regardless.
- **Expect clones at object boundaries.** `Thing(field: my_var)` copies
  `my_var` — that's the semantic guarantee that your variable stays yours.
  On hot paths, construct fields inline (`Thing(field: build_field())`) to
  get moves instead.
- **Let loops rebuild values.** `Array(Int): tmp = compute(i)` inside a loop
  is fine — the previous iteration's value is reclaimed as you go.
- **Return results, don't stash them in module state.** `return` is the
  optimised, distribution-safe transfer path. Module-level `static`/`global`
  variables have their own (single-writer, cluster-visible) semantics and
  cost model — see the spec's Memory Management section.

---

## 12. Current restrictions

Honest edges of the current implementation, with the supported idiom:

- **Named top-level functions can't be passed as comparator/hasher values**
  — use inline lambdas (see `docs/sdk-guide.md` §1, Conventions).
- **`Any` and raw pointers (`*T`) sit outside the ownership model.** `Any`
  is a boundary type for unstructured external data (the compiler warns on
  every use — W002/W003); `*T` is FFI-only, unserialisable, and confined to
  `sync`/`local`/`extern` signatures by the type checker. Neither belongs in
  ordinary application code.
- **The "swap accumulator" loop shape is now safe, but was a real gap
  until it got a dedicated fix.** A `ptr`-typed local redeclared fresh
  each pass through a `loop` (`Array(T): next = []`), built up from an
  OUTER-scope variable's current value plus new data, then written back
  to that outer variable (`outer = next`) at the end of the same pass —
  e.g. a classic insertion-sort rebuild — used to use-after-free, because
  the loop-redeclaration safety net (`local_alias_names`) was populated
  by a single forward pass over a function's statements: an aliasing
  assignment near the BOTTOM of a loop body (`out = next`) couldn't
  retroactively protect a redeclaration near the TOP of the same body
  (`next = []`), even though at runtime the next iteration's top
  genuinely runs after the previous iteration's bottom. Fixed by having
  `gen_loop` pre-scan its own body for this exact shape before codegen'ing
  any of it — see `docs/status.md`, "Bug #2 fixed" for the full writeup
  and `tests/repro_loop_carried_alias.leo` for the regression test. Both
  idioms are fine now — grow one accumulator directly (`out = out +
  [...]`) or rebuild-and-swap a loop-local — pick whichever reads more
  naturally for the algorithm.

---

## 13. Definition-of-done for new ownership-sensitive code

**This section is for compiler maintainers, not application developers.**
Every use-after-free bug found in this codebase to date has the same
shape: codegen unconditionally calls an ownership-transferring runtime
primitive on a value, correct when that value is a *fresh temporary* and
wrong when it's a *named value* something else still points to. The fix
was always the same pattern — gate the call on whether the producer
expression is a bare `Expr::Ident` — added only *after* a crash, never
before, because nobody checked systematically at the time the feature was
written.

Before considering a new match-arm shape, a new "boxed"/generic wrapper
type, a new field-store form, or a new constructor-argument path done,
verify its behavior when the value flowing into it is each of:

1. **A fresh temporary** — a call result, a nested constructor, a literal.
2. **A named variable or parameter** — something the *caller* (or an
   outer scope) still has a live binding to after this code runs.
3. **A field of the same instance** (`self.a` read while inside `self`'s
   own method) — the sibling-field-alias case, which has its own safe
   refcounted path (§6) and should not be forced through the same
   move-or-clone logic as case 2.
4. **An array element** (`arr.get(i)`) — a borrowed alias with its own
   ownership model (the array's internal ledger, not the frame/instance
   one); usually already handled by an existing `owned`-bit fallback, but
   confirm it for anything new.

Two litmus tests, applied to the *runtime primitive* the new codegen path
calls (see `docs/ownership-test-matrix.md` for the full table):

- **Does it call `_frame_unregister_deep` (directly, or via
  `leo_box_adopt_payload`/`leo_interface_field_adopt`/`leo_frame_take_deep`)?**
  That walk is caller-chain-wide by design — it *will* find and steal a
  value the caller still names unless the codegen call site itself refuses
  to try for that shape. If yes, case 2 needs an explicit gate.
- **Does it call a shallow primitive instead** (`leo_ptr_adopt`,
  `leo_ptr_escape`, `leo_ptr_release`, `leo_frame_register`, `leo_frame_take`,
  plain `_frame_unregister`)? Those can only ever reach the current
  function's own frame chain — safe unconditionally, no gate needed.

Validate any new or changed path with both: `LEO_POISON_FREE=1` (guard-page
protection for `interface`/Option/Result-box allocations — fast, catches
that class immediately, but doesn't cover plain `leo_malloc`'d values like
`String` — see `runtime/memory_local.c`'s own doc comment) **and** a direct
valgrind run (`tests/valgrind_sweep.sh`, or by hand for a new repro) —
poison-mode alone missing a bug is not proof the bug isn't there, only
valgrind's shadow-memory tracking is authoritative regardless of allocator
reuse timing. Add a corresponding shape to the ownership fuzzer
(`compiler/src/codegen.rs`'s `#[cfg(test)] mod fuzz_ownership`) so the
combination gets swept on every future change, not just checked once.

---

## 14. `Promise(T)`: results that arrive on a delay

`Promise(T)` (produced by calling a `future fn` — see `leonardo-spec.md`,
"Deferred execution") is a box, in exactly the §7 sense: a small
self-contained allocation that owns its payload. What's new is *when* the
payload gets written. `Some(x)`/`Ok(x)` fill their box synchronously, in
the same statement that constructs it; a `Promise(T)`'s box is returned
**empty** and gets filled in later — by the local worker thread that ran
the deferred call, or by this node's own RPC listener thread relaying a
result that arrived from another node entirely. Two things follow from
that, and both are the actual contract codegen must respect:

**The write into the box is the same escape/adopt handoff §4 already
documents for an ordinary `return`, just decoupled in time.** A callee
`leo_ptr_escape`s its result out of its own frame exactly as it always
has; what's different is that the matching `leo_ptr_adopt` doesn't happen
on the very next line of the caller — it happens whenever `.await()` is
actually invoked, which may be a different point in the caller's own
control flow, and (for the local-worker case) may run on a different OS
thread than the one that built the box. This is not a new ownership
primitive — the pair is already proven safe across threads (the
comment at `leo_ptr_take_escaped`'s call site in `run_task`,
`runtime/scheduler.c`, is explicit: "so the caller — possibly another
thread — can restore it and adopt. No data copied"). `future` is simply
the first *language-level* feature to rely on that guarantee being
time-decoupled, not just thread-decoupled.

**`.await()` always consumes.** Unlike `match` (§8), there is no
non-consuming form of reading a `Promise(T)` — a resolved promise has
nothing left to preserve for a second read, so `.await()` extracts the
payload (adopting it into the current frame, same as a temporary `match`
arm) and reclaims the box — when the awaiting frame owns it (a named
local, a fresh `future fn` call). A Promise stored in a container is not
the frame's: `ps.get(i).await()` on an `Array(Promise(T))` takes the
value but leaves the handle, marked consumed, for the array to free at
its own teardown (`leo_promise_await_borrowed`; codegen decides with
`leo_ptr_detach_checked`, the same frame-only check §7's `Some`/`Ok`
boxing uses for borrowed array elements). A named Promise (`p.await()`,
a local or a parameter) is awaited the same way: the value is taken, the
handle stays registered with its frame, marked consumed, and is freed
when that frame ends — so a second `p.await()` finds a live consumed
handle and the runtime aborts with a message, instead of reading memory
the first await freed. Only a fresh call awaited on the spot
(`f(x).await()`, which can't be awaited twice) frees the handle at once.

**An unclaimed `Promise(T)` frees exactly like an unclaimed `Option`/
`Result` box (§7), regardless of whether it ever resolves.** If the box's
owning frame tears down before `.await()` runs, its destructor checks
which of two states it's in: payload already written (free it now, same
as any other frame-owned value at teardown) or still pending (mark the
underlying task/registration so that *whichever thread eventually writes
the result* frees it immediately instead of storing it — nobody is left
who will ever call `.await()` to claim it). Codegen must never let a
still-pending `Promise(T)`'s destructor block waiting for the result —
that would silently reintroduce the exact caller-blocks-on-the-loop bug
`future` exists to solve. This is symmetric with the fire-and-forget path
`leo_task_spawn` already uses for a call with no return value the caller
never joins (`runtime/scheduler.c`'s `heap_owned` teardown branch) — the
new piece is teaching that same teardown to also free a payload that
arrives after the box is already gone, for both the local-worker and the
cross-node (`leo_pending_*`) cases.

`Promise(T)` is a new "boxed" generic type by §13's own definition, and
must be run through that section's full producer × consumer checklist —
see `docs/ownership-test-matrix.md` for the concrete cells this adds and
which are covered by a test before the feature is considered done.

## 15. `do` blocks: captured variables and the closed-variant box

`do <label>` (see `leonardo-spec.md`, "`do` blocks — explicit structured
fiber parallelism", and `docs/labeled-do-design.md` for the full design)
introduces two ownership-relevant pieces this codebase hasn't had before:
a scope that runs *concurrently* with the one that declared it, and (for
some blocks) a compiler-synthesized closed-variant box. Neither reuses
the escape/adopt handoff by accident — each is deliberately mapped onto
an existing, already-proven mechanism.

**Captured free variables are aliased and locked, never moved or
cloned.** A `do` block's body is not a new frame that receives its free
variables as arguments the way a function call would (§9's "reference
locally, copy remotely" doesn't apply here — a `do` block never crosses a
node, by design) — it directly aliases them, exactly as `self.a = self.b`
already aliases a sibling field (§6) or an ordinary reference parameter
already aliases its caller's variable (§9). What's new is the **lock**:
from the block's declaration to its label's `.await()`, every variable it
touches is compile-time-checked (`docs/labeled-do-design.md` §3) to be
untouched by anything else in that window — the enclosing function's own
statements, and any sibling `do` block. This is a *static* guarantee, not
a runtime one: unlike every other aliasing relationship in this document,
which the compiler tracks and the runtime's frame/refcount machinery
enforces, a borrow-window violation is rejected by typeck before codegen
ever runs. Codegen therefore never needs new runtime bookkeeping for the
capture itself — no `leo_ptr_detach`, no refcount, no adopt — the same
plain-reference codegen a `sync fn` call's arguments already get is
sufficient, because the disjointness check already proved nothing else
can observe or free the aliased value while the `do` block holds it.

**The block's own result follows `Promise(T)`'s escape/adopt handoff
exactly (§14), decoupled in time and possibly across threads the same
way.** A `do` block's body produces its result the same way an ordinary
function body does — a `return`/tail expression `leo_ptr_escape`s it out
of the block's own frame — and `.await()` performs the matching
`leo_ptr_adopt` into the caller's frame, whenever it's actually called,
possibly from a different worker thread than the one that ran the block
(§7 of the design doc). This is the exact mechanism §14 already
documents as safe across threads; a `do`-block handle is not a new
primitive here, just `Promise(T)`'s existing contract applied to a
block-scoped unit of work instead of a whole function.

**Frame ownership across the concurrency boundary — decided and recorded
here, per this section's own earlier note.** Every `type`/`interface`
instance is already its own frame owner in the same hierarchical model
blocks use (`caller = tl_frame` for lookup, without touching `tl_frame`
itself — see `memory.md`/`status.md`'s "Interface hierarchical frame
ownership"). A `do` block's logical parent frame (the enclosing function)
and its physical execution (a possibly-different worker thread, running
concurrently until `.await()`) can diverge, and `tl_frame` is strictly
thread-local — so the block's own frame chain must root fresh on whichever
worker picks it up, the same way an ordinary top-level call's frame
already does on whatever thread runs it.

**Decision: no cross-thread `caller` link at all.** A `do` block's thunk,
once a worker actually picks it up and runs it (`runtime/scheduler.c`'s
`g_do_head`/`g_do_tail` queue, `do_submit_task`/`leo_do_submit` — see
`docs/labeled-do-design.md` §7/§12 Phase 5), calls `leo_frame_alloc`
exactly the way a local `future fn`'s own thunk already does today — the
same proven pattern, not a new one (confirmed directly:
`runtime/sched_promise_test.c`'s and `runtime/sched_do_test.c`'s own
hand-built thunks both call `leo_frame_alloc(0)` identically, standing in
for what a compiled function body's prologue already emits). `caller =
tl_frame` on that call reads whatever frame happens to be active on the
executing worker at that moment — a different, unrelated frame chain than
the logical enclosing function's, and that is fine: it is safe *because*
captured free variables are aliased, never re-parented into the do-block's
own frame (this section's own "Captured free variables" paragraph above)
— the block's frame only ever needs to resolve allocations it itself
made, never something living in a caller frame it doesn't share a thread
with. No changes were needed to `memory_local.c` to confirm this — the
existing hierarchical model already handles it correctly by construction,
the same way it already does for `future fn`.

**The closed-variant box is a new "boxed" generic type by §13's own
definition**, exactly like `Promise(T)` was. It exists only when a `do`
block's exit points produce more than one distinct `Result`/`Option`
shape (`docs/labeled-do-design.md` §6); when they don't, `.await()`
yields a plain `Result(T,E)`/`Option(T)` and none of this section applies
beyond the capture/handoff rules above. Its own producer (whichever exit
point actually fired writes the tag + payload, same escape-on-return
mechanics as `Ok`/`Some`/`Err`/`None` already have, per §7) and consumer
(`match`, extended to discriminate on the tag the same way it already
discriminates `Ok` from `Err`) both reuse existing tagged-union codegen —
see `docs/ownership-test-matrix.md` for the concrete producer × consumer
cells this adds and which are covered by a test before the feature is
considered done, per §13's checklist.

---

## 16. Release-at-last-use: freeing a local before its function returns

§2's rule is that a scope owns what it creates and frees it when the scope
ends. For a function's own top-level locals, "the scope ends" has always
meant "the function returns" — even a local that's read once, early, and
never touched again sits alive in the frame's `alloc_list` for the rest of
the function, however long that function is. For most code this is
invisible. For one long function that does real allocation-heavy work
(parse a request, build an intermediate `Array`/`String`, extract what it
needs into a handful of scalars, then keep going for another few hundred
lines) it means memory that is provably garbage stays booked against the
thread's arena until a `return` finally reaches it.

The compiler now closes part of that gap: a top-level local that is
**provably dead** after some statement is freed right there, not carried
to the end of the function. This is an optimisation, not a semantics
change — nothing here is a `try`/`match`/`Option` you can observe;
correct code behaves identically before and after, only the timing of the
underlying `free` moves earlier.

### 16.1 Eligibility (conservative v1)

A candidate is a `VarDecl` directly in the function's own top-level
statement list (not nested inside `match`/`try`/`sync`/a loop body) whose
declared type is pointer-backed (`Array(T)`, `String`, an `interface`
instance, `Option`/`Result` boxes, …) — never `Any`, since `Any`'s real
shape isn't known statically. It must additionally satisfy all of:

1. **Never reassigned anywhere in the function.** A name that's ever the
   target of `=` is left entirely to the existing early-reclamation-on-
   reassignment path (§10, §3 rule 3) — that mechanism already frees the
   *old* value at each reassignment; this feature only adds a release for
   the *final* value at true end-of-life.
2. **Declared exactly once in the whole function.** Leonardo's scoping is
   flat at codegen level (§8) — two `match` arms can each declare a
   variable of the same name and both compile to the same storage slot.
   If a name is declared more than once, "last use" isn't well-defined
   for a single slot, so the candidate is skipped entirely.
3. **Not a bare alias of another already-live binding** (`b = a`, or a
   bare read of an interface field, `b = self.field`) — freeing the
   alias's last use must not free the value out from under whatever it
   was aliasing (§3, §6).
4. **Never passed as an argument or receiver to *any* call anywhere after
   its declaration** — see §16.2; this is the sharp edge that took a real
   bug to find, and the exclusion is deliberately blunt rather than
   trying to reason about what any given callee does with it.

When all four hold, the compiler finds the **true last statement** (by
index, at any nesting depth within the function body) that references the
name, and emits the release immediately after that statement executes —
not at the declaration site, and not merely "the first statement after
declaration that doesn't mention it." A local read once early and again
in the middle of a long function is released after the *later* of the two
reads, never in between.

### 16.2 Why "ever passed to a call" is excluded outright, not reasoned about

A plain `fn`/`local fn` call passes its arguments **by reference** (§9) —
there is no bare-copy syntax at the call site for the existing alias
detector (`local_alias_read_target`, condition 3 above) to see. If the
callee mutates its parameter in place and returns that *same* object, the
caller's binding for the return value aliases the argument, invisibly:

```
fn gen_lcg(result: Array(Int), count: Int, seed: Int) -> Array(Int)
    match count <= 0
        true => result
        false =>
            result.append(seed % 100000)
            return gen_lcg(result, count - 1, seed * 1664525 + 1013904223)

Array(Int): arr = []
Array(Int): filled = gen_lcg(arr, 20000, 12345)   # filled IS arr's object
```

`arr`'s last *textual* reference is the `gen_lcg(arr, ...)` call itself —
nothing later in `run()` mentions the name `arr` again. A last-use
analysis that only looked at textual references would release `arr` right
after that call, while `filled` is silently the same heap object. This
was not a hypothetical: the first implementation of this feature did
exactly that, and a synthetic 100k-element `quicksort` benchmark
(`step_quicksort_100k_elements` in `compiler/src/codegen.rs`'s own test
suite) immediately caught it as a wrong sort order — enough interleaved
allocation between the premature free and the later read to reliably
clobber the freed memory first. A smaller, single-process repro
(`tests/repro_last_use_release_alias.leo`) isolates the same shape
independent of the compiler's internal test harness, per this project's
"keep digging, add a minimal repro" discipline (see `docs/status.md`).

Note the smaller unit test built alongside the fix
(`last_use_release_does_not_fire_across_a_call_that_may_alias_its_argument`)
does *not* independently fail if this exclusion is removed — with no
other allocation between the bad early release and the later read, the
freed chunk happens to still hold the right bytes (allocator luck). The
100k-element case is the one that actually proves the fix matters; the
unit test only proves the *shape* compiles and runs to the expected
answer.

The fix is deliberately blunt: any candidate that is ever an argument or
a method-call receiver, anywhere after its declaration, is excluded from
this optimisation entirely — regardless of what the specific callee does
with it. There is no purity/no-aliasing contract on arbitrary callees to
lean on instead, and inventing one is out of scope for v1.

### 16.3 What's deliberately out of scope for v1

- **Loop-declared locals.** A local declared inside a loop body is
  already handled by early-reclamation-on-reassignment across iterations
  (§10) — a fresh value per iteration is freed at the *next* iteration's
  assignment, not left to accumulate. Release-at-last-use adds nothing
  there and doesn't attempt to analyse loop bodies.
- **Locals declared inside `match`/`try`/`sync` blocks.** Reasoning about
  "last use" across a nested block's own exit paths (which arm, which
  `catch`, whether the block's tail is itself a return) is continuation-
  level analysis this feature does not attempt yet. `match`-bound names
  already have their own narrower mechanism
  (`release_unused_match_binding`, §8) for the "declared in this arm,
  never read in this same arm" case; this feature does not generalise
  that by reuse across arms.
- **Fields and array elements.** Only whole top-level local *variables*
  are candidates. A field's lifetime is governed by its owning instance
  (§6); an array element by the array (§7).

None of these are correctness gaps — they're just cases where the
compiler still holds memory to the end of the function, exactly as it did
before this feature existed. Widening any of them is future work, not a
promise made by v1.

---

## 16. `==`: comparing borrows

`==`/`!=` (docs/leonardo-spec.md "Equality") only **reads** its operands:

- Neither side is consumed, adopted or copied. A named variable is still
  valid and still owned by its scope afterwards; a temporary operand
  (`f() == [1, 2]`) stays owned by the frame that created it, as any
  temporary in an expression does. String temporaries built for the
  comparison (`"a" + x == y`) are released right after it, the same rule
  as every other String BinOp.
- `type`/`interface` values are compared by reading their getter fields
  **in place** (the getter itself is never called): no field is detached,
  adopted or released. Array elements and Option payloads are read
  through the container, borrowed.
- The comparison allocates nothing on the heap. A recursive type tracks
  the pairs being compared on the machine stack (an `alloca` per call),
  so even a cyclic structure costs no allocation.

**Value-pattern arms.** A `== expr` arm in a `match` binds nothing and
only reads the scrutinee, so it never makes a `match` consuming: the
consuming/non-consuming decision of §8 is made by the other arms exactly
as before. The `expr` of the arm is evaluated when the arm is tried, as
an ordinary temporary of the enclosing function. One case differs:
inside `Err(...)` (`Err(== e)`), the Result box of a temporary scrutinee
is not released at the arm, because a later `Err(x)` arm may still read
the payload through it; the frame frees it at teardown.

**Analyses must see pattern expressions.** A variable can be used only
inside a pattern (`match mk(i) / == target => ...`). Every analysis that
walks a `match` scrutinee or an `is` operand — last-use release, closure
capture, transient-use, hand-off, effects — also walks the pattern's
expressions (`MatchStmt::pattern_exprs`, `Pattern::value_exprs`), so
`target` is not released after its "last" use before the match.

