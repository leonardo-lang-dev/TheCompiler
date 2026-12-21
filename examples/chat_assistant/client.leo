module examples.chat_assistant.client

# A terminal client for server.leo: each line you type is a message; the
# assistant's checked sentences are printed as they arrive. With
# CHAT_SCRIPT="first message|second message" it sends those and exits.

import core.bytes
import core.json
import core.strings
import io.console
import net.websocket
import net.websocket_client
import os.process

type Out(kind: String, text: String)

sync fn url() -> String
    match os.process.env("CHAT_PORT")
        Some(p: String) => return "ws://127.0.0.1:" + p + "/"
        None => return "ws://127.0.0.1:8095/"

# Prints the answer to one message, until the server says it is done.
fn show_answer(client: WsClientConnection) -> Bool
    String: line = "assistant>"
    loop
        match client.recv_message()
            Err(e: WsError) => return false
            Ok(m: Option(WsMessage)) =>
                match m
                    None => return false
                    Some(msg: WsMessage) =>
                        match Out.deserialize_json_string(core.bytes.to_string(msg.payload))
                            Err(e: JsonError) => ()
                            Ok(o: Out) =>
                                match o.kind
                                    "text" =>
                                        line = line + " " + o.text
                                    "blocked" =>
                                        line = line + " [the rest of this answer was held back]"
                                    "error" =>
                                        line = line + " [the assistant failed: " + o.text + "]"
                                    "done" =>
                                        io.console.println(line)
                                        return true
                                    _ => ()
    return false

fn say(client: WsClientConnection, text: String) -> Bool
    io.console.println("you> " + text)
    Result(()): sent = client.send_text(text)
    return show_answer(client)

public fn run() -> Int
    match net.websocket_client.connect_ws(url())
        Err(e: WsError) =>
            io.console.eprintln("cannot connect to " + url() + ": " + e.message)
            return 1
        Ok(client: WsClientConnection) =>
            match os.process.env("CHAT_SCRIPT")
                Some(script: String) =>
                    Array(String): messages = core.strings.split(script, "|")
                    Int: i = 0
                    loop
                        match i >= messages.len()
                            true => break
                            false => ()
                        Bool: ok = say(client, messages[i])
                        i = i + 1
                None =>
                    io.console.println("connected to " + url() + "; type a message, an empty line to quit")
                    loop
                        match io.console.read_line()
                            None => break
                            Some(t: String) =>
                                match core.strings.trim(t) == ""
                                    true => break
                                    false =>
                                        Bool: ok = say(client, t)
            return 0
