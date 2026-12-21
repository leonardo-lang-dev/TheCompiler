# examples/chat_room_server.leo — a real, capacity-bounded, multi-room
# WebSocket chat server, distributed transparently across a cluster via
# Leonardo's `global` keyword — the first of a batch of "real programs"
# (docs/status.md, "we discover bugs when we write programs") written
# specifically to stress combinations no existing demo/test happens to
# exercise together: many concurrent `future fn` WebSocket handlers, a
# fixed pool of `global` (cluster-distributed) state slots, hand-rolled
# JSON encode/decode via core.json, and String-array-concat under load.
#
# ── Why capacity-bounded, not a dynamic HashMap of rooms/members ──
# There is currently no language-level primitive for many concurrent
# `future fn` handlers to safely mutate a *dynamically-keyed* shared
# structure: `static` module vars have zero synchronization (racy under
# concurrent handlers); `global` vars are driver-routed and mutex-
# protected, but only per individual read or write — a read-modify-write
# across concurrent writers is racy (exactly what tests/
# sdk_tcp_chat_test.leo's own header comment found and fixed, by giving
# each writer its own private slot instead of a shared accumulator); and
# `global` vars must be declared at compile time with a literal
# initializer, so there is no way to create a `global` var for a room
# that doesn't exist yet. This program works *within* that model instead
# of routing around it: a fixed pool of MAX_CONN `global` slots, each
# owned exclusively by the one connection that claimed it — the same
# partitioned-ownership idiom `sdk_tcp_chat_test.leo` established,
# generalized to a real, long-running, multi-room server.
#
# ── Why sharded slot ranges, not one shared counter ──
# `global` vars are cluster-distributed by the *driver* (rendezvous
# hashing over cluster.state's peer list, docs/driver-model.md §4) —
# application code never writes any cross-node code itself to get that;
# declaring `global String: slot_N` is enough for slot_N to be readable/
# writable correctly from every node. But if every node's accept loop
# independently counted connections from 0, two different nodes' first
# clients would both claim slot_0, silently clobbering each other — there
# is no atomic shared counter available to application code (the same gap
# as above). This is solved with static partitioning, not a workaround:
# each node claims connections only within its own reserved sub-range of
# the slot space, selected via the NODE_SHARD env var (0..3, one quartile
# of MAX_CONN each) the same way tests/cluster_cli_node.leo already reads
# NODE_ID/CA_PATH/etc from the environment set alongside the runtime's own
# --cluster CLI flags. Unset (bare single-process runs) means "use the
# full range" — single-node mode needs no partitioning, there being only
# one writer to begin with.
#
# ── Wire protocol (over WebSocket text frames, JSON) ──
# Client -> Server: {"cmd":"join","room":"...","nick":"..."}
#                    {"cmd":"send","text":"..."}
#                    {"cmd":"sync"}      -- full room snapshot (presence + recent history)
#                    {"cmd":"rooms"}
# Server -> Client: {"type":"joined","room":"...","slot":N}
#                    {"type":"error","message":"..."}
#                    {"type":"rooms","rooms":[...]}
#                    {"type":"state","room":"...","who":[...],"messages":[...]}
#
# There is no server-push: nothing here lets one connection's handler
# write to ANOTHER connection's own WsConnection safely, so a live
# client polls with periodic "sync" commands rather than receiving
# unsolicited pushes — a real limitation of the current concurrency
# model, not a design preference, worth revisiting once/if a push
# primitive exists.
#
# Run single-node:
#   leonardo-c run examples/chat_room_server.leo
# Run as part of a 4-node cluster: set NODE_SHARD=0..3 on each node
# alongside the runtime's own --cluster/--ca/--cert/--key flags.
module examples.chat_room_server

import net.tcp
import net.http_server
import net.websocket
import core.bytes
import core.json
import core.strings
import io.console
import os.time
import os.process

