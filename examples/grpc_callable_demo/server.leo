# examples/grpc_callable_demo/server.leo — the bootstrap: binds a TLS+
# ALPN listener via `driver.rpc_gateway` and blocks serving requests.
# Owns no application logic of its own -- the actual `callable` fns live
# in service.leo (this same directory), built into the same package (see
# run_demo.sh). `driver.rpc_gateway.listen()` enumerates every `callable`
# entry across the WHOLE loaded package's Symbol Table, not just this
# module's own declarations, so nothing here needs to `import
# examples.grpc_callable_demo.api` for its three functions to be
# served.
module examples.grpc_callable_demo.server

import driver.rpc_gateway
import os.process
import io.console

fn env_or(name: String, fallback: String) -> String
    match os.process.env(name)
        Some(v: String) => return v
        None => return fallback

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int) => return n
                Err(_) => return fallback

sync fn run() -> Int
    Int: port = env_int("PORT", 50551)
    String: cert_path = env_or("CERT_PATH", "server.pem")
    String: key_path = env_or("KEY_PATH", "server.key")
    io.console.eprintln("examples.grpc_callable_demo.server: listening on :" + (port as String))
    match driver.rpc_gateway.listen(port, cert_path, key_path)
        Ok(_) => return 0
        Err(_) =>
            io.console.eprintln("examples.grpc_callable_demo.server: listen() failed")
            return 1
