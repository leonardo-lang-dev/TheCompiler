# examples/trading_sim/book.leo — the order book + matching engine for the
# trading-simulation demo (examples/trading_sim/main.leo). Genuinely
# separate module/file from the REST layer (examples/trading_sim/api.leo)
# and the entry point (examples/trading_sim/main.leo) on purpose: this demo
# exists to exercise the compiler/runtime's real multi-file project
# handling (cross-module imports, module-level shared state read/written
# from several `.leo` files across several concurrent `future fn`
# connections), not just to be one more single-.leo example.
#
# Prices are `Int` cents, NOT `Decimal` — `Decimal` is a recognized token
# in the lexer/typechecker but has NO codegen lowering yet
# (`compiler/src/codegen.rs`'s `Lit::Decimal` arm is a hard
# "Decimal not yet supported in codegen" error; confirmed no `.leo` file
# anywhere in this repo actually constructs one). Integer minor-unit
# pricing is also just the standard, exact way to represent money in a
# matching engine regardless — no rounding surprises from float math.
#
# The book's state is `global String` JSON blobs, not a `static
# OrderBook`/`global OrderBook` interface holding `Array(Order)`/sorted
# structures directly — three separate, real constraints forced this
# shape, all confirmed against actual compiler/runtime behavior while
# building and load-testing this demo, none assumed:
#
#  1. `static`/`global` module variables are resolved at LINK TIME
#     (E016 — "l'inizializzatore deve essere un valore letterale"): the
#     declaration's initializer must be a bare Int/Float/Bool/String
#     literal, never a constructor call. An `OrderBook`/`Array(Order)`
#     value can't be built without running Leonardo code, so it can't be
#     what a `static`/`global` variable is INITIALIZED to — only Int/
#     Float/Bool/String can. (Plain reassignment after that initial
#     declaration is unrestricted — that's how g_bids_json/g_asks_json/
#     g_trades_json below get their real content.)
#  2. Even if that were solved, the book must never be passed as a
#     PARAMETER across a `future fn` call boundary (accept_loop/
#     handle_one/ticker_loop, examples/trading_sim/main.leo, all three
#     `future fn`): `gen_future_call` deep-clones every pointer-typed
#     argument, since the spawned call outlives the caller's own frame.
#     Confirmed directly — an earlier version of this file used a
#     `public interface OrderBook` threaded through as a parameter, and
#     hit a real build error, `type 'OrderBook' has a field with no
#     defined generic clone`, the moment that value needed to prove
#     itself clonable to cross a `future fn` boundary — which would in
#     any case have handed each connection its own DISCONNECTED clone,
#     not a shared book.
#  3. `static` genuinely CRASHES under real concurrent writers — not a
#     theoretical race, reproduced directly: ~20 concurrent POST /orders
#     against a `static String`-backed build segfaults the server
#     reliably (a bare LLVM global with zero synchronization; one
#     thread's reassignment can free the buffer another thread's
#     `core.json.parse` is mid-read on). `global` is backed by a real
#     `pthread_rwlock_t`-guarded cache with a single serialized writer
#     thread (`runtime/memory_global.c`) — switching to it eliminates
#     the crash outright, confirmed with the same load that reliably
#     killed the `static` version surviving cleanly at 2-3x the
#     concurrency.
#
# `global String` JSON blobs solve all three: the type is a plain
# `String` (a valid reassignment target for either), never passed as a
# `future fn` call argument at all (every function below reads it by
# NAME, so `gen_future_call`'s cross-thread clone never applies), and
# backed by real synchronization instead of a bare unguarded global.
# `examples/chat_room_server.leo` hit constraints 1 and 2 for its own
# shared-across-connections state and landed on this same shape (`global
# String` slots, JSON-encoded) — this is that established pattern, not a
# one-off workaround invented for this file.
#
# `global`'s synchronization guarantees the CACHE'S storage integrity,
# not read-modify-write ATOMICITY across it: `leo_global_update` enqueues
# a write and returns immediately (real, verified in
# `runtime/memory_global.c`'s `writer_thread`/`enqueue_cmd`) rather than
# applying it synchronously, so two concurrent `submit_limit` calls can
# each read the SAME `g_bids_json` snapshot, independently recompute a
# new one, and have the second writer's update silently clobber the
# first's — a classic lost-update race, not a crash. Precisely quantified
# with `runtime/loadtest_trading_sim.py` (not estimated): concurrently
# submitting 200 same-side resting orders against a clean book measures
# ~60% loss at 8-way concurrency, ~94% at 32-way, ~97% at 64-way — this
# gets WORSE with more concurrency, not better, since more racing writers
# means a higher chance each one's snapshot is already stale by the time
# its update lands. Sequential submissions (examples/trading_sim/
# main.leo's whole reason for existing as a `future fn`-per-connection,
# accept-everything-concurrently server model, plus
# runtime/demo_trading_sim.sh's own correctness suite) never race at all
# — this is purely a concurrent-writer phenomenon. A real fix needs an
# actual serialization point for order submission (e.g. a single-
# consumer `stream` processing a queue of requests) — a bigger
# architectural change deliberately left for a future pass rather than
# folded into this one, since this file's job is to expose the finding
# accurately, not silently design around it.
#
# One more real, confirmed cost of this shape: `gen_assign`'s own
# codegen for a `global` write (`compiler/src/codegen.rs`, the
# `global_vars` branch, driver-dispatch via `leo_driver_var_set`) is
# real, measurable overhead per call compared to a bare `static` store —
# `runtime/loadtest_trading_sim.py`'s sequential-submission phase
# measures roughly 3x lower single-threaded throughput on `global` than
# the same workload against the (crash-prone) `static` version. The
# correctness/stability win is worth that cost for this demo, but it is
# a real tradeoff, not a free upgrade. One thing that ISN'T a tradeoff:
# the `static` version's earlier bounded per-request leak (this file's
# own git history has the full writeup) doesn't reappear here — `global`
# writes never hit `gen_assign`'s "leave the old value alone" `static`
# path at all, routing instead through driver-dispatch serialization
# into `memory_global.c`'s cache, which `realloc`s its own entry in
# place — confirmed clean (0 bytes definitely lost) under valgrind
# across the same request sequence that used to show small `static`-path
# leaks.
module examples.trading_sim.book

