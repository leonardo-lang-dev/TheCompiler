# net.http_session — HTTP sessions (docs/http-session-design.md,
# docs/agent-plan.md M7).
#
# A session keeps values for one client across many HTTP requests: a
# login, a cart, a persistent agent's handle. The REST gateway finds or
# creates it (the `leo_session` cookie, or an `X-Leo-Session` header) and
# puts its id in the task context of the callable's call (S-D3), so any
# code in that call tree, on any node, reaches it:
#
#   match net.http_session.current()
#       None => ...                       # not in an HTTP request
#       Some(h: HttpSession) =>
#           Array(Item): cart = h.get("cart") as Array(Item) otherwise []
#           h.add("cart", (cart + [item]) as JsonValue)
#
# A value goes in as a JsonValue (`v as JsonValue`, a cast that can't
# fail) and comes out with a cast to the type the code expects; a missing
# key is JSON null, so `as Option(T)` gives None (S-D4). The values live in
# driver.network's session store (S-D1), shared by the cluster; a session
# expires after its idle timeout, 30 minutes unless the code says
# otherwise (S-D5).
#
# The store is reached through scheduler.c's leo_network_driver_session_*
# wrappers, which resolve driver.network's session functions by name
# (docs/driver-model.md §7): status 0 ok, anything else a driver.network
# without sessions.
module net.http_session

import core.json
import core.bytes
import runtime.core.ffi.TaskContext as TaskContext

extern sync
    fn leo_network_driver_session_new_id(status: *Int) -> String
    fn leo_network_driver_session_touch(id: String, status: *Int) -> Bool
    fn leo_network_driver_session_read(id: String, status: *Int) -> Array(Byte)
    fn leo_network_driver_session_write(id: String, values: Array(Byte), status: *Int) -> ()
    fn leo_network_driver_session_set_idle(id: String, ms: Int, status: *Int) -> ()
    fn leo_network_driver_session_end(id: String, status: *Int) -> ()
    fn leo_network_driver_session_regenerate(id: String, status: *Int) -> String
    fn leo_network_driver_session_moved(id: String, status: *Int) -> String
    fn leo_network_driver_session_set_default_idle(ms: Int, status: *Int) -> ()

# The loaded driver.network has no session functions (or broken ones).
exception SessionError

sync fn check(status: Int, what: String) -> ()
    match status == 0
        true => return ()
        false =>
            raise SessionError("driver.network has no usable session_" + what + " (status " + (status as String) + ")")

# The values of `sid` as a JSON object; {} when it holds nothing.
sync fn values_of(sid: String) -> JsonValue
    Int: st = 0
    Array(Byte): raw = leo_network_driver_session_read(sid, &st)
    check(st, "read")
    String: text = "{}"
    match raw.len() == 0
        true => ()
        false =>
            text = core.bytes.to_string(raw)
    match core.json.parse(text)
        Ok(v: JsonValue) =>
            match v.is_object()
                true => return v
                false => ()
        Err(e: JsonError) => ()
    match core.json.parse("{}")
        Ok(empty: JsonValue) => return empty
        Err(e2: JsonError) =>
            raise SessionError("internal: '{}' does not parse")

# `obj` as JSON text, without `skip`, and with `extra` (already a
# `"key":value` member) at the end when it isn't "".
sync fn object_text(obj: JsonValue, skip: String, extra: String) -> String
    String: out = "{"
    Bool: first = true
    Array(String): keys = obj.keys()
    Int: i = 0
    loop
        match i >= keys.len()
            true => break
            false => ()
        String: k = keys.get(i)
        match k == skip
            true => ()
            false =>
                match obj.get(k)
                    Some(v: JsonValue) =>
                        match first
                            true =>
                                first = false
                            false =>
                                out = out + ","
                        out = out + "\"" + core.json.escape_string(k) + "\":" + core.json.stringify(v)
                    None => ()
        i = i + 1
    match extra == ""
        true => ()
        false =>
            match first
                true => ()
                false =>
                    out = out + ","
            out = out + extra
    return out + "}"

sync fn write_values(sid: String, text: String) -> ()
    Int: st = 0
    leo_network_driver_session_write(sid, core.bytes.from_string(text), &st)
    check(st, "write")
    return ()

# The current request's session id becomes `fresh`, if `old` was it: the
# rest of the request, here and in the calls it makes, sees the change.
sync fn follow(old: String, fresh: String) -> ()
    match TaskContext.leo_task_ctx_session() == old
        true => TaskContext.leo_task_ctx_set_session(fresh)
        false => ()
    return ()

