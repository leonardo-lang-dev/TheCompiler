# Fault recovery — guide for application engineers

**Status:** describes behaviour that is **partly built**. Built so far:
epics A (§3), B (§4–§6) and C (§7, the detection of §10, and the first
part of §8). The journal and the leases (epics D and E) are not built
yet. Each section says which epic of `docs/checkpoint-plan.md` delivers
it, and whether it is built. Names
marked *provisional* (an API function, the `Trail` type's exact shape, an
exception's name) are fixed when their epic is built; the mechanics are
not expected to change. The reasoning behind every rule is in
`docs/checkpoint-design.md`.

This guide answers one question: **what happens to my code when a node
of the cluster dies or becomes unreachable, and what, if anything, do I
have to write about it?**

---

## 1. The short version

- A call to a default `fn` may run on another node. That node can die
  while your code waits for the answer.
- **If the function can't have touched the world** (it only computes),
  the runtime simply runs it again elsewhere. You write nothing, and you
  don't notice anything except a few seconds of delay.
- **If the function may have touched the world** (it wrote to a database,
  sent a request, charged a card), the runtime will not run it again
  behind your back: it could do the work twice. Instead, the call ends
  with an outcome, `charge.Interrupted(trail)`, which means **the runtime
  can't recover this call by itself**. The trail says how far the lost
  run got.
- You can handle that outcome right where you make the call, with `bail`
  arms. If you don't, it travels up to your caller like an error, until
  someone handles it.
- If the lost call had in fact finished and only its answer was lost, you
  get its result normally.

```
                     node running the call dies
                                │
              ┌─────────────────┴──────────────────┐
     can't have touched the world         may have touched the world
              │                                    │
   run again elsewhere, silently      ┌────────────┴────────────┐
                                  finished                not finished
                                      │                        │
                         result returned normally   charge.Interrupted(trail)
```

---

## 2. What can and can't be lost

Only a call that actually runs on **another node** can lose its answer
while you keep running. Everything else fails together with your code:

| You call | Where it runs | Can it be lost on its own? |
|---|---|---|
| a `sync fn` | your thread | no |
| a `local fn` | your node | no |
| a default `fn` the scheduler keeps on your node | your node | no |
| a default `fn` the scheduler sends to a peer | another node | **yes** |

Whether a default `fn` runs locally or remotely is decided by the
scheduler at runtime, from load. Your code is the same either way; the
rules below only come into play when the call was remote and its node
was lost.

---

## 3. "Touches the world": the one thing the compiler decides for you

*(Delivered by epic A: built. `compiler/src/world.rs`; the rule and its
audit are in design §7 and §7.1.)*

For every function, the compiler works out one fact: **can this function,
directly or through anything it calls, touch the world?** It decides this
strictly. A function touches the world if anything it can reach:

- does I/O of any kind: network, files, processes, **including reads**,
  including `Time.now` and `Random`;
- calls a driver, or reads or writes a `global` variable;
- reads or writes a `static` variable;
- calls an `extern fn` not known to be pure (any third-party C library);
- publishes to or reads from a stream.

It doesn't matter how deeply the I/O is wrapped: a function calling a
helper that calls `net.http.post` touches the world.

**The one exemption: console output.** `print`, `println`, `eprint` and
`eprintln` (from `io.console`) don't count. If a function is run again,
its console lines may simply appear twice. `read_line` does count (it
consumes input), and so does any other kind of logging: a log written to
a file, a socket or a logging service touches the world.

```
fn price(order: Order) -> Float          # pure: computes only
    println("pricing " + order.id)       # console output: exempt
    return order.qty * 9.90

fn price_now(order: Order) -> Float      # touches the world: reads the clock
    Int: t = Time.leo_time_monotonic_millis()
    return discount_at(t) * order.qty

fn reserve_stock(order: Order) -> Result(Reservation)   # errors: StockError
    return db.insert_reservation(order)  # touches the world: network I/O
```

**Functions you pass as values.**

- A lambda or a named function passed directly is analysed like any other
  code: `items.map(fn(x) => x * 2)` stays pure.
- A function that calls a function parameter takes on what its argument
  does: `apply(double, 3)` is pure, `apply(send_email, 3)` touches the
  world.
- A function stored in a field of an `interface` or a `type` (like the
  hash function `HashMap` keeps) is followed through **every** value any
  code stores into that field: calling the field is pure only if all of
  them are.
- A function value whose origin the compiler can't see (taken from an
  array, returned by another call) counts as touching the world.

