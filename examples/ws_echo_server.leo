# examples/ws_echo_server.leo — a minimal, real WebSocket echo server,
# proving net.websocket end to end: an HTTP/1.1 GET request with the
# RFC 6455 upgrade headers gets a real 101 Switching Protocols response,
# then every subsequent text/binary message the client sends is echoed
# straight back until the client closes the connection.
#
# Same accept-loop shape as examples/pwa_https_server.leo (future fn
# handle_one + future fn accept_loop, hand-rolled listener.accept() loop
# — net.websocket has no serve()-style library entry point for the same
# future fn cross-module/closure-argument reasons net.http_server's own
# header comment documents): read one HTTP/1.1 request via net.
# http_server.read_request, hand it to net.websocket.accept to perform
# the handshake, then loop on ws.recv_message() until the peer closes.
#
# Run it:
#   leonardo-c run examples/ws_echo_server.leo
# then connect any RFC 6455 WebSocket client to ws://127.0.0.1:8081/.
module examples.ws_echo_server

import net.tcp
import net.http_server
import net.websocket
import core.bytes
import io.console
import os.time

const Int: PORT = 8081

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) =>
            conn.close()
        Ok(req: HttpRequest) =>
            match net.websocket.accept(conn, req)
                Err(e: WsError) => ()
                Ok(ws: WsConnection) =>
                    loop
                        match ws.recv_message()
                            Err(e: WsError) => break
                            Ok(maybe_msg: Option(WsMessage)) =>
                                match maybe_msg
                                    None => break
                                    Some(msg: WsMessage) =>
                                        match msg.opcode == net.websocket.WS_OP_TEXT
                                            true => ws.send_text(core.bytes.to_string(msg.payload))
                                            false => ws.send_binary(msg.payload)
    return ()

future fn accept_loop(listener: TcpListener) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn)
            Err(_) => ()
    return ()

public fn run() -> Int
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (PORT as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("ws echo server on ws://127.0.0.1:" + (PORT as String))
            Promise(()): server = accept_loop(listener)
            Result(()): server_result = server.await()
            return 0
