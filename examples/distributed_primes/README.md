# Distributed primes — the language does the distribution, not the program

A prime counter that has **no idea it's distributed**. `main.leo` imports
no `cluster.*` module, calls no `remote_call`, does no peer discovery or
token plumbing of its own — it is the exact same ordinary Leonardo you'd
write to run on one machine. Every function in it is a plain, unmarked
`public fn`.

Start two copies of this same program with `--cluster=enabled` (see
`runtime/demo_distributed_primes.sh`) and the **language's own scheduler**
decides, transparently and per call, whether each 2,000,000-integer range
gets counted on the local process or shipped to the peer node once the
local host is under real CPU load — see
`docs/distributed-scheduler-architecture.md` §14 for the admission chain
(token custodian → in-flight counter → cpu/worth-it check → the
transparent gateway itself) that makes this possible. Nothing in
`main.leo` would need to change to run this on one node or on ten.

It also demonstrates that **write-back** is just as transparent as a
return value: `count_primes_into_tally` both returns the prime count for
its range *and* mutates the caller's own `Tally` interface through an
ordinary `.add(n)` method call. Whichever node actually executes a given
call, the caller's own `Tally` ends up with the correct running total —
with no special syntax at the call site to ask for that.

## What it does

- `caller` role: repeatedly scans `[0, 16_000_000)` for primes in 8
  ranges of 2,000,000 integers each, for about 30 seconds, checking every
  round's total against the known correct answer (1,031,130 primes below
  16,000,000).
- `server` role: idles, ready to transparently execute any range the
  scheduler decides to ship its way.
- Each node prints its own `NODE_LABEL` inside `count_primes_into_tally`,
  so a genuinely remote execution is visible directly in the *peer's*
  own log/stdout — not inferred indirectly.

## Prerequisites

- This repo built: `cargo build` (compiler) and `make -C runtime`
  (SDK + runtime + default-driver zip) from the repo root.

## Run it

```bash
runtime/demo_distributed_primes.sh
```

The script starts two nodes (`node-a` as caller, `node-b` as server),
gives the token custodian a brief unloaded head start to join and cache a
token, then saturates all but one CPU core for real so the scheduler's
own admission check has genuine load to react to. It's the *only* place
in this example that knows the word "cluster" — `main.leo` never does.

Whether the scheduler happens to dispatch a range to `node-b` within any
one run is best-effort under real host load (exactly like this repo's
own `demo_gateway_remote_dispatch.sh`): the script reports it as an
informational PASS/INFO, never as a failure on its own. The one thing
that's always asserted as a hard pass/fail is correctness — every round's
prime count and `Tally` write-back reaching the caller intact, regardless
of which node actually ran each call.
