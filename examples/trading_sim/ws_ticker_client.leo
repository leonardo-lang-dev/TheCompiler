# examples/trading_sim/ws_ticker_client.leo — a minimal real WebSocket
# client proving the trading-sim's live market-data feed end to end (same
# net.websocket_client proof shape as examples/ws_echo_client.leo):
# connects to a running examples/trading_sim/main.leo, reads a handful of
# ticker snapshots, prints each, then closes cleanly.
#
# Run it (in a second terminal, after starting examples/trading_sim/main.leo):
#   leonardo-c run examples/trading_sim/ws_ticker_client.leo
module examples.trading_sim.ws_ticker_client

import net.websocket_client
import net.websocket
import core.bytes
import io.console
import os.process

const Int: DEFAULT_PORT = 8090

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int)       => return n
                Err(bad: String) => return fallback

public fn run() -> Int
    Int: port = env_int("PORT", DEFAULT_PORT)
    String: url = "ws://127.0.0.1:" + (port as String) + "/ws/ticker"

    match net.websocket_client.connect_ws(url)
        Err(e: WsError) =>
            io.console.eprintln("connect_ws failed: " + e.message)
            return 1
        Ok(client: WsClientConnection) =>
            io.console.println("connected to " + url)
            Int: i = 0
            loop
                match i >= 3
                    true => break
                    false => ()
                match client.recv_message()
                    Err(e: WsError) =>
                        io.console.eprintln("recv failed: " + e.message)
                        return 2
                    Ok(maybe: Option(WsMessage)) =>
                        match maybe
                            None =>
                                io.console.eprintln("server closed unexpectedly")
                                return 3
                            Some(msg: WsMessage) =>
                                io.console.println("tick " + (i as String) + ": " + core.bytes.to_string(msg.payload))
                i = i + 1
            client.close(1000, "")
            io.console.println("closed cleanly")
            return 0