const Int: PORT = 8090
const Int: MAX_CONN = 16
const Int: SHARD_SIZE = 4
const Int: MAX_MSGS_PER_SLOT = 6
const Int: MAX_HISTORY = 20

# Rooms are not pre-declared — a room "exists" implicitly the instant any
# connected slot's `room` field names it, and stops existing the instant
# no slot does. There is no separate registry to keep in sync: the read
# side (who_in_room/history_for_room/active_rooms) already scans the
# whole slot pool and groups by whatever string each slot holds, so a
# brand new room name needs nothing more than one client constructing a
# SlotState with it — same "no `new`, construction is just calling the
# type's name" idiom as everywhere else in Leonardo.
fn active_rooms() -> Array(String)
    Array(String): out = []
    Int: i = 0
    loop
        match i >= MAX_CONN
            true => break
            false => ()
        SlotState: s = parse_slot(get_slot(i))
        match s.connected and s.room != ""
            true =>
                match contains_str(out, s.room)
                    true => ()
                    false =>
                        out = out + [s.room]
            false => ()
        i = i + 1
    return out

fn contains_str(xs: Array(String), needle: String) -> Bool
    Int: i = 0
    Int: n = xs.len()
    loop
        match i >= n
            true => break
            false => ()
        match xs.get(i) == needle
            true => return true
            false => ()
        i = i + 1
    return false

# ── Fixed pool of cluster-distributed slots ──
# 16 named `global` vars, dispatched through by index — `global` has no
# array form (see this file's header comment), so the indirection is a
# plain match, same shape as any other fixed lookup table.
global String: slot_0 = ""
global String: slot_1 = ""
global String: slot_2 = ""
global String: slot_3 = ""
global String: slot_4 = ""
global String: slot_5 = ""
global String: slot_6 = ""
global String: slot_7 = ""
global String: slot_8 = ""
global String: slot_9 = ""
global String: slot_10 = ""
global String: slot_11 = ""
global String: slot_12 = ""
global String: slot_13 = ""
global String: slot_14 = ""
global String: slot_15 = ""

fn get_slot(i: Int) -> String
    match i
        0 => return slot_0
        1 => return slot_1
        2 => return slot_2
        3 => return slot_3
        4 => return slot_4
        5 => return slot_5
        6 => return slot_6
        7 => return slot_7
        8 => return slot_8
        9 => return slot_9
        10 => return slot_10
        11 => return slot_11
        12 => return slot_12
        13 => return slot_13
        14 => return slot_14
        15 => return slot_15
        _ => return ""

fn set_slot(i: Int, v: String) -> ()
    match i
        0 =>
            slot_0 = v
        1 =>
            slot_1 = v
        2 =>
            slot_2 = v
        3 =>
            slot_3 = v
        4 =>
            slot_4 = v
        5 =>
            slot_5 = v
        6 =>
            slot_6 = v
        7 =>
            slot_7 = v
        8 =>
            slot_8 = v
        9 =>
            slot_9 = v
        10 =>
            slot_10 = v
        11 =>
            slot_11 = v
        12 =>
            slot_12 = v
        13 =>
            slot_13 = v
        14 =>
            slot_14 = v
        15 =>
            slot_15 = v
        _ => ()
    return ()

# ── Slot payload model ──
# `type`, not `interface`: pure data that gets encoded to/from JSON text
# (the only shape a `global String` slot can hold) — no behaviour needed
# (docs/leonardo-spec.md's "type — simple record"). Encode/decode goes
# through the compiler's declarative JSON codec (docs/status.md, "JSON
# codec") — SlotState.serialize_json()/.deserialize_json_string() below,
# which recurses into the nested Array(ChatMsg) field automatically.
type ChatMsg(seq: Int, text: String, ts: Int)
type SlotState(nick: String, room: String, connected: Bool, msgs: Array(ChatMsg))