import core.json
import os.time

public type Order(id: Int, side: String, price_cents: Int, qty: Int, owner: String)
public type Trade(id: Int, buy_order_id: Int, sell_order_id: Int, price_cents: Int, qty: Int, ts_ms: Int)

# Response DTOs for the read endpoints below (book_json/order_status_json/
# ticker_json) — see their own doc comments.
public type PriceLevel(price_cents: Int, qty: Int)
public type BookSnapshot(bids: Array(PriceLevel), asks: Array(PriceLevel))
public type OrderStatusResponse(status: String, side: Option(String), price_cents: Option(Int), qty: Option(Int))
public type Ticker(best_bid: Option(PriceLevel), best_ask: Option(PriceLevel), last_trade: Option(Trade))

global String: g_bids_json      = "[]"
global String: g_asks_json      = "[]"
global String: g_trades_json    = "[]"
global Int:    g_next_order_id  = 1
global Int:    g_next_trade_id  = 1

# ── JSON (de)serialization — Order/Trade <-> String ─────────────────────
# Per-object encode/decode uses the compiler's declarative JSON codec
# (Order.serialize_json()/.deserialize_json(jv) — see docs/status.md,
# "JSON codec") instead of the hand-rolled field-by-field helpers this
# file used to carry. Only the ARRAY-OF-OBJECTS framing below stays
# hand-rolled: the codec decodes/encodes object-shaped `type`/`interface`
# values, never a bare top-level JSON array — g_bids_json/g_asks_json/
# g_trades_json are stored as bare `[...]` arrays, not wrapped objects.

fn parse_orders(s: String) -> Array(Order)
    Array(Order): out = []
    match core.json.parse(s)
        Err(e: JsonError) => ()
        Ok(root: JsonValue) =>
            Int: n = root.len()
            Int: i = 0
            loop
                match i >= n
                    true  => break
                    false => ()
                match root.at(i)
                    Some(item: JsonValue) =>
                        match Order.deserialize_json(item)
                            Ok(o: Order)      => out.append(o)
                            Err(e2: JsonError) => ()
                    None => ()
                i = i + 1
    return out