**Traits and generics.** A method called on a generic type parameter
(`item.area()` inside `Holder(T)`), or through a module-private trait,
counts as every method with that name in the program: pure only if all of
them are. A call through a `public` trait counts as touching the world,
because another package can add an implementation the compiler never
saw.

**Checking what the compiler decided:**

```
$ leonardo-c check shop.leo --effects
shop.price       pure
shop.apply       pure, unless the function passed as f touches the world
shop.price_now   touches the world   shop.price_now → runtime.core.ffi.Time.leo_time_monotonic_millis
shop.checkout    touches the world   shop.checkout → shop.reserve_stock → db.client.query → ... → runtime.core.ffi.Tls.leo_tls_send
No errors found.
```

- `--effects` lists default `fn`s and interface methods; `--effects=all`
  adds `sync` and `local` functions.
- When the cause is something the compiler can't see into, the path ends
  with the reason and its line, e.g. `(method '.value' dispatched through
  public trait 'Metric', line 42)`.
- The same line appears when you hover over a function in the editor.

**Across packages.** The answer is recorded in every package you build.
When your app runs with a *different* build of a dependency (a newer SDK,
a hot-deployed module), the runtime recombines the answers: if a function
you call now touches the world, so does yours, without rebuilding.

**`do` blocks may not block, even indirectly.** The same analysis follows
calls out of a `do` block: if anything the block calls can block the
thread (network, files, processes, `sleep`, reading stdin, waiting on a
remote call), the build fails with E041 and the path to it:

```
Error [E041] — 'do worker' can block its thread through what it calls: app.helper → app.nap → runtime.core.ffi.Time.leo_sleep_millis
```

`leonardo-c check <file> --effects=do-blocks` lists every `do` block and
whether it blocks.

When in doubt the compiler says "touches the world", never "pure": being
wrong in that direction costs an `Interrupted` you have to handle; being
wrong the other way could run a payment twice.

---

## 4. Handling an interrupted call where you make it

*(Delivered by epic B.)*

Every default `fn` that touches the world has an outcome, generated by
the compiler: `charge.Interrupted(trail)`. You handle it with an arm
under `bail`:

```
fn checkout(order: Order) -> Result(Receipt)   # errors: CheckoutError
    Float: p = price(order) bail to_checkout_error
    Reservation: r = reserve_stock(order) bail to_checkout_error
    Receipt: rc = charge(order.card, p) bail to_checkout_error
        charge.Interrupted(trail) => reconcile_charge(order.id, trail)
    return Ok(rc)
```

Reading the `charge` line:

- `bail to_checkout_error` is today's `bail`: if `charge` *answered*
  with its own error, `checkout` returns
  `Err(to_checkout_error(e))`. (`to_checkout_error` is an ordinary
  function of yours turning the callee's error into a `CheckoutError`.)
- The arm runs only if `charge`'s node was lost and the runtime couldn't
  recover the call. The arm **doesn't exit** `checkout`: its value (a
  `Receipt`) becomes `rc`, and `checkout` carries on.
- `reconcile_charge` is your business logic: ask the payment provider
  whether the order was charged, fetch the receipt if it was, charge
  again if it wasn't (see §9 for the key that makes this safe).

`trail` is a `Trail` from `core.fault` (§6); the module imports
`core.fault` by itself as soon as an arm binds a trail. Write
`charge.Interrupted(_)` when you don't need it.

Rules the compiler enforces:

- An arm produces exactly the call's value type (`Receipt` here): E033.
- You can't write an arm on a call that can't be interrupted: a `sync` or
  `local` call, or a call to a function that never touches the world
  (E052). `price` above has no arm, and can't have one.
- You can only name the outcome of the function you're calling (E053),
  once (E054).
- The arm goes on the lines under a `bail` that ends its statement. It
  can't be written inside brackets, such as the arguments of a call or a
  one-line lambda passed to `map`. Use a variable, a block lambda or a
  helper function there.

**A function returning a plain value.** `bail` with arms and no mapper:

```
fn charge_simple(card: Card, amount: Float) -> Receipt
    ...

Receipt: rc = charge_simple(order.card, p) bail
    charge_simple.Interrupted(trail) => reconcile_charge(order.id, trail)
```