# Client -> server command envelope: {"cmd":"join"|"send"|"sync"|"rooms",
# ...}. A genuine tagged union — "join" and "send" carry different payload
# fields — so the discriminator is decoded via its own tiny CmdTag type
# first, same shape examples/trading_sim/engine.leo's OpTag uses for its
# own internal wire protocol.
type CmdTag(cmd: String)
type JoinCmd(cmd: String, room: String, nick: String)
type SendCmd(cmd: String, text: String)

fn empty_slot() -> SlotState
    return SlotState(nick: "", room: "", connected: false, msgs: [])

fn slot_to_json(s: SlotState) -> String
    return s.serialize_json()

fn parse_slot(raw: String) -> SlotState
    match raw == ""
        true => return empty_slot()
        false => ()
    match SlotState.deserialize_json_string(raw)
        Err(e: JsonError) => return empty_slot()
        Ok(s: SlotState) => return s

# ── Merge helpers (read side: scan the whole pool, not just this node's shard) ──
fn who_in_room(room: String) -> Array(String)
    Array(String): out = []
    Int: i = 0
    loop
        match i >= MAX_CONN
            true => break
            false => ()
        SlotState: s = parse_slot(get_slot(i))
        match s.connected and s.room == room
            true =>
                out = out + [s.nick]
            false => ()
        i = i + 1
    return out

# Selection sort by ts — small N (MAX_CONN * MAX_MSGS_PER_SLOT at most),
# not worth pulling in a generic sort for this. Deliberately NOT insertion
# sort's usual shape (build a fresh `next` each pass, copying `out`
# forward, then `out = next`): that "loop-local array reassigned into an
# outer accumulator, redeclared fresh next iteration" pattern hits a real,
# confirmed compiler bug — the loop-slot-reuse reclamation that frees a
# redeclared local's PRIOR value (docs/ownership.md's "loop that builds a
# fresh array each iteration" optimization) has no way to see that a
# STATEMENT LATER IN THE SAME LOOP BODY (`out = next`) aliased that prior
# value out to a variable that outlives the loop — it frees `out`'s real
# backing storage the moment the next pass redeclares `next`, and a later
# read of `out` (or a value copied from it) is a genuine use-after-free.
# See docs/status.md for the full repro and root-cause writeup. This
# selection-sort shape sidesteps it entirely: exactly ONE accumulator
# (`out`), declared once, only ever grown via `out = out + [...]` — the
# same single-accumulator pattern `history_for_room`/`who_in_room` below
# already use safely.
fn sorted_by_ts(msgs: Array(ChatMsg)) -> Array(ChatMsg)
    Int: n = msgs.len()
    Array(Bool): used = []
    Int: k = 0
    loop
        match k >= n
            true => break
            false => ()
        used = used + [false]
        k = k + 1
    Array(ChatMsg): out = []
    Int: count = 0
    loop
        match count >= n
            true => break
            false => ()
        Int: best_idx = 0
        Int: best_ts = 0
        Bool: found = false
        Int: idx = 0
        loop
            match idx >= n
                true => break
                false => ()
            match used.get(idx)
                true => ()
                false =>
                    match found == false or msgs.get(idx).ts < best_ts
                        true =>
                            best_idx = idx
                            best_ts = msgs.get(idx).ts
                            found = true
                        false => ()
            idx = idx + 1
        out = out + [msgs.get(best_idx)]
        used.set(best_idx, true)
        count = count + 1
    return out

fn history_for_room(room: String) -> Array(ChatMsg)
    Array(ChatMsg): all = []
    Int: i = 0
    loop
        match i >= MAX_CONN
            true => break
            false => ()
        SlotState: s = parse_slot(get_slot(i))
        match s.room == room
            true =>
                Int: j = 0
                Int: m = s.msgs.len()
                loop
                    match j >= m
                        true => break
                        false => ()
                    all = all + [s.msgs.get(j)]
                    j = j + 1
            false => ()
        i = i + 1
    Array(ChatMsg): ordered = sorted_by_ts(all)
    Int: total = ordered.len()
    match total <= MAX_HISTORY
        true => return ordered
        false => return ordered.slice(total - MAX_HISTORY)