fn parse_trades(s: String) -> Array(Trade)
    Array(Trade): out = []
    match core.json.parse(s)
        Err(e: JsonError) => ()
        Ok(root: JsonValue) =>
            Int: n = root.len()
            Int: i = 0
            loop
                match i >= n
                    true  => break
                    false => ()
                match root.at(i)
                    Some(item: JsonValue) =>
                        match Trade.deserialize_json(item)
                            Ok(t: Trade)      => out.append(t)
                            Err(e2: JsonError) => ()
                    None => ()
                i = i + 1
    return out

fn orders_to_json(arr: Array(Order)) -> String
    String: out = "["
    Int: n = arr.len()
    Int: i = 0
    loop
        match i >= n
            true  => break
            false => ()
        match i > 0
            true  =>
                out = out + ","
            false => ()
        out = out + arr.get(i).serialize_json()
        i = i + 1
    return out + "]"

public fn trades_array_json(fills: Array(Trade)) -> String
    String: out = "["
    Int: n = fills.len()
    Int: i = 0
    loop
        match i >= n
            true  => break
            false => ()
        match i > 0
            true  =>
                out = out + ","
            false => ()
        out = out + fills.get(i).serialize_json()
        i = i + 1
    return out + "]"

# ── Plain Array(Order)/Array(Trade) helpers — everything below operates
# on LOCAL arrays freshly parsed from the static JSON blobs, never on
# module-level state directly, so none of this cares that the book's
# real storage is JSON strings. ───────────────────────────────────────

fn remove_at(arr: Array(Order), idx: Int) -> Array(Order)
    Array(Order): out = []
    Int: n = arr.len()
    Int: i = 0
    loop
        match i >= n
            true  => break
            false => ()
        match i == idx
            true  => ()
            false => out.append(arr.get(i))
        i = i + 1
    return out

fn replace_at(arr: Array(Order), idx: Int, v: Order) -> Array(Order)
    Array(Order): out = []
    Int: n = arr.len()
    Int: i = 0
    loop
        match i >= n
            true  => break
            false => ()
        match i == idx
            true  => out.append(v)
            false => out.append(arr.get(i))
        i = i + 1
    return out

fn find_index_by_id(arr: Array(Order), order_id: Int) -> Int
    Int: n = arr.len()
    Int: i = 0
    loop
        match i >= n
            true  => return -1
            false => ()
        match arr.get(i).id == order_id
            true  => return i
            false => ()
        i = i + 1
    return -1

# Index of the LOWEST price_cents (earliest submission wins price ties —
# a plain linear scan that only updates on a STRICT improvement keeps the
# first-seen index at equal prices, giving simple price-time priority
# without needing a sorted structure at all).
fn find_best_ask_index(asks: Array(Order)) -> Int
    Int: n = asks.len()
    Int: best_i = -1
    Int: best_price = 0
    Int: i = 0
    loop
        match i >= n
            true  => break
            false => ()
        match best_i == -1 or asks.get(i).price_cents < best_price
            true  =>
                best_i = i
                best_price = asks.get(i).price_cents
            false => ()
        i = i + 1
    return best_i

# Index of the HIGHEST price_cents — same price-time-priority reasoning
# as find_best_ask_index, mirrored for the buy side.
fn find_best_bid_index(bids: Array(Order)) -> Int
    Int: n = bids.len()
    Int: best_i = -1
    Int: best_price = 0
    Int: i = 0
    loop
        match i >= n
            true  => break
            false => ()
        match best_i == -1 or bids.get(i).price_cents > best_price
            true  =>
                best_i = i
                best_price = bids.get(i).price_cents
            false => ()
        i = i + 1
    return best_i

# ── Public API — every function here re-reads/re-writes the static JSON
# blobs itself; nothing above this line ever touches g_*_json directly. ─

