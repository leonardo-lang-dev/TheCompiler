# examples/distributed_primes/main.leo — a distributed prime counter
# that never mentions the word "cluster."
#
# Every function below is a plain, unmarked `public fn`. There is no
# `import cluster.*` anywhere in this file, no `remote_call`, no manual
# peer/token plumbing, nothing that even hints this program might run on
# more than one machine. Start two (or more) copies of this SAME program
# with `--cluster=enabled` (see ../../runtime/demo_distributed_primes.sh)
# and the LANGUAGE itself decides, transparently and per call, whether
# each range gets counted on this process or shipped to a peer node
# under real load — see docs/distributed-scheduler-architecture.md §14.
# Nothing in this file would need to change to run this on one node or
# on ten.
module examples.distributed_primes

import io.console
import os.process
import os.time

# A plain interface, mutated through an ordinary method call — proving
# that write-back (docs/ownership.md §9) is just as transparent as the
# return value: whichever node actually runs a call, the CALLER's own
# Tally ends up with the right total, with no special syntax at the
# call site to ask for that.
interface Tally
    Int: value

    fn get() -> Int
        return value

    fn add(n: Int)
        value = value + n
        return ()

# Every node in this demo is launched with its own NODE_LABEL so a
# reader can see, in each process's OWN log, exactly which physical node
# ran which call — this label is the only thing distinguishing one node
# from another anywhere in this file.
fn label() -> String
    match os.process.env("NODE_LABEL")
        Some(v: String) => return v
        None => return "?"

fn is_prime(n: Int) -> Bool
    match n < 2
        true => return false
        false => ()
    Int: i = 2
    loop
        match i * i > n
            true => break
            false => ()
        match n % i == 0
            true => return false
            false => ()
        i = i + 1
    return true

# The one function that actually does work — heavy enough (2,000,000
# candidates per call) that the scheduler's own cost model reliably
# considers shipping it to a peer once this host is under real load.
# Counts primes in [range_start, range_end) AND adds that count into the caller's
# own shared Tally in the same call — the return value and the
# write-back both have to travel correctly, whichever node actually
# executes this.
public fn count_primes_into_tally(t: Tally, range_start: Int, range_end: Int) -> Int
    io.console.println("  [" + label() + "] scanning [" + (range_start as String) + ", " + (range_end as String) + ")")
    Int: count = 0
    Int: n = range_start
    loop
        match n >= range_end
            true => break
            false => ()
        match is_prime(n)
            true =>
                count = count + 1
            false => ()
        n = n + 1
    t.add(count)
    return count

fn env_or(name: String, fallback: String) -> String
    match os.process.env(name)
        Some(v: String) => return v
        None => return fallback

public fn run() -> Int
    String: role = env_or("NODE_ROLE", "server")
    match role == "server"
        true =>
            io.console.println("[" + label() + "] server role -- idling, ready to accept transparently-offloaded work")
            return 0
        false => ()

    io.console.println("[" + label() + "] caller role -- repeatedly scanning 8 ranges of 2,000,000 integers each for ~30s")
    Int: rounds = 0
    Int: mismatches = 0
    Int: start_ms = os.time.monotonic_millis()
    loop
        match os.time.monotonic_millis() - start_ms >= 30000
            true => break
            false => ()
        Tally: t = Tally(value: 0)
        Int: chunk = 2000000
        Int: i = 0
        loop
            match i >= 8
                true => break
                false => ()
            Int: range_start = i * chunk
            Int: range_end = range_start + chunk
            Int: found = count_primes_into_tally(t, range_start, range_end)
            i = i + 1
        Int: total = t.get()
        match total == 1031130
            true =>
                io.console.println("[" + label() + "] round " + (rounds as String) + ": TOTAL = " + (total as String) + " (correct)")
            false =>
                mismatches = mismatches + 1
                io.console.println("[" + label() + "] round " + (rounds as String) + ": TOTAL = " + (total as String) + " (MISMATCH, expected 1031130)")
        rounds = rounds + 1

    io.console.println("[" + label() + "] done -- " + (rounds as String) + " round(s), " + (mismatches as String) + " mismatch(es)")
    match mismatches == 0 and rounds > 0
        true => io.console.println("[" + label() + "] SUCCESS -- every round's result and write-back reached the caller correctly, whether calls ran here or on a peer")
        false => io.console.println("[" + label() + "] FAILURE")
    return 0
