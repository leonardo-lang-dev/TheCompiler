module examples.chat_assistant.server

# A chat server over WebSocket. One connection is one conversation, with
# its own persistent agent (assistant.leo). Each message the customer sends
# is a turn of that agent; its answer comes as a stream (`prompt_tokens`),
# which this server reads itself: every sentence passes `allowed` before the
# customer sees it.
#
# When a sentence is held back, or the turn fails part way, the agent is told
# to forget that turn (`forget_last`), so the next answer doesn't build on
# what the customer never saw.
#
# The server sends one JSON object per WebSocket message:
#   {"kind": "text",    "text": "<a sentence that passed>"}
#   {"kind": "blocked", "text": ""}          the rest of the answer was held back
#   {"kind": "error",   "text": "<kind>"}    the turn failed (AgentError kind)
#   {"kind": "done",    "text": ""}          the answer is complete

import ai.core
import core.bytes
import core.json
import core.strings
import examples.chat_assistant.assistant as shop
import io.console
import net.http_server
import net.tcp
import net.websocket
import os.process

type Out(kind: String, text: String)

# Your checks go here. This example holds back a sentence that mentions a
# password or a card number; a real one would call your moderation service.
sync fn allowed(sentence: String) -> Bool
    String: s = core.strings.to_lower(sentence)
    match core.strings.contains(s, "password") or core.strings.contains(s, "card number")
        true => return false
        false => return true

sync fn send(ws: WsConnection, kind: String, text: String) -> ()
    Result(()): sent = ws.send_text(Out(kind, text).serialize_json())
    return ()

# A sentence is complete when the text so far ends with . ! ? or a line break.
sync fn ends_sentence(text: String) -> Bool
    String: t = core.strings.trim_end(text)
    return core.strings.ends_with(t, ".") or core.strings.ends_with(t, "!") or core.strings.ends_with(t, "?") or core.strings.ends_with(text, "\n")

# One turn: the agent's answer, sentence by sentence, each checked first.
# `local`: the WebSocket lives on this node, so the function runs here.
local fn answer(ws: WsConnection, a: PersistentAgent(Assistant), message: String) -> ()
    Cursor(Result(String)): tokens = a.prompt_tokens(message, []).subscribe()
    String: pending = ""
    # "ok", "blocked" (a sentence failed the checks) or "failed" (the turn did)
    String: outcome = "ok"
    loop
        match tokens.read()
            None => break
            Some(r: Result(String)) =>
                match r
                    Ok(t: String) =>
                        pending = pending + t
                        match ends_sentence(pending)
                            false => ()
                            true =>
                                match allowed(pending)
                                    true =>
                                        send(ws, "text", core.strings.trim(pending))
                                        pending = ""
                                    false =>
                                        outcome = "blocked"
                                        break
                    Err(e: AgentError) =>
                        outcome = "failed"
                        send(ws, "error", e.kind)
                        break
    # What is left after the last token: a sentence without its final dot.
    match outcome == "ok" and core.strings.trim(pending) != ""
        true =>
            match allowed(pending)
                true => send(ws, "text", core.strings.trim(pending))
                false =>
                    outcome = "blocked"
        false => ()
    match outcome == "blocked"
        true => send(ws, "blocked", "")
        false => ()
    # The customer didn't see the whole turn: the agent forgets it. It waits
    # for the turn to end on the AI node, then puts the agent back as it was.
    match outcome == "ok"
        false =>
            match a.forget_last()
                Ok(b: Bool) => ()
                Err(e: AgentError) => io.console.eprintln("forget_last: " + e.kind)
        true => ()
    send(ws, "done", "")
    return ()

local fn converse(ws: WsConnection, customer: String) -> ()
    match shop.Assistant(customer) keep alive
        Err(e: AgentError) =>
            send(ws, "error", e.kind)
            ws.close(1011, "no assistant: " + e.kind)
            return ()
        Ok(a: PersistentAgent(Assistant)) =>
            loop
                match ws.recv_message()
                    Err(e: WsError) => break
                    Ok(m: Option(WsMessage)) =>
                        match m
                            None => break
                            Some(msg: WsMessage) =>
                                match msg.opcode == net.websocket.WS_OP_TEXT
                                    true => answer(ws, a, core.bytes.to_string(msg.payload))
                                    false => ()
            # The customer left: free the agent now rather than at its idle timeout.
            Bool: closed = a.close()
    return ()

future fn chat(conn: TcpConnection, n: Int) -> ()
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) =>
            conn.close()
        Ok(req: HttpRequest) =>
            match net.websocket.accept(conn, req)
                Err(e: WsError) => ()
                Ok(ws: WsConnection) =>
                    converse(ws, "customer-" + (n as String))
    return ()

future fn accept_loop(listener: TcpListener) -> ()
    Int: n = 0
    loop
        match listener.accept()
            Ok(conn) =>
                n = n + 1
                Promise(()): handled = chat(conn, n)
            Err(_) => ()
    return ()

fn port() -> Int
    match os.process.env("CHAT_PORT")
        Some(p: String) => return (p as Int) otherwise 8095
        None => return 8095

public fn run() -> Int
    match ai.core.wait_for("examples.chat_assistant.assistant.Assistant", 60000)
        false =>
            io.console.eprintln("no AI node runs the assistant: start one first (README.md)")
            return 1
        true => ()
    match net.tcp.listen(port())
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (port() as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("chat server on ws://127.0.0.1:" + (port() as String) + "/")
            Promise(()): server = accept_loop(listener)
            Result(()): ended = server.await()
            return 0