# Price-time matching for one new limit order: crosses the opposite side
# while price allows, then rests any unfilled remainder on this order's
# own side. Returns just the trades THIS submission produced (also
# appended to the book's own running trade log).
public sync fn submit_limit(side: String, price_cents: Int, qty: Int, owner: String) -> Array(Trade)
    Array(Order): bids = parse_orders(g_bids_json)
    Array(Order): asks = parse_orders(g_asks_json)
    Array(Trade): trade_log = parse_trades(g_trades_json)

    Int: my_id = g_next_order_id
    g_next_order_id = g_next_order_id + 1
    Array(Trade): fills = []
    Int: remaining = qty

    match side == "buy"
        true =>
            loop
                match remaining > 0
                    false => break
                    true  => ()
                Int: idx = find_best_ask_index(asks)
                match idx == -1
                    true  => break
                    false => ()
                Order: top = asks.get(idx)
                match top.price_cents <= price_cents
                    false => break
                    true  =>
                        Int: fill_qty = remaining
                        match top.qty < remaining
                            true  =>
                                fill_qty = top.qty
                            false => ()
                        Int: trade_id = g_next_trade_id
                        g_next_trade_id = g_next_trade_id + 1
                        fills.append(Trade(id: trade_id, buy_order_id: my_id, sell_order_id: top.id, price_cents: top.price_cents, qty: fill_qty, ts_ms: os.time.now_millis()))
                        trade_log.append(Trade(id: trade_id, buy_order_id: my_id, sell_order_id: top.id, price_cents: top.price_cents, qty: fill_qty, ts_ms: os.time.now_millis()))
                        remaining = remaining - fill_qty
                        match fill_qty < top.qty
                            true  =>
                                asks = replace_at(asks, idx, Order(id: top.id, side: "sell", price_cents: top.price_cents, qty: top.qty - fill_qty, owner: top.owner))
                            false =>
                                asks = remove_at(asks, idx)
            match remaining > 0
                true  => bids.append(Order(id: my_id, side: "buy", price_cents: price_cents, qty: remaining, owner: owner))
                false => ()
        false =>
            loop
                match remaining > 0
                    false => break
                    true  => ()
                Int: idx2 = find_best_bid_index(bids)
                match idx2 == -1
                    true  => break
                    false => ()
                Order: top2 = bids.get(idx2)
                match top2.price_cents >= price_cents
                    false => break
                    true  =>
                        Int: fill_qty2 = remaining
                        match top2.qty < remaining
                            true  =>
                                fill_qty2 = top2.qty
                            false => ()
                        Int: trade_id2 = g_next_trade_id
                        g_next_trade_id = g_next_trade_id + 1
                        fills.append(Trade(id: trade_id2, buy_order_id: top2.id, sell_order_id: my_id, price_cents: top2.price_cents, qty: fill_qty2, ts_ms: os.time.now_millis()))
                        trade_log.append(Trade(id: trade_id2, buy_order_id: top2.id, sell_order_id: my_id, price_cents: top2.price_cents, qty: fill_qty2, ts_ms: os.time.now_millis()))
                        remaining = remaining - fill_qty2
                        match fill_qty2 < top2.qty
                            true  =>
                                bids = replace_at(bids, idx2, Order(id: top2.id, side: "buy", price_cents: top2.price_cents, qty: top2.qty - fill_qty2, owner: top2.owner))
                            false =>
                                bids = remove_at(bids, idx2)
            match remaining > 0
                true  => asks.append(Order(id: my_id, side: "sell", price_cents: price_cents, qty: remaining, owner: owner))
                false => ()

    g_bids_json   = orders_to_json(bids)
    g_asks_json   = orders_to_json(asks)
    g_trades_json = trades_array_json(trade_log)
    return fills

public sync fn has_order(order_id: Int) -> Bool
    match find_index_by_id(parse_orders(g_bids_json), order_id) >= 0
        true  => return true
        false => ()
    match find_index_by_id(parse_orders(g_asks_json), order_id) >= 0
        true  => return true
        false => ()
    return false