**A `future fn`.** The arms go where you read the result:

```
Promise(Receipt): pr = charge_async(order.card, p)
...
Receipt: rc = pr.await() bail to_checkout_error
    charge_async.Interrupted(trail) => reconcile_charge(order.id, trail)
```

---

## 5. Not handling it: the outcome travels up

*(Delivered by epic B.)*

Arms are never required. Without one, an interrupted call behaves like a
bare `bail`: the enclosing function returns the outcome as an error, and
your caller gets it.

```
fn checkout(order: Order) -> Result(Receipt)   # errors: CheckoutError
    Float: p = price(order) bail to_checkout_error
    Reservation: r = reserve_stock(order) bail to_checkout_error     # no arm
    Receipt: rc = charge(order.card, p) bail to_checkout_error       # no arm
    return Ok(rc)
```

If `charge` is interrupted, `checkout` returns
`Err(charge.Interrupted(trail))`, alongside its own `CheckoutError`. A
caller in the same module matches it like any error, by that name:

```
fn retry_later(order: Order) -> Bool
    match checkout(order)
        Ok(r: Receipt)                  => false
        Err(charge.Interrupted(t))      => true       # same module: the inner name
        Err(e: CheckoutError)           => false
```

A caller in another module, say an HTTP handler importing `shop`, sees a
different name:

```
fn handle_order(req: Request) -> Response
    match shop.checkout(req.order)
        Ok(r: Receipt)                       => respond(200, r)
        Err(shop.checkout.Interrupted(t))    => respond(503, "order state uncertain, reconciling")
        Err(e: CheckoutError)                => respond(422, e.message)
```

Note the arm says `checkout.Interrupted`, not `charge.Interrupted`.
That's the next rule.

`Err(e)` and `Err(e: CheckoutError)` never match an outcome: only an
`Interrupted` arm, or `_`, does. An outcome no arm matches keeps
travelling.

**Crossing a module boundary.** When an outcome leaves a `public`
function, it is renamed as that function's own outcome. Callers in other
modules only ever see `checkout.Interrupted`, never the names of
`checkout`'s internal functions, so renaming `charge` breaks nobody. No
detail is lost: the trail starts at `checkout` and contains the path
down to `charge`.

**Nowhere to travel to.** If the enclosing function doesn't return a
`Result` (for example `main`), and there is no arm, an interrupted call
stops the task, the way an unhandled `raise` does today, but with a
message saying which call was lost and how far it got. There is no
compile-time warning for this: it would fire on almost every program.
To review these places, ask for the list:

```
leonardo-c check --effects shop.leo
...
aborts if interrupted (no arm, no Result to travel in):
  shop.leo:42  main → charge
```

**You don't have to mention the outcome in your signature.** `checkout`
is declared `-> Result(Receipt)` (its own errors are `CheckoutError`s) and can also return
`checkout.Interrupted`. The compiler knows, because `checkout` is a
default `fn` that touches the world; the editor shows "can be
interrupted" on hover.

---

## 6. Reading a trail

*(The `Trail` type is in `core.fault` (epic B). With the journal (epic D)
running, a trail holds the lost call and the tasks under it, as in the
example below. Without a journal driver, it holds one step, the
interrupted call `lost`, plus one step per module boundary it crossed.)*

`Trail` gives you `steps()` (each a `TrailStep(name, occurrence, state,
depth)`, parents before children), `root()`, `lost()`, `running()`,
`len()` and `describe()`, the indented text shown below.

A trail is a small tree of the tasks the lost call started, each with a
state:

| State | Meaning |
|---|---|
| **done** | it finished |
| **running** | it hasn't finished, and its node is alive |
| **lost** | it hasn't finished, and its node is gone |

For example, if the node running `charge` died between authorising and
capturing the payment:

```
checkout                      lost
├─ price                      done
├─ reserve_stock              done
└─ charge                     lost
    ├─ gateway_authorize      done
    └─ gateway_capture        lost      ← where it stopped
```

**Use the trail to log and to diagnose, not to decide.** Whether a helper
appears as its own branch depends on the scheduler: under load it may run
on a worker and appear; when the node is idle it may run inline and be
folded into its parent. So don't write logic like "if `gateway_capture`
is lost then …". Decide with your business data: the order id, the
provider's own records, the task id of §9.