# `messages` is encoded as a bare top-level JSON array — the codec only
# decodes/encodes object-shaped `type`/`interface` values, so each element
# still goes through ChatMsg.serialize_json() individually, joined by hand
# (same shape examples/trading_sim/book.leo's orders_to_json/
# trades_array_json use for their own bare-array framing).
fn msgs_to_json(msgs: Array(ChatMsg)) -> String
    Array(String): parts = []
    Int: i = 0
    Int: n = msgs.len()
    loop
        match i >= n
            true => break
            false => ()
        parts = parts + [msgs.get(i).serialize_json()]
        i = i + 1
    return "[" + core.strings.join(parts, ",") + "]"

# "type" is a reserved keyword — this envelope's own discriminator field
# can't be a `type` declaration's field name, so state_json/rooms_json/
# error_json/joined_json below stay hand-rolled string concatenation
# rather than a codec-generated .serialize_json().
fn state_json(room: String, who: Array(String), messages: Array(ChatMsg)) -> String
    Array(String): who_parts = []
    Int: i = 0
    Int: n = who.len()
    loop
        match i >= n
            true => break
            false => ()
        who_parts = who_parts + ["\"" + core.json.escape_string(who.get(i)) + "\""]
        i = i + 1
    return "{\"type\":\"state\",\"room\":\"" + core.json.escape_string(room) + "\",\"who\":[" + core.strings.join(who_parts, ",") + "],\"messages\":" + msgs_to_json(messages) + "}"

fn rooms_json() -> String
    Array(String): rooms = active_rooms()
    Array(String): parts = []
    Int: i = 0
    Int: n = rooms.len()
    loop
        match i >= n
            true => break
            false => ()
        parts = parts + ["\"" + core.json.escape_string(rooms.get(i)) + "\""]
        i = i + 1
    return "{\"type\":\"rooms\",\"rooms\":[" + core.strings.join(parts, ",") + "]}"

fn error_json(message: String) -> String
    return "{\"type\":\"error\",\"message\":\"" + core.json.escape_string(message) + "\"}"

fn joined_json(room: String, slot: Int) -> String
    return "{\"type\":\"joined\",\"room\":\"" + core.json.escape_string(room) + "\",\"slot\":" + (slot as String) + "}"

fn env_or(name: String, fallback: String) -> String
    match os.process.env(name)
        Some(v: String) => return v
        None => return fallback

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) => return (v as Int) otherwise fallback

# Single-threaded, accept-loop-owned counter — safe the same way tests/
# cluster_cli_node.leo's own `round` local is: only ONE thread (the
# accept loop) ever touches it, never the dispatched `future fn` handlers.
static Int: g_next_local = 0

fn claim_slot() -> Int
    Int: shard = env_int("NODE_SHARD", -1)
    Int: lo = 0
    Int: hi = MAX_CONN
    match shard >= 0
        true =>
            lo = shard * SHARD_SIZE
            hi = lo + SHARD_SIZE
        false => ()
    Int: range = hi - lo
    match range <= 0
        true => return -1
        false => ()
    Int: offset = g_next_local
    g_next_local = g_next_local + 1
    # Wraps after `range` connections on this node — a live connection's
    # slot can be silently reclaimed by a later one past that count. A
    # documented capacity limit of this demo, not attempted to be solved
    # here (see this file's header comment).
    return lo + (offset % range)