public interface HttpSession
    private construct
    String: sid

    # The session's id: what the client sends back (the `leo_session`
    # cookie). "" after invalidate().
    public sync fn id() -> String
        return sid

    # Replaces `key`'s value. The session's record is created by its first
    # write: a request that never writes leaves nothing in the store.
    public sync fn add(key: String, value: JsonValue) -> ()
        match sid == ""
            true => return ()
            false => ()
        String: member = "\"" + core.json.escape_string(key) + "\":" + core.json.stringify(value)
        write_values(sid, object_text(values_of(sid), key, member))
        return ()

    # `key`'s value, JSON null when the session has none.
    public sync fn get(key: String) -> JsonValue
        match values_of(sid).get(key)
            Some(v: JsonValue) => return v
            None =>
                match core.json.parse("null")
                    Ok(n: JsonValue) => return n
                    Err(e: JsonError) =>
                        raise SessionError("internal: 'null' does not parse")

    public sync fn remove(key: String) -> ()
        match sid == ""
            true => return ()
            false => ()
        JsonValue: values = values_of(sid)
        match values.get(key)
            None => return ()
            Some(v: JsonValue) =>
                write_values(sid, object_text(values, key, ""))
                return ()

    # Ends the session (logout): its values are gone and its id stops
    # working. The rest of the request has no session.
    public sync fn invalidate() -> ()
        match sid == ""
            true => return ()
            false => ()
        Int: st = 0
        leo_network_driver_session_end(sid, &st)
        check(st, "end")
        follow(sid, "")
        sid = ""
        return ()

    # The same values under a new id (after a login, against session
    # fixation, S-D7): the old id stops working, and the gateway sends the
    # new one back to the client.
    public sync fn regenerate() -> ()
        match sid == ""
            true => return ()
            false => ()
        Int: st = 0
        String: fresh = leo_network_driver_session_regenerate(sid, &st)
        check(st, "regenerate")
        follow(sid, fresh)
        sid = fresh
        return ()

    # This session's idle timeout, from now on.
    public sync fn set_idle_timeout(ms: Int) -> ()
        match sid == ""
            true => return ()
            false => ()
        Int: st = 0
        leo_network_driver_session_set_idle(sid, ms, &st)
        check(st, "set_idle")
        return ()

# The session of the HTTP request this code serves; None outside one
# (gRPC, a stream consumer, run()).
public sync fn current() -> Option(HttpSession)
    String: sid = TaskContext.leo_task_ctx_session()
    match sid == ""
        true => return None
        false => return Some(HttpSession(sid))

# The idle timeout of every session created from now on, cluster-wide.
public sync fn set_default_idle_timeout(ms: Int) -> ()
    Int: st = 0
    leo_network_driver_session_set_default_idle(ms, &st)
    check(st, "set_default_idle")
    return ()

# ── For an HTTP gateway ──────────────────────────────────────────────────
#
# Around each request: begin_request with the id the client sent ("" for
# none) enters the request's context and returns its session id; then the
# call; then end_request leaves the context and returns the id to send
# back (Set-Cookie), "" when there is nothing to send.

# A live id the client sent is the request's session; anything else gets
# a fresh id (an unknown or expired id is no session, S-D2), whose record
# is written only if the code stores something. "" when the loaded
# driver.network has no sessions: current() is then None.
public sync fn begin_request(sent: String) -> String
    String: sid = ""
    Int: st = 0
    Bool: live = false
    match sent == ""
        true => ()
        false =>
            live = leo_network_driver_session_touch(sent, &st)
    match live
        true =>
            sid = sent
        false =>
            match st == 0
                true =>
                    String: fresh = leo_network_driver_session_new_id(&st)
                    match st == 0
                        true =>
                            sid = fresh
                        false => ()
                false => ()
    TaskContext.leo_task_ctx_enter_session(sid)
    return sid

# `started` is what begin_request returned. The id to send back: the
# session's id at the end of the request (a regenerate made here, or one
# made on another node, which the old id's record tells), when it differs
# from what the client sent and the session holds something.
public sync fn end_request(sent: String, started: String) -> String
    String: now = TaskContext.leo_task_ctx_session()
    TaskContext.leo_task_ctx_leave()
    match started == "" or now == ""
        true => return ""
        false => ()
    Int: st = 0
    String: last = now
    match now == started
        true =>
            String: moved = leo_network_driver_session_moved(started, &st)
            match st == 0 and moved != ""
                true =>
                    last = moved
                false => ()
        false => ()
    match last == sent
        true => return ""
        false => ()
    match leo_network_driver_session_touch(last, &st)
        true => return last
        false => return ""