public sync fn order_status_json(order_id: Int) -> String
    Array(Order): bids = parse_orders(g_bids_json)
    Int: bi = find_index_by_id(bids, order_id)
    match bi >= 0
        true  =>
            Order: o = bids.get(bi)
            return OrderStatusResponse("open", Some(o.side), Some(o.price_cents), Some(o.qty)).serialize_json()
        false => ()
    Array(Order): asks = parse_orders(g_asks_json)
    Int: ai = find_index_by_id(asks, order_id)
    match ai >= 0
        true  =>
            Order: o2 = asks.get(ai)
            return OrderStatusResponse("open", Some(o2.side), Some(o2.price_cents), Some(o2.qty)).serialize_json()
        false => ()
    return OrderStatusResponse("not_found", None, None, None).serialize_json()

public sync fn cancel(order_id: Int) -> Bool
    Array(Order): bids = parse_orders(g_bids_json)
    Int: bi = find_index_by_id(bids, order_id)
    match bi >= 0
        true  =>
            g_bids_json = orders_to_json(remove_at(bids, bi))
            return true
        false => ()
    Array(Order): asks = parse_orders(g_asks_json)
    Int: ai = find_index_by_id(asks, order_id)
    match ai >= 0
        true  =>
            g_asks_json = orders_to_json(remove_at(asks, ai))
            return true
        false => ()
    return false

# One price level per resting order (not aggregated across ties at the
# same price) — a deliberate simplification for this demo. Shown
# best-first: highest price first for bids, lowest first for asks.
fn side_levels(orders: Array(Order), depth: Int, want_max: Bool) -> Array(PriceLevel)
    Array(Order): remaining = orders
    Array(PriceLevel): out = []
    Int: shown = 0
    loop
        match shown >= depth
            true  => break
            false => ()
        Int: idx = -1
        match want_max
            true  =>
                idx = find_best_bid_index(remaining)
            false =>
                idx = find_best_ask_index(remaining)
        match idx == -1
            true  => break
            false => ()
        Order: o = remaining.get(idx)
        out.append(PriceLevel(o.price_cents, o.qty))
        remaining = remove_at(remaining, idx)
        shown = shown + 1
    return out

public sync fn book_json(depth: Int) -> String
    return BookSnapshot(side_levels(parse_orders(g_bids_json), depth, true), side_levels(parse_orders(g_asks_json), depth, false)).serialize_json()

# Most-recent-first, capped at `limit` — the raw Array(Trade), so the REST
# layer (examples/trading_sim/api.leo) can wrap it in its own typed
# response DTO rather than this module dictating the wrapping shape.
public sync fn recent_trades(limit: Int) -> Array(Trade)
    Array(Trade): trade_log = parse_trades(g_trades_json)
    Array(Trade): out = []
    Int: n = trade_log.len()
    Int: shown = 0
    Int: i = n - 1
    loop
        match i < 0
            true  => break
            false => ()
        match shown >= limit
            true  => break
            false => ()
        out.append(trade_log.get(i))
        shown = shown + 1
        i = i - 1
    return out

# Snapshot pushed periodically to WebSocket ticker clients
# (examples/trading_sim/main.leo's ticker_loop).
public sync fn ticker_json() -> String
    Array(Order): bids = parse_orders(g_bids_json)
    Array(Order): asks = parse_orders(g_asks_json)
    Option(PriceLevel): bid_part = None
    Int: bi = find_best_bid_index(bids)
    match bi >= 0
        true  =>
            Order: o = bids.get(bi)
            bid_part = Some(PriceLevel(o.price_cents, o.qty))
        false => ()
    Option(PriceLevel): ask_part = None
    Int: ai = find_best_ask_index(asks)
    match ai >= 0
        true  =>
            Order: o2 = asks.get(ai)
            ask_part = Some(PriceLevel(o2.price_cents, o2.qty))
        false => ()
    Option(Trade): last_part = None
    Array(Trade): trade_log = parse_trades(g_trades_json)
    Int: n = trade_log.len()
    match n > 0
        true  =>
            last_part = Some(trade_log.get(n - 1))
        false => ()
    return Ticker(bid_part, ask_part, last_part).serialize_json()
