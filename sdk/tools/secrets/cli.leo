# tools.secrets.cli — the crypto behind `leonardo-c secrets`
# (docs/ai-http-driver-design.md HD-9). Prebuilt once into
# runtime/secrets-tool/leonardo-secrets.zip; `leonardo-c secrets ...` runs
# it with the runtime and does the file writing itself (the key file is
# created with mode 0600, which the SDK has no call for).
#
# Input from the environment; the output is written to LEO_SECRETS_OUT
# (a file leonardo-c has created with mode 0600: stdout also carries the
# drivers' start-up lines). An error is one line on stderr starting with
# "secrets: " and a non-zero exit.
#   LEO_SECRETS_CMD=keygen               the key's text
#   LEO_SECRETS_CMD=pubkey LEO_SECRETS_KEY=<key file>
#                                        the key's public key
#   LEO_SECRETS_CMD=seal   LEO_SECRETS_TO=<public key, or a file holding
#                          it or the whole key> LEO_SECRETS_IN=<plain JSON>
#                                        the sealed text
#   LEO_SECRETS_CMD=open   LEO_SECRETS_KEY=<key file> LEO_SECRETS_IN=<sealed>
#                                        the plain JSON
module tools.secrets.cli

import crypto.sealed
import core.bytes
import core.json
import io.console
import os.fs
import os.process

fn fail(message: String) -> Int
    io.console.eprintln("secrets: " + message)
    return 1

fn env(name: String) -> String
    return os.process.env(name) otherwise ""

# Writes the result to LEO_SECRETS_OUT: 0, or an error's exit code.
fn emit(text: String) -> Int
    String: out = env("LEO_SECRETS_OUT")
    match os.fs.open_write(out)
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(text))
            f.close()
            return 0
        Err(e: IOError) => return fail("cannot write " + out + ": " + e.message)

fn read_text(path: String) -> Result(String)
    match os.fs.open_read(path)
        Ok(f: File) =>
            Array(Byte): b = f.read_all()
            f.close()
            return Ok(core.bytes.to_string(b))
        Err(e: IOError) => return Err(SealedError("cannot read " + path + ": " + e.message))

fn read_key(path: String) -> Result(SealKey)
    String: text = read_text(path) bail
    match crypto.sealed.key_from_text(text)
        Ok(k: SealKey) => return Ok(k)
        Err(e: SealedError) => return Err(SealedError(path + ": " + e.message))

public fn run() -> Int
    String: cmd = env("LEO_SECRETS_CMD")
    match cmd
        == "keygen" =>
            SealKey: k = crypto.sealed.new_key()
            return emit(crypto.sealed.key_to_text(k))
        == "pubkey" =>
            match read_key(env("LEO_SECRETS_KEY"))
                Ok(k: SealKey) =>
                    return emit(crypto.sealed.public_key_text(k) + "\n")
                Err(e: SealedError) => return fail(e.message)
        == "seal" =>
            String: to = env("LEO_SECRETS_TO")
            String: to_text = to
            match os.fs.exists(to)
                true =>
                    match read_text(to)
                        Ok(t: String) =>
                            to_text = t
                        Err(e: SealedError) => return fail(e.message)
                false => ()
            Array(Byte): pub = []
            match crypto.sealed.public_key_from_text(to_text)
                Ok(p: Array(Byte)) =>
                    pub = p
                Err(e: SealedError) => return fail("--to: " + e.message)
            String: plain = ""
            match read_text(env("LEO_SECRETS_IN"))
                Ok(t: String) =>
                    plain = t
                Err(e: SealedError) => return fail(e.message)
            # A node reads the content as a JSON object, a section per
            # driver: catch a mistake now, not at the node's start.
            match core.json.parse(plain)
                Ok(j: JsonValue) =>
                    match j.is_object()
                        false => return fail(env("LEO_SECRETS_IN") + " is not a JSON object (a section per driver: {\"ai\": {...}, \"rest\": {...}})")
                        true => ()
                Err(e: JsonError) => return fail(env("LEO_SECRETS_IN") + " is not JSON: " + e.message)
            match crypto.sealed.seal(core.bytes.from_string(plain), pub)
                Ok(sealed: String) =>
                    return emit(sealed)
                Err(e: SealedError) => return fail(e.message)
        == "open" =>
            String: key_path = env("LEO_SECRETS_KEY")
            match read_key(key_path)
                Ok(k: SealKey) =>
                    match read_text(env("LEO_SECRETS_IN"))
                        Ok(sealed: String) =>
                            match crypto.sealed.open(sealed, k)
                                Ok(plain: Array(Byte)) =>
                                    return emit(core.bytes.to_string(plain))
                                Err(e: SealedError) => return fail(env("LEO_SECRETS_IN") + ": " + e.message)
                        Err(e: SealedError) => return fail(e.message)
                Err(e: SealedError) => return fail(e.message)
        _ => return fail("unknown command '" + cmd + "' (keygen, pubkey, seal, open)")