```
fn reconcile_charge(order_id: String, trail: Trail) -> Receipt
    log_warning("charge interrupted for " + order_id + ": " + trail.describe())
    match payments.find_charge(order_id)          # ask the provider, by business key
        Some(r: Receipt) => r                     # it went through: use it
        None             => payments.charge_again(order_id)
```

---

## 7. What happens when a pure call is lost

*(Delivered by epic C: built.)*

You write nothing. For example `price` runs on node C, and C dies:

```
node A (you)                  node C                     
────────────                  ──────                     
price(order) ─── dispatch ──► runs price …               
   waiting                    ✗ dies                     
   … C stops answering gossip                            
   price can't have touched the world:                   
   run it again on node D ──────────────► node D runs price
   ◄──────────────────────────────────── 42.0            
Float: p = 42.0, and your code carries on                
```

The only visible effect is the delay: at least the minimum wait (5 s by
default, §10) plus the second run.
- **Where the second run goes:** one other peer that holds a token, never
  the node that failed. With no such peer, it runs on your own node.
- **At most two remote attempts.** If the second one fails too, the call
  runs on your node, so a flapping cluster can't keep bouncing it.

**Calls that never ran** (the peer refused the request, or didn't run
the body) are started again the same way, whether or not the function
touches the world: nothing happened on the first node. **A body that
fails on the other node** (it raised and didn't catch it) fails your
task, exactly as if it had raised here, with the other node's reason
printed. The other node keeps running.

---

## 8. What happens when an effectful call is lost

*(Built by epics C and D:*
- *`charge.Interrupted` when the node running `charge` is lost;*
- *the trail from the journal: the lost task and its children, each
  done, running or lost;*
- *a finished `charge` whose answer was lost returns its result.*

*and the leases and seals by epic E: a cut-off node can no longer act
after the decision.)*

`charge` runs on node C, which dies partway. While `charge` runs, C's
runtime records its progress in the journal, on two nodes near C (never
on C itself, never on the same machine). The helpers appear as their own
entries when they run as their own tasks (§6):

```
node A (you)                 node C (charge)              journal (near C)
────────────                 ───────────────              ────────────────
charge(card, p) ── dispatch ► started ─────────────────► charge: started
   waiting                   gateway_authorize … done ──► authorize: done
                             gateway_capture …  ───────► capture: started
                             ✗ dies
   … C stops answering gossip,
     then one lease (~5 s) ─────── asks the journal ─────►
   ◄───────────────────────────── trail ─────────────────
charge.Interrupted(trail) → your arm, or up to your caller
```

**If `charge` had finished** and only the answer was lost (C died right
after, or the network dropped it), the journal holds the result: you get
the `Receipt` normally, with no arm involved. This works for results up
to 64 KB; a larger result is recorded as "done" without the value, and
you get `Interrupted` with a trail that says done.

---

## 9. Tools for your recovery logic

*(Delivered by epic D: `cluster.journal`.)*

**The task id as an idempotency key.** Every remote call has a globally
unique task id. The running function can read its own and pass it to an
external system that supports idempotency keys, so the external system
itself refuses a duplicate:

```
import cluster.journal

fn charge(card: Card, amount: Float, order_id: String) -> Result(Receipt)   # errors: PayError
    match cluster.journal.current_task_id()
        Some(key: String) => return payments.charge(card, amount, idempotency_key: key)
        None => return payments.charge(card, amount, idempotency_key: order_id)
```

`current_task_id()` is `None` outside a remote task: on the node where a
request starts, before its first remote hop. Fall back to a business key
there. Passing a task id is the only way to close the one window no
runtime can close: a request already sent when the node died (§13).

**Looking a task up.** Recovery code can ask the journal about a task by
id, for example one recorded in your own database:

```
match cluster.journal.lookup(task_id)
    Some(s: TaskState) => ...   # s.name, s.state ("started" / "completed"), s.node, s.has_result,
                                # s.sealed, s.cancelled, s.parent_lost (§10)
    None               => ...   # unknown, already cleaned up, or unreachable
```

- **`None` never means "it didn't run".** The journal is best effort: an
  entry can be lost with the node that was about to send it.
- **A task's entries are dropped once its request is settled.** The
  caller outside any task got its answer, or 10 minutes passed
  (`LEO_JOURNAL_TTL_MS`).
- **No typed result by id.** `lookup` returns state only. Reading a
  result needs the caller to name the function's type, so it is left out;
  an arm already gets a finished call's result transparently (§8).

---

## 10. Timing: what "lost" means

*(Detection: epic C. The lease fence: epic E. Both built.)*

**A call is lost when its node is gone, not when it is slow.** The
cluster's gossip checks every peer every 2 seconds and drops a peer that
doesn't answer. A remote call is declared lost when both hold:

- you have waited at least the minimum wait (5 s by default);
- gossip has dropped the node running it.

While gossip still sees the node, your call waits, however long the
function takes. A function that never ends is yours to bound (§13).

**The minimum wait** is the environment variable
`LEO_REMOTE_TIMEOUT_MS`, in milliseconds, 5000 by default. The runtime
reads it once at start-up, on the node making the call.
- **It is only a lower limit.** Raising it doesn't make slow calls safer
  (they already wait); it only delays the detection of a dead node.
- **Don't set it below the time a call needs to reach the peer and
  start.** Before that time, a lost answer and a slow start can't be told
  apart.
- **The explicit `remote_call` builtin doesn't use this setting.** It
  takes its own `timeout_ms` argument, and since it names no node for
  gossip to watch, that argument is a plain timeout:
  - after it, you get `Err(SchedulerError(...))`, which says the call may
    or may not have run;
  - it is never run again.

**The lease: no effects after the decision.** The node running your
calls holds a lease with the journal, renewed every second by the
runtime (one renewal per node, not per call). When a call that touches
the world is declared lost, the runtime seals it in the journal and waits
one lease duration before handing you `Interrupted`. By then that node,
even if it is alive but cut off from the network, can no longer touch the
world for that call: every I/O call checks the lease first and refuses to
run.

| Setting | Default |
|---|---|
| minimum wait before a call can be lost (`LEO_REMOTE_TIMEOUT_MS`) | 5 s |
| gossip interval | 2 s |
| lease renewal (`LEO_LEASE_RENEW_MS`) | every 1 s |
| lease duration (`LEO_LEASE_MS`) | 5 s |
| safety margin for clock drift (`LEO_LEASE_DRIFT_PCT`) | 10% of the lease |
| I/O stops when less than this remains (`LEO_LEASE_CUTOFF_PCT`) | 20% of the lease |

The four lease settings must be the same on every node. A node started
with different values is refused when it joins, with both sets of values
in the reason.

Consequences:

- **Detection takes at least 5 seconds,** and a few more when the node
  dies late in that window.
- **Long computations are fine.** Nothing is sent per call: the node's
  liveness is what counts.
- **A network blip can make a healthy call count as lost.** A pure call
  is then simply run again (duplicate work, the late answer discarded).
  A call that touches the world is stopped by the lease before you hear
  `Interrupted`, so it can't act after you decide.
- **A node that loses its lease stops the task** at its next I/O call.
  It doesn't send a result.
- **A dead journal node stops the tasks it held a copy of.** Each task's
  journal entry is on two other nodes, and its lease needs both. If one
  of them dies, the task stops at its next I/O even though its own node
  is fine, and you get `Interrupted` as if that node had died. In a
  three-node checkout, killing the node running `reserve_stock` also
  stops `checkout`, because that node holds one of `checkout`'s copies.
  The trail says exactly what had finished.
- **Before handing you `Interrupted`, the runtime seals the call and
  waits one lease duration** (plus the drift margin), so the trail you get
  is as settled as possible. A child still running after that (a long
  job) is shown as running; the lost call itself is shown done or lost,
  never running.

---

## 11. Interface methods

*(Delivered by epic F.)*

Default methods of `public` interfaces are dispatched like default
functions: the scheduler may run them on another node. The instance goes
along, and any change the method makes to it is written back to your
instance when the call returns.

```
public interface Cart
    String: owner
    Array(Item): items
    Float: total

    fn checkout(order: Order) -> Result(Receipt)   # errors: CheckoutError
        ...
        total = 0.0
        return Ok(rc)

Cart: cart = Cart(owner: "ada", items: picked, total: 99.0)
Receipt: rc = cart.checkout(order) bail to_checkout_error
    Cart.checkout.Interrupted(trail) => reconcile_charge(order.id, trail)
# here cart.total is 0.0, whether checkout ran locally or remotely
```

- The outcome is named by the **type**, `Cart.checkout.Interrupted`,
  never by the variable.
- For a generic interface, the generic name: `Box.get.Interrupted`,
  whatever `T` is.
- A method runs remotely only if the interface's fields, the method's
  parameters and its return type can all be serialized. An interface
  holding a lambda or a stream keeps its methods local.
- If the call is lost, your instance is left exactly as it was before the
  call: changes are written back only on success.

---

## 12. When your caller is gone ("parent lost")

*(Partly built, by epic E: an orphan is marked, and an orphan that
doesn't touch the world is cancelled. The `runtime.ParentLost` exception
below is not built yet; its name is provisional. Until it is, an orphan
can see the mark through `cluster.journal.lookup(id)`, whose `TaskState`
has `parent_lost`.)*

If the node that called `charge` dies while `charge` is still running,
`charge` becomes an **orphan**. An orphan that touches the world is never
cancelled: stopping it between authorise and capture would make things
worse. It runs to the end, and its result goes to the journal, where the
next caller up will find it.

If you want to react, you can opt in to being told, with a handler:

```
fn charge(card: Card, amount: Float) -> Result(Receipt)   # errors: PayError
    Auth: a = gateway_authorize(card, amount) bail PayError.from
    try
        Receipt: r = gateway_capture(a) bail PayError.from
        return Ok(r)
    catch runtime.ParentLost()
        gateway_void(a)                      # nobody will use this payment: undo it
        return Err(PayError("voided: caller lost"))
```

- The exception is raised only if a handler for it is active, and only
  at a safe point: when your code is about to start an I/O call or
  dispatch a task. It never interrupts your code at an arbitrary
  instruction.
- Without a handler, nothing happens: the orphan just finishes.
- An orphan that doesn't touch the world is simply cancelled; you never
  see it.

---

## 13. Limits to know

- **A request already sent can't be recalled.** If the node dies while a
  request is on its way to a payment provider, only the provider can
  tell whether it arrived. Use the task id as an idempotency key (§9).
- **The first node of a request has no one to recover it.** If the node
  where a request started dies (for example the HTTP handler's node),
  the request is gone; the client will retry, as a new request. Make that
  safe with a key from the client, such as an order id.
- **Machines, not containers.** Journal copies are kept off the machine
  running the call by comparing network addresses. Containers on one
  physical machine have different addresses, so this can't tell them
  apart.
- **Console output may repeat** when a pure call is run again.
- **Reading the environment touches the world.** `os.process.env(...)`
  reads process state, so a function that calls it, even only to print
  which node it runs on, is no longer pure: a lost call to it is
  `Interrupted` instead of being run again. `leonardo-c check file.leo
  --effects` shows why each function touches the world.
- **A call run again runs the current code.** If a new version was
  deployed in between, the second run uses it.
- **The trail is a diagnostic,** not something to branch on (§6).
- **Nothing stops a function that never ends.** Leonardo runs native
  code, and a running thread can't be stopped cleanly, so the runtime
  never interrupts a function for taking long (design decision 22). A
  call is lost only when its node goes silent. To bound a long function,
  give it a stop flag and check it in the loop: a module-level `static`
  if the flag is set on the same node, a `global` if it is set from
  another node. Either one counts as touching the world (§3).

  ```
  static Bool: stop_requested = false

  fn crunch(items: Array(Int)) -> Int
      Int: total = 0
      Int: i = 0
      loop
          match i >= items.len() or stop_requested
              true => break
              false => ()
          total = total + items.get(i)
          i = i + 1
      return total
  ```
- **The compiler's analysis is strict but not yet proven complete**
  (design §7.1). Report any function it calls pure that you believe
  touches the world.

---

## 14. Questions engineers ask

**Do I have to add arms everywhere?** No. Most calls can't be interrupted
at all (anything pure, `sync`, `local`). For the rest, handle the outcome
where you can do something useful, and let it travel up elsewhere.

**Why doesn't the runtime just retry `charge` for me?** Because it can't
know whether the first attempt charged the card. Only your code can find
out, with your business keys.

**Why doesn't it resume `charge` where it stopped?** It was considered:
saving the running function's state at each step and resuming it on
another node. It would add a cost to every call to help with rare
crashes, and it still couldn't handle the dangerous case (a crash in the
middle of a payment). See design §17.

**Does this slow my code down when nothing fails?** Barely. Pure code
and inline calls pay nothing. A remote call that touches the world costs
its node a few small background messages to the journal and one cheap
check per I/O call. Your own node, the caller, pays nothing.
