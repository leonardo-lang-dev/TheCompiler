# Leonardo — Memory Architecture

## Bottega: hierarchical frame ownership

Leonardo's memory model is called **Bottega**, after the Renaissance
workshop where Leonardo trained (Verrocchio's). A workshop owned its tools
and materials; an apprentice's finished work passed to the master; when a
commission ended, the shop was cleared for the next. Technically it is
**hierarchical frame ownership**.

Two properties matter most to a developer:

- **Deterministic.** Memory is freed when its owner ends, at a point you
  can read from the source: no collector decides when, no pause, no heap
  that grows until a sweep.
- **Autonomous.** You write no memory code at all: no `free`, no
  `dispose`, no lifetimes or borrows, no ownership annotations. That holds
  across module boundaries too: a value passed to or returned from
  another module, the SDK, or another node needs nothing from either side.
  The compiler decides what to alias, move or clone, and the runtime
  frees it. (Handles to the outside world, such as an open file or
  socket, are still closed through their own API, `f.close()`: that is a
  resource, not memory.)

How it works:

- every allocation belongs to a **frame**, the scope that made it: a
  function call, a `sync` block, a stream, an interface instance (which is
  a frame owner of its own). Frames nest: module → function or stream →
  interface or block → nested interfaces;
- a frame's allocations are freed when the frame ends, deterministically,
  at a point you can read from the source: no garbage collector, no pause,
  no heap that waits for a sweep;
- a value that outlives its frame **moves** to the frame that receives it
  (a return: `leo_ptr_escape` / `leo_ptr_adopt`; a field store into an
  interface instance), and the compiler alone decides what is aliased,
  moved or cloned: the programmer writes no lifetimes, borrows or `free`;
- across machines the same rules hold: a remote call serializes an
  interface's fields and patches the caller's copy on return.

The rules a program can rely on are in `docs/ownership.md`; what follows
is how the runtime implements them.

## Overview

Three independent memory managers, each with a distinct role:

| Manager | File | Scope |
|---|---|---|
| Local | `memory_local.c` | per-frame heap allocations — all dynamic allocations for a running function |
| Global | `memory_global.c` | module-level `static` variables — **node-local only** (each node keeps its own copy; despite the name, `memory_global.c` provides no cluster-wide propagation — `leo_global_notify` is a no-op stub) |
| Stream | `memory_stream.c` | stream data buffers — LIFO ring, independent per stream |

Cluster-wide distributed variables are a separate construct: the `global`
keyword (distinct from `static`), backed by the pluggable Driver Model
(`driver.globalmemory`), not by `memory_global.c` at all. See
`docs/driver-model.md`.

---

## Local Memory — `memory_local.c`

### Backing allocator: jemalloc

All raw heap allocations use **jemalloc** (linked via `-ljemalloc` in `runtime/Makefile`). Leonardo's allocator functions are thin wrappers around the standard `malloc`/`free`/`realloc` calls, which the linker resolves to jemalloc.

`leo_memory_local_init` and `leo_memory_local_shutdown` are no-ops — jemalloc initialises itself. The `page_size` and `page_count` parameters in `leo_config_t` are reserved for future use.

### Frame-based tracking

Every function, lambda, stream, and anonymous block pushes a **frame** on entry and pops it on exit. The frame owns all heap allocations made during its lifetime via a singly-linked `alloc_list`.

```c
typedef struct alloc_entry {
    void               *ptr;
    void              (*free_fn)(void *);  /* type-specific destructor */
    struct alloc_entry *next;
    int                 refcount;  /* only meaningful for interface-field
                                       entries — see leo_interface_field_adopt
                                       / leo_interface_field_release below.
                                       Every other consumer (leo_free,
                                       leo_ptr_release, leo_frame_free_full,
                                       plain leo_malloc, …) ignores it and
                                       frees unconditionally on removal —
                                       correct there since those entries are
                                       always created with refcount == 1 and
                                       nothing else ever increments it. */
} alloc_entry_t;

typedef struct frame_hdr {
    struct frame_hdr *caller;      /* previous frame — hierarchical lookup */
    alloc_entry_t    *alloc_list;  /* head of owned-pointer list       */
    fchunk_t         *save_chunk;  /* arena bump state to restore on pop
                                       (function/block frames only — NULL
                                       for interface frames, see below)   */
    size_t            save_off;
    int               is_block;    /* anonymous-block frame vs fn frame —
                                       see "The shallow search and
                                       is_block" below for why this bit,
                                       not just the struct layout, is
                                       load-bearing */
    size_t            total_size;  /* interface frames under LEO_POISON_FREE
                                       only — the mmap'd region size to
                                       mprotect/munmap at free time; 0
                                       otherwise                          */
} frame_hdr_t;
```

`alloc_entry_t` nodes are **not** individually `malloc`'d/`free`'d per
allocation. A thread-local freelist pool (`g_entry_pool`/`g_entry_pool_n`,
capped at `LEO_ENTRY_POOL_MAX = 4096`) recycles them: `_entry_alloc()` pops
from the pool (falling back to `malloc` only when it's empty) and
`_entry_release()` pushes a freed entry back onto it instead of calling
`free`. This exists because tight build/recurse loops otherwise hit
`malloc`/`free` once per tracked allocation on top of the allocation
itself — a real, measured cost, not a hypothetical one.

Thread-local state:

```c
_Thread_local frame_hdr_t *tl_frame      = NULL;   /* current frame          */
_Thread_local void        *tl_escaped     = NULL;   /* ptr crossing boundary  */
_Thread_local void       (*tl_escaped_fn)(void *) = NULL;  /* its destructor */
```

### Type-aware destructors

Each `alloc_entry_t` carries a `free_fn` pointer:

- Plain allocations (`leo_malloc`) register `free` as the destructor.
- Complex types (`leo_malloc_typed`) register a custom destructor that also frees inner buffers (e.g. `_array_deep_free` for flat arrays, which frees the element data block before the header).

This is the primary extension point: complex data structures self-describe their teardown logic at allocation time.

### API

#### Allocation

```c
/* Allocate size bytes (via jemalloc) and register in current frame's alloc_list.
 * free() is used as the destructor. */
void *leo_malloc(size_t size);

/* Like leo_malloc but registers free_fn as the destructor instead of free().
 * Use for complex types whose inner buffers need custom cleanup. */
void *leo_malloc_typed(size_t size, void (*free_fn)(void *));

/* Resize a tracked pointer: unregisters old, reallocs, re-registers new
 * with the same free_fn. leo_realloc(NULL, n) == leo_malloc(n). */
void *leo_realloc(void *ptr, size_t new_size);

/* Unregister ptr from alloc_list and call its free_fn.
 * Falls back to free() for untracked pointers (global string constants, etc.). */
void  leo_free(void *ptr);
```

#### Frame lifecycle

Frames are strictly LIFO (a callee's frame always pops before its caller's),
so they are **not** individually `malloc`'d. Each thread owns a reusable
chain of bump-allocated chunks (`fchunk_t`, a `next` pointer + `cap` +
flexible-array `buf`), grown on demand and never returned to the OS until
thread exit:

```c
#define FRAME_CHUNK_MIN (256 * 1024)   /* 256KB minimum chunk size */
static _Thread_local fchunk_t *g_arena_head = NULL;  /* first chunk (persistent) */
static _Thread_local fchunk_t *g_cur_chunk  = NULL;  /* current bump chunk       */
static _Thread_local size_t    g_cur_off    = 0;      /* bump offset in g_cur_chunk */
```

`leo_frame_alloc` bump-allocates `sizeof(frame_hdr_t) + layout_size` bytes
(16-byte aligned) from `g_cur_chunk` at `g_cur_off`, advancing to the next
chunk (allocating a fresh one via `malloc` if none exists yet) when the
current chunk doesn't have room. Before bumping, it saves the pre-allocation
`(g_cur_chunk, g_cur_off)` pair into the new frame's own `save_chunk`/
`save_off` fields:

```c
/* Push a new frame.  layout_size = bytes for fixed-offset local variable slots.
 * Bump-allocated from the per-thread chunk arena above — NOT malloc'd per
 * frame. Saves the pre-bump (chunk, offset) into the frame itself so pop
 * can restore it. Sets tl_frame to this frame.  Returns NULL on OOM. */
void *leo_frame_alloc(size_t layout_size);

/* Walk alloc_list calling each entry's free_fn, then restore tl_frame AND
 * the arena's bump state (g_cur_chunk/g_cur_off) from the frame's own
 * save_chunk/save_off — chunks themselves are retained, not freed, for
 * reuse by the next leo_frame_alloc call.  Call on every return path. */
void  leo_frame_free_full(void *frame);

/* Identical to leo_frame_free_full (kept for codegen symmetry). */
void  leo_frame_free_no_reset(void *frame);

/* Return a pointer to a fixed-offset local variable slot within a frame. */
void *leo_frame_ptr(void *frame, size_t offset);
```

Popping a frame therefore never calls `free` on the frame header itself —
it just rewinds the bump pointer. The chunk chain (and the `alloc_entry_t`
freelist pool above) is only actually released at thread exit, by
`leo_local_thread_cleanup()` (called when a scheduler worker or stream
producer thread terminates).

#### Frame lifecycle (compiled code)

```llvm
; entry — layout_size is 0 for almost every function today: see
; "Local Variable Placement" below for why locals no longer need a
; frame-owned slot at all.
%frame = call ptr @leo_frame_alloc(i64 0)

; …function body…

; at every return path (non-ptr return)
call void @leo_frame_free_full(ptr %frame)
ret i64 %result

; at every return path (ptr return)
call void @leo_ptr_escape(ptr %result)
call void @leo_frame_free_full(ptr %frame)
ret ptr %result
```

### What `leo_frame_free_full` frees

```
frame
├── reference slots  (fixed layout — pointers only; no heap, freed with the frame)
└── alloc_list → [ ptr₀, free_fn₀ ] → [ ptr₁, free_fn₁ ] → … → NULL
                       ↑
                   each free_fn is called in order; alloc_entry nodes themselves
                   are returned to the thread-local freelist pool (_entry_release),
                   not individually free()'d, after the destructor runs
```

The frame's own bump offset is then rewound (arena reclaim — see "Frame
lifecycle" above), not `free`'d. This eliminates all temporary leaks
without requiring explicit `leo_free` calls for every intermediate value.

---

## Local Variable Placement

Local variables are placed by tier, so the LLVM optimiser can keep what it can in
registers and only the heap holds what must outlive a single call.

| Tier | Leonardo types | Slot location | Pointed-to value |
|---|---|---|---|
| **Flat scalar** | `Int` `Float` `Bool` `Byte` | LLVM `alloca` (machine stack) | — (the slot *is* the value) |
| **Reference** | `String` `Array` `interface` `Option` `Result` `Stream` `fn` | LLVM `alloca` (machine stack) | heap |

**Every local is an `alloca`.** A local is emitted as an entry-block `alloca`
(`%x.addr`), zero-initialised to match the old frame-slot semantics
(`leo_frame_alloc` memsets to 0, so a declaration without an initializer reads as
0 / null). Because the `alloca` is a plain stack slot with no address-taken uses,
LLVM's `mem2reg`/SROA promotes it to an SSA register under `-O2`. This replaces
the previous scheme where every local went through an opaque
`leo_frame_ptr(frame, offset)` call that `mem2reg` could not see through.

- **Flat scalars** (the value itself) land in a register — loop counters and
  arithmetic temporaries no longer touch memory.
- **Reference locals** hold a *pointer*; putting that pointer in a register lets
  the optimiser hoist loop-invariant loads *through* it (e.g. an array handle's
  `head`/`index`/`cur_index` in a `get`-heavy loop) out of the loop — impossible
  when the handle was reloaded via `leo_frame_ptr` every iteration.

Only the *slot* moves to the stack; the pointed-to heap value and its ownership
ledger are unchanged. The frame still exists for the `alloc_list` (and
escape/adopt), but no variable lives in it — its layout size is 0. The slot
placement of the heap *value* (arena vs heap) is the separate escape-analysis
work: a value proven not to escape can come from the frame arena; an escaping
value keeps today's heap + zero-copy ownership move
(`leo_ptr_escape`/`leo_ptr_adopt`).

---

## Ownership Transfer at Function Boundaries

Every heap pointer is owned by exactly one frame's `alloc_list` at any time. When a pointer value crosses a function boundary (returned from a callee), ownership must be explicitly transferred.

### `leo_ptr_escape` — callee side

```c
void leo_ptr_escape(void *ptr);
```

Removes `ptr` from the current frame's `alloc_list` (without freeing it) and saves it in the thread-local `tl_escaped` / `tl_escaped_fn`. The callee's frame no longer owns the pointer.

For global string constants (never registered in any `alloc_list`), clears the thread-locals so the caller will not accidentally adopt them.

### `leo_ptr_adopt` — caller side

```c
void leo_ptr_adopt(void *ptr);
```

If `ptr == tl_escaped`, re-registers the pointer (with its saved `free_fn`) in the caller's `alloc_list`. The caller's frame now owns it. Clears the thread-locals.

The guard `ptr == tl_escaped` prevents accidental adoption of unrelated pointers.

### `leo_ptr_release` — in-frame explicit free

```c
void leo_ptr_release(void *ptr);
```

Removes `ptr` from the current frame's `alloc_list` and calls its `free_fn` immediately. Safe to call on global constants or untracked pointers (no-op). Used when overwriting a `String` variable in a loop to avoid accumulating stale allocations.

### Codegen contract

| Site | Action |
|---|---|
| After `leo_malloc` / `leo_malloc_typed` (inside C runtime fns) | *nothing* — already registered by `leo_malloc` inside the C fn |
| Before `ret ptr` in a Leonardo fn | `leo_ptr_escape(return_val)` |
| After receiving a ptr from another Leonardo fn | `leo_ptr_adopt(result)` |
| At all return paths | `leo_frame_free_full(frame)` |
| Overwriting a `String` slot in a loop | `leo_ptr_release(old_ptr)` before assignment |

C runtime functions (`leo_str_concat`, `leo_array_new`, `leo_array_concat`, etc.) call `leo_malloc` / `leo_malloc_typed` internally — the allocation is registered in the current frame automatically. No explicit `leo_ptr_adopt` is needed for C-origin pointers.

### Other ownership/frame primitives

Beyond `leo_ptr_escape`/`leo_ptr_adopt`/`leo_ptr_release` above:

| Function | Purpose |
|---|---|
| `leo_ptr_detach(ptr)` | Permanently detaches `ptr` from whatever frame owns it, without touching `tl_escaped`/`tl_escaped_fn`. Used when boxing a heap pointer as an `Option`/`Result` payload (`gen_ok`/`gen_err`/`gen_some`) — the outer box travels through `leo_ptr_escape`/`leo_ptr_adopt`, but that single-slot mechanism can't also carry the nested payload pointer across the same boundary. |
| `leo_ptr_detach_checked(ptr)` | Like `leo_ptr_detach`, but returns whether `ptr` was actually frame-owned. Used by `gen_some`/`gen_ok`/`gen_err` to distinguish a genuinely frame-owned value from a *borrowed* alias (e.g. `arr.get(i)`, owned by the array's own internal bookkeeping, never the per-frame `alloc_list`) — boxing a borrowed alias and blindly re-attaching it later would double-own it. |
| `leo_ptr_reattach_deep(ptr)` | Unboxing counterpart to `leo_box_adopt_payload` (below): takes `ptr` back out of whatever currently owns it (found via the same deep walk) and re-registers it in the *current* frame with its original destructor. No-op if the payload isn't owned anywhere the walk can see (the borrowed-alias case). |
| `leo_ptr_shallow_clone(ptr)` | Mallocs a fresh block of the *same* size (queried from the allocator, or the poison-mode header) and byte-copies `ptr`'s contents, then escapes it for the caller to adopt. Used exclusively for cloning a closure (`Fn`-typed field/value) at a generic clone site, where the true capture-count/byte-size is erased from static type information — safe because a closure struct is immutable once built. |
| `leo_frame_current()` | Returns the calling thread's innermost active frame (`tl_frame`). Used by the exception mechanism to snapshot "the frame owning this try/catch" before a `raise`/`longjmp` crosses function boundaries underneath it. |
| `leo_frame_unwind_to(target)` | Walks `tl_frame` up through `->caller`, freeing every frame strictly between the current one and `target` (never `target` itself). Used by `leo_exc_pop` (`exception.c`) after a `raise` unwinds one or more nested calls — without it, `tl_frame` is left pointing at an orphaned frame nobody will ever pop, and every allocation after the `catch` gets silently mistracked into it (a real, Valgrind-confirmed leak). |
| `leo_frame_take(ptr)` | Removes `ptr` from the current frame's `alloc_list` (shallow search only) and returns its `free_fn`, without touching `tl_escaped`. |
| `leo_frame_take_deep(ptr)` | Like `leo_frame_take`, but via the deep walk (`_frame_unregister_deep`) that also searches caller frames and nested interface instances — see "Interface hierarchical frame ownership" below for why the deep walk exists. |

### The shallow search and `is_block`

`leo_ptr_detach`/`leo_ptr_detach_checked`/`leo_frame_take`/`leo_ptr_release`
above are all **shallow**: `_frame_unregister` (`memory_local.c`) starts at
`tl_frame`, searches its `alloc_list`, and — this is the part that's easy
to miss — only continues into `->caller` if the CURRENT frame's `is_block`
is set. The moment it hits a frame with `is_block == 0`, it stops, whether
or not it found `ptr`. This bound exists on purpose (an anonymous `sync`
block's own frame must be transparent to a `return` escaping through it,
but the search must never wander past the enclosing FUNCTION frame into a
caller's — see `_frame_unregister`'s own doc comment for the O(call-depth)
cost that would otherwise reintroduce), and it's correct for every
ordinary local variable/block nesting shape.

It stops being correct the moment codegen pushes a **plain, non-block
scratch frame** — `leo_frame_alloc(i64 0)`, not `leo_block_frame_alloc()`
— purely as a landing pad for a shallow-search primitive, expecting the
search to see past it into the real frame underneath. It won't: the
scratch frame's own `alloc_list` is empty, `is_block` is 0, so the search
reports "not found" immediately and never reaches `->caller` at all — a
silent no-op, not a crash, which is exactly why this class of bug survives
undetected until something downstream double-frees or reads a value that
was never actually detached. Found exactly this way in `gen_raise_
arg_encode` (`compiler/src/codegen.rs`): a `raise ExcName(temporary)`
crossing into a different function's `catch` pushed a plain scratch frame
so `leo_ptr_adopt`/`leo_ptr_detach_checked` had somewhere to operate
without touching `self.frame_var` — the detach silently never found the
raised temporary in the real (caller) frame, so it stayed registered
there and got freed by ordinary frame teardown during `leo_exc_pop`'s
unwind, out from under the thread-local slot the `catch` clause still
read from. Fixed by using `leo_block_frame_alloc()` for the scratch frame
instead (`is_block == 1`), so the shallow search correctly continues one
level up. See `docs/ownership.md`'s §9c "sixth bug" entry, `docs/
ownership-test-matrix.md`, and `docs/status.md` for the full writeup —
this note exists so the next scratch-frame-for-a-shallow-primitive site
doesn't rediscover the same gap.

**Rule of thumb**: any throwaway frame pushed only so a shallow-search
primitive has somewhere to run — never to actually own new allocations —
must be `leo_block_frame_alloc()`, not plain `leo_frame_alloc`, unless the
call site can prove the value it's searching for was allocated in that
SAME scratch frame (never true when the value already existed before the
scratch frame was pushed).

---

## Interface hierarchical frame ownership — `leo_interface_alloc` / `leo_interface_field_adopt`

Every `type`/`interface` instance is itself a frame owner, in the same
hierarchical model as a function or anonymous block:
`module → fn/stream → interface-or-anonymous-block → nested interfaces`.
Unlike a function/block frame, an interface instance does **not** follow
LIFO discipline — it can be returned, appended into an array, or stored as
a field, all of which let it outlive the frame that constructed it. So it
is **individually `malloc`'d** (or, under `LEO_POISON_FREE`, individually
`mmap`'d) rather than bump-allocated from the per-thread arena described
above — freeing one out of LIFO order there would corrupt `g_cur_chunk`/
`g_cur_off` for whatever function/block frame is genuinely still active.

```c
void *leo_interface_alloc(size_t fields_size);
void  leo_interface_free(void *self_ptr);
```

`leo_interface_alloc` sets `caller = tl_frame` purely for hierarchical
lookup (the deep-search primitives below walk through it) — it does
**not** touch `tl_frame` itself, since an interface instance is not a
function-call frame the ordinary escape/adopt/pop protocol applies to.

Two genuinely different paths touch an interface instance's own
`alloc_list`, and they are **not symmetric**:

- **Constructor time (`gen_constructor_call`).** Every pointer-typed
  constructor argument is `leo_ptr_detach`'d — never adopted/tracked by
  the new instance. This is necessary because the *same* value can be
  passed as an argument to *many* sibling instances (e.g. a `Match`
  interface built thousands of times inside one `find_all`, all sharing
  the same `source: s`) — a real adopt would "win" for the first instance
  and leave every other instance holding an untracked alias, dangling the
  moment the first instance is torn down. This was a real use-after-free,
  found with ASan.
- **Field reassignment (`try_store_interface_field`).** Uses
  `leo_interface_field_adopt`/`leo_interface_field_release`, *with*
  refcounting on `alloc_entry_t`:

  ```c
  void leo_interface_field_adopt(void *self_ptr, void *val);
  void leo_interface_field_release(void *self_ptr, void *old_val);
  ```

  Safe here because the aliasing this needs to handle is limited to
  fields of the **same** instance — e.g. `self.a = self.b`, the shape
  `core.regex`'s Pike-VM round (`work_clist_pc = work_nlist_pc`) actually
  hits. `leo_interface_field_adopt` bumps the existing entry's `refcount`
  when `val` is already self-owned (a sibling-field alias) instead of
  no-op'ing; `leo_interface_field_release` decrements on removal and only
  actually frees at `refcount == 0`. Both use the *deep* walk
  (`_frame_unregister_deep`) when `val`/`old_val` isn't already in
  `self_ptr`'s own `alloc_list` — a value moved from one interface's own
  frame into another's at construction time (a field, not a fresh
  temporary) is very often owned several frames up the caller chain, or
  even inside a *different* interface instance's own frame, which the
  plain shallow search cannot see.

The deep search (`_frame_unregister_deep`, walking every caller frame and
recursing into every registered interface instance) is the one gated by a
producer/consumer shape check at the call sites above it in the compiler —
see `docs/ownership-test-matrix.md` for exactly which producer shapes are
safe to feed it and why.

### `leo_box_adopt_payload` — Option/Result/Promise box construction

```c
int leo_box_adopt_payload(void *box_self, void *payload);
```

An `Option`/`Result`/`Promise` box is itself a hierarchical frame owner —
allocated via `leo_interface_alloc(16)` and torn down via
`leo_interface_free`, exactly like an `interface` instance. This is the
**deep-search** primitive that lets e.g. `Ok(r.value)` leave its
function as a self-contained value: `payload` is deep-transferred out of
whatever frame or instance currently owns it and into the box's own
ledger, so the box carries the whole owned subtree through escape/adopt.
Returns `1` when ownership was actually taken (the deep walk found
`payload` frame- or instance-owned), `0` when `payload` is a borrowed
alias the box must **not** own (e.g. `Some(arr.get(i))` — array elements
are deliberately outside the walk — or a global constant). The result
feeds the box's tag byte, read back by `leo_ptr_reattach_deep` (above) at
unboxing time to decide whether re-attaching the payload is safe.

---

## `LEO_POISON_FREE` — guard-page use-after-free detector

An opt-in, zero-cost-when-unset debugging mode (`_poison_free_enabled()`,
checked once via `getenv("LEO_POISON_FREE")`) used as the primary
first-line-of-defense tool for validating ownership-sensitive changes —
every use-after-free bug found in this codebase so far went through
`leo_interface_alloc`/`leo_interface_free` or plain `leo_malloc`, making
this a high-value place to catch the bug class on every ordinary test run,
not just during an occasional (thorough but slow) `valgrind` sweep
(`tests/valgrind_sweep.sh`, still run periodically for unconditional
coverage regardless of timing).

Mechanism: instead of a plain `malloc`/`free`, when enabled, the allocator
`mmap`s (page-rounded) a block and, at free time, `mprotect(PROT_NONE)`s
the whole region instead of releasing it — any subsequent read or write
through a dangling pointer faults immediately and deterministically (a
hard `SIGSEGV` pinpointing the exact faulting instruction) instead of
relying on a test's own assertions happening to notice corrupted content.
A bounded thread-local **quarantine ring** (`g_quarantine`, capacity
`LEO_POISON_FREE_QUARANTINE` env var, default 256) delays the real reclaim
(`munmap`) so the "still mapped but inaccessible" window is wide enough to
catch the realistic case — a UAF read shortly after frame teardown, the
actual shape of every bug found so far. A UAF read that happens after the
quarantine window has been evicted will not be caught.

`leo_malloc`, `leo_interface_alloc`, `leo_realloc`, and `leo_free` all
branch on `_poison_free_enabled()`:

- `leo_interface_alloc` maps the whole `frame_hdr_t` + fields region
  directly (its `total_size` field records the mapped size for
  `leo_interface_free` to `mprotect`/`munmap` later).
- `leo_malloc` prefixes a small `malloc_poison_hdr_t` header (padded to 16
  bytes) ahead of the payload, since a plain `leo_malloc` block has no
  adjacent frame header to stash the mapped size in — deliberately scoped
  to *plain* `leo_malloc` only, not `leo_malloc_typed` (arbitrary
  caller-supplied destructors) and not `Array(T)`'s bitmap slab allocator
  (`leo_arena.c` — architecturally incompatible, since `mprotect` is
  page-granular and that allocator packs many independently-freed slots
  per page).
- `leo_realloc` and `leo_free` recognize a poison-mode block by its
  registered `free_fn` (`_poison_free_leo_malloc`) and quarantine-poison
  it the same way instead of calling libc's `realloc`/`free` on it.

---

## Global Memory — `memory_global.c`

Single-writer thread (Redis-style command log) for module-level `static` variables. Uses system `malloc` for its own internal structures — completely independent of the local arena.

```
Commands:  Add | Update | Get | Notify
Reads:     always from local cache (no network round-trip)
Notify:    propagates updated value to all cluster nodes
```

```c
int  leo_memory_global_init(void);
void leo_memory_global_shutdown(void);
int  leo_global_add(const char *name, const void *value, size_t size);
int  leo_global_update(const char *name, const void *value, size_t size);
int  leo_global_get(const char *name, void *out_buf, size_t buf_size);
void leo_global_notify(const char *name);
```

**Lifecycle for a `static` variable:**

```
Bootstrap  → leo_global_add (writer thread initialises all statics)
             leo_global_notify (all nodes populate local caches)
Read       → leo_global_get (served from local cache — zero network)
Write      → leo_global_update → leo_global_notify (propagates to all nodes)
Node joins → Get for each static → cache populated; Notify keeps it current
```

`static` variables live for the program's entire lifetime — there is no delete command.

---

## Stream Memory — `memory_stream.c`

Each stream owns a dedicated ring-buffer data buffer, plain `malloc`'d at
creation (not via the frame-tracked `leo_malloc_typed`/`alloc_list`
mechanism above — a stream is a process-wide, registry-tracked object with
its own independent lifecycle, not owned by any single frame).

- The **producer** writes via `leo_stream_push`. Elements are **copied**
  into the buffer.
- The buffer is **LIFO when full** — slow consumers lose old (not new)
  data; the producer never blocks.
- **Cursor reads copy out** into a caller-supplied buffer — **not**
  zero-copy. (An earlier version of this document described cursor reads
  as returning a zero-copy pointer into the buffer; that was never
  accurate for the real implementation — see `leo_cursor_read` below.)
- **Buffered values are freed behind the slowest cursor** (0.7.5): each
  stream tracks its live cursors, and once every cursor has read past a
  pointer-typed value, the value is freed (one step late, so the value a
  cursor just returned stays valid until its next read) instead of waiting
  for the slot to be overwritten. Every cursor is freed by
  `leo_cursor_release`, which removes it from that list; codegen registers
  each cursor with it, never with a bare `free`.
- **When an inline stream is freed** (0.7.5): `stream s(T) ... body`
  inside a function creates a new stream on every call. When codegen can
  prove the handle stays in its scope (`inline_stream_stays_local`: the
  name is only started, at most once and not in a `loop`, subscribed and
  paused; never returned, passed, stored, rebound, or captured by a
  lambda, another stream or a `do` block), it marks the stream inline and
  registers it in the declaring frame with `leo_stream_scope_release`. The
  stream is then freed when the last of three things happens: that frame
  tears down, the producer exits (`leo_stream_producer_finished`, from
  every producer exit), the last cursor is released. A stream that is
  never started counts as finished. Any other inline stream stays alive
  for the rest of the process, as before: a stream handed to C
  (`net.tcp`'s `serve`) is started and pushed to by the runtime long after
  the frame is gone. The registry keeps every stream reachable, so a leaked
  stream is invisible to valgrind and ASan; `leo_stream_registry_count()`
  is how tests observe it.

```c
/* Create a stream. capacity is in elements (0 defaults to 1024). */
leo_stream_t *leo_stream_create(const char *name, size_t element_size, size_t capacity);
void          leo_stream_destroy(leo_stream_t *s);

/* Push data (element_size bytes, copied into the ring buffer). dtor, if
 * non-NULL, is called on the OLD value occupying the overwritten slot (LIFO
 * policy) and — for a pointer-typed element — on the pushed value itself
 * when it's later overwritten or the stream is destroyed. Added to fix a
 * real ownership bug: without a per-element destructor, a producer's frame
 * teardown could free a pointer-typed stream element before a consumer had
 * read it. Returns -1 if the stream isn't STREAM_RUNNING. */
int  leo_stream_push(leo_stream_t *s, const void *data, void (*dtor)(void *));

leo_cursor_t *leo_stream_subscribe(leo_stream_t *s);
leo_cursor_t *leo_cursor_clone(leo_cursor_t *cur);

/* Copies one element into out_buf (caller-owned, element_size bytes).
 * Returns false on stream close (no more data will ever arrive) — blocks
 * until data is available otherwise. NOT zero-copy. */
bool leo_cursor_read(leo_cursor_t *cur, void *out_buf);

/* Same as leo_cursor_read, but bounded by timeout_ms; *out_timed_out is
 * set true only if the deadline elapsed with no data and the stream is
 * still open. */
bool leo_cursor_read_timeout(leo_cursor_t *cur, void *out_buf,
                              int64_t timeout_ms, bool *out_timed_out);

int  leo_stream_start(leo_stream_t *s);
int  leo_stream_pause(leo_stream_t *s);
int  leo_stream_close(leo_stream_t *s);

/* Eagerly subscribes a cursor at the current write head and stashes it for
 * the NEXT leo_stream_subscribe() call to pick up — closes a
 * subscribe-after-push race when the eventual subscriber runs on a
 * separate thread the caller can't synchronously wait for. */
leo_cursor_t *leo_stream_prime_cursor(leo_stream_t *s);
void          leo_stream_discard_primed_cursor(leo_stream_t *s);

/* Backlog (in elements) relative to the first-subscribed cursor, and the
 * ring buffer's fixed element capacity — used by runtime/io_reactor.c to
 * gate recv() draining against backpressure. */
size_t leo_stream_backlog(leo_stream_t *s);
size_t leo_stream_capacity(leo_stream_t *s);

/* Runs producer_fn(ctx) on a dedicated, detached thread — the mechanism
 * behind both `stream` declarations' producer bodies and driver.network's
 * accept-reactor dispatch (io_reactor.c). */
int  leo_stream_spawn_producer(void *(*producer_fn)(void *ctx), void *ctx);
```

---

## API Summary

```c
/* jemalloc-backed allocation (memory_local.c) */
void *leo_malloc(size_t size);
void *leo_malloc_typed(size_t size, void (*free_fn)(void *));
void *leo_realloc(void *ptr, size_t new_size);
void  leo_free(void *ptr);
void *leo_ptr_shallow_clone(void *ptr);

/* Frame management — bump-allocated from a per-thread chunk arena */
void *leo_frame_alloc(size_t layout_size);
void  leo_frame_free_full(void *frame);
void  leo_frame_free_no_reset(void *frame);
void *leo_frame_ptr(void *frame, size_t offset);
void *leo_frame_current(void);
void  leo_frame_unwind_to(void *target);
void  leo_local_thread_cleanup(void);

/* Ownership transfer */
void  leo_ptr_escape(void *ptr);
void  leo_ptr_adopt(void *ptr);
void  leo_ptr_release(void *ptr);
void  leo_ptr_detach(void *ptr);
int   leo_ptr_detach_checked(void *ptr);
void  leo_ptr_reattach_deep(void *ptr);
void (*leo_frame_take(void *ptr))(void *);
void (*leo_frame_take_deep(void *ptr))(void *);

/* Interface hierarchical frame ownership */
void *leo_interface_alloc(size_t fields_size);
void  leo_interface_free(void *self_ptr);
void  leo_interface_field_adopt(void *self_ptr, void *val);
void  leo_interface_field_release(void *self_ptr, void *old_val);
int   leo_box_adopt_payload(void *box_self, void *payload);

/* Global memory (memory_global.c) — node-local; NOT cluster-wide (see
 * "Overview" above and docs/driver-model.md for the real cluster-wide path) */
int   leo_memory_global_init(void);
void  leo_memory_global_shutdown(void);
int   leo_global_add(const char *name, const void *value, size_t size);
int   leo_global_update(const char *name, const void *value, size_t size);
int   leo_global_get(const char *name, void *out_buf, size_t buf_size);
void  leo_global_notify(const char *name);

/* Stream memory (memory_stream.c) */
leo_stream_t *leo_stream_create(const char *name, size_t element_size, size_t capacity);
void          leo_stream_destroy(leo_stream_t *s);
int           leo_stream_push(leo_stream_t *s, const void *data, void (*dtor)(void *));
leo_cursor_t *leo_stream_subscribe(leo_stream_t *s);
leo_cursor_t *leo_cursor_clone(leo_cursor_t *cur);
bool          leo_cursor_read(leo_cursor_t *cur, void *out_buf);
bool          leo_cursor_read_timeout(leo_cursor_t *cur, void *out_buf, int64_t timeout_ms, bool *out_timed_out);
int           leo_stream_start(leo_stream_t *s);
int           leo_stream_pause(leo_stream_t *s);
int           leo_stream_close(leo_stream_t *s);
```
