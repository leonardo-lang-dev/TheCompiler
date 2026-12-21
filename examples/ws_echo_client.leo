# examples/ws_echo_client.leo — a minimal, real WebSocket client, proving
# net.websocket_client end to end: connects to a running WS echo server
# (examples/ws_echo_server.leo by default), sends a couple of messages,
# prints each reply, then closes cleanly.
#
# Run it (in a second terminal, after starting ws_echo_server.leo):
#   leonardo-c run examples/ws_echo_client.leo
module examples.ws_echo_client

import net.websocket_client
import net.websocket
import core.bytes
import io.console

const Int: PORT = 8081

public fn run() -> Int
    match net.websocket_client.connect_ws("ws://127.0.0.1:" + (PORT as String) + "/")
        Err(e: WsError) =>
            io.console.eprintln("connect_ws failed: " + e.message)
            return 1
        Ok(client: WsClientConnection) =>
            io.console.println("connected to ws://127.0.0.1:" + (PORT as String) + "/")

            client.send_text("hello from ws_echo_client")
            match client.recv_message()
                Err(e: WsError) =>
                    io.console.eprintln("recv failed: " + e.message)
                    return 2
                Ok(maybe1: Option(WsMessage)) =>
                    match maybe1
                        None =>
                            io.console.eprintln("server closed unexpectedly")
                            return 3
                        Some(msg1: WsMessage) =>
                            io.console.println("reply 1: " + core.bytes.to_string(msg1.payload))

            client.send_text("second message")
            match client.recv_message()
                Err(e: WsError) =>
                    io.console.eprintln("recv failed: " + e.message)
                    return 4
                Ok(maybe2: Option(WsMessage)) =>
                    match maybe2
                        None =>
                            io.console.eprintln("server closed unexpectedly")
                            return 5
                        Some(msg2: WsMessage) =>
                            io.console.println("reply 2: " + core.bytes.to_string(msg2.payload))

            client.close(1000, "")
            io.console.println("closed cleanly")
            return 0