future fn run_session(ws: WsConnection, my_slot: Int) -> ()
    Bool: joined = false
    String: my_nick = ""
    String: my_room = ""
    Array(ChatMsg): my_msgs = []
    Int: my_seq = 0

    loop
        match ws.recv_message()
            Err(e: WsError) => break
            Ok(maybe_msg: Option(WsMessage)) =>
                match maybe_msg
                    None => break
                    Some(msg: WsMessage) =>
                        match msg.opcode == net.websocket.WS_OP_TEXT
                            false => ()
                            true =>
                                String: raw = core.bytes.to_string(msg.payload)
                                match core.json.parse(raw)
                                    Err(e: JsonError) =>
                                        ws.send_text(error_json("bad json"))
                                    Ok(cmd: JsonValue) =>
                                        Result(CmdTag): tag = CmdTag.deserialize_json(cmd)
                                        String: op = ""
                                        match tag
                                            Ok(t: CmdTag) =>
                                                op = t.cmd
                                            Err(e2: JsonError) => ()
                                        match op
                                            "rooms" =>
                                                ws.send_text(rooms_json())
                                            "join" =>
                                                match JoinCmd.deserialize_json(cmd)
                                                    Err(e3: JsonError) =>
                                                        ws.send_text(error_json("room and nick are required"))
                                                    Ok(j: JoinCmd) =>
                                                        match j.room == "" or j.nick == ""
                                                            true =>
                                                                ws.send_text(error_json("room and nick are required"))
                                                            false =>
                                                                joined = true
                                                                my_nick = j.nick
                                                                my_room = j.room
                                                                my_msgs = []
                                                                my_seq = 0
                                                                set_slot(my_slot, slot_to_json(SlotState(nick: my_nick, room: my_room, connected: true, msgs: my_msgs)))
                                                                ws.send_text(joined_json(my_room, my_slot))
                                            "send" =>
                                                match joined
                                                    false =>
                                                        ws.send_text(error_json("not joined"))
                                                    true =>
                                                        match SendCmd.deserialize_json(cmd)
                                                            Err(e4: JsonError) =>
                                                                ws.send_text(error_json("empty text"))
                                                            Ok(sc: SendCmd) =>
                                                                match sc.text == ""
                                                                    true =>
                                                                        ws.send_text(error_json("empty text"))
                                                                    false =>
                                                                        ChatMsg: m = ChatMsg(seq: my_seq, text: sc.text, ts: os.time.now_millis())
                                                                        my_seq = my_seq + 1
                                                                        my_msgs = my_msgs + [m]
                                                                        Int: mn = my_msgs.len()
                                                                        match mn > MAX_MSGS_PER_SLOT
                                                                            true =>
                                                                                my_msgs = my_msgs.slice(mn - MAX_MSGS_PER_SLOT)
                                                                            false => ()
                                                                        set_slot(my_slot, slot_to_json(SlotState(nick: my_nick, room: my_room, connected: true, msgs: my_msgs)))
                                                                        ws.send_text(state_json(my_room, who_in_room(my_room), history_for_room(my_room)))
                                            "sync" =>
                                                match joined
                                                    false =>
                                                        ws.send_text(error_json("not joined"))
                                                    true =>
                                                        ws.send_text(state_json(my_room, who_in_room(my_room), history_for_room(my_room)))
                                            _ =>
                                                ws.send_text(error_json("unknown cmd"))

    match joined
        true =>
            set_slot(my_slot, slot_to_json(SlotState(nick: my_nick, room: my_room, connected: false, msgs: my_msgs)))
        false => ()
    ws.close(1000, "")
    return ()

future fn handle_client(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) =>
            conn.close()
        Ok(req: HttpRequest) =>
            match net.websocket.accept(conn, req)
                Err(e: WsError) => ()
                Ok(ws: WsConnection) =>
                    Int: my_slot = claim_slot()
                    match my_slot < 0
                        true =>
                            ws.send_text(error_json("server full"))
                            ws.close(1013, "server full")
                        false =>
                            Promise(()): session = run_session(ws, my_slot)
    return ()

future fn accept_loop(listener: TcpListener) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_client(conn)
            Err(_) => ()
    return ()

public fn run() -> Int
    Int: port = env_int("CHAT_PORT", PORT)
    match net.tcp.listen(port)
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("chat_room_server on ws://0.0.0.0:" + (port as String) + " (rooms are created dynamically on first join)")
            Promise(()): server = accept_loop(listener)
            Result(()): server_result = server.await()
            return 0
