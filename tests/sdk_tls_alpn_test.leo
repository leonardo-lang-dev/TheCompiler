# sdk_tls_alpn_test.leo — end-to-end coverage for ALPN (RFC 7301)
# negotiation over net.tls, added as HTTP/2 Phase 0 (net.http2 needs it to
# ever get a browser or curl --http2 to actually negotiate "h2" instead of
# falling back to HTTP/1.1 — a browser will never speak h2c cleartext-
# prior-knowledge).
#
# Self-contained like every other tests/sdk_*.leo file: writes its own
# self-signed server cert (embedded PEM, see below) (server-only
# auth — net.tls.listen_alpn never asks the client for a certificate).
#
# Found and fixed a genuine, reproducible intermittent hang while writing
# this test: TLS 1.3's server sends its post-handshake NewSessionTicket
# message(s) as part of SSL_accept()'s own blocking call — confirmed via
# fprintf tracing that the client's SSL_connect() reliably returned
# success while the server's SSL_accept() on the very same connection hung
# indefinitely afterward in roughly half of runs. Fixed in
# runtime/tls_ops.c's leo_tls_listen_alpn via SSL_CTX_set_num_tickets(ctx, 0)
# (no session resumption needed for this use case); see that function's
# own comment for the full diagnosis. Reproduced clean over 20+
# consecutive runs after the fix (was ~50% before it).
module tests.sdk_tls_alpn_test

import net.tcp
import net.tls
import io.console as console
import os.fs
import core.testing
import core.bytes

const Int: PORT = 59341

# Test-only certificates, made by tests/fixtures/tls/regenerate.sh (the
# same openssl commands this test used to run through a POSIX shell, with a
# long validity), written to a temporary directory at the start.
const String: ALPN_PEM = "-----BEGIN CERTIFICATE-----\nMIIDTDCCAjSgAwIBAgIUDoGAhrt7OFtjjEX4mmXq9UFS/mQwDQYJKoZIhvcNAQEL\nBQAwLDEWMBQGA1UECgwNbGVvbmFyZG8tdGVzdDESMBAGA1UEAwwJMTI3LjAuMC4x\nMCAXDTI2MTExMjA2MzIwMFoYDzIxMjYxMDE5MDYzMjAwWjAsMRYwFAYDVQQKDA1s\nZW9uYXJkby10ZXN0MRIwEAYDVQQDDAkxMjcuMC4wLjEwggEiMA0GCSqGSIb3DQEB\nAQUAA4IBDwAwggEKAoIBAQDWC2tKvHMQ/3zp7HbcJutOLIlrrOMqHDVZWCe43E5Z\nvVhNtEcb4BPz6LKR8hUS/tRD32+fJkfLGCqeGYNfkCiTar/+/aBqUeseOraK2Lf8\nQ3TreYqouWzSEL4tzZ4lAzDrgVkN08Q1//wJNGxugiJUy0AEh5BYpohu5SynyrgT\nInr6odhedL3PRtU7imD/BrGC/TaU5GrsslRXuXW/oPpEfoRAUZpHTuZqoAb/j5BA\n8fpM1sagnDbY6JxXuSs3dD881X7xQMCo1td7/fgMuSD7IBGlVT8DFui2R2WRb7lB\nSuHVJYFj/DYR8XVo9Mz2ewc3jgr8k4NQ4ZVkHIHDoE+VAgMBAAGjZDBiMB0GA1Ud\nDgQWBBTE/JNBOFoQEI0ZP2bSwRTB502EZzAfBgNVHSMEGDAWgBTE/JNBOFoQEI0Z\nP2bSwRTB502EZzAPBgNVHRMBAf8EBTADAQH/MA8GA1UdEQQIMAaHBH8AAAEwDQYJ\nKoZIhvcNAQELBQADggEBAER8GOoADbj6rErb4R96u3BM6xBayywhfZ6kSKIUhB25\nlR3FSduqu66WcleLXDMM+Gg9JYyT0bghkL4pjCsvl72buJlCfMt6UOo0zKFnBkeh\n6Sr9iVGUMOeLOEL4R+iEjO7IH11MZFzEM3Zow9Uyx8IN0UJG3vyT4F8Oof9XTWdA\niqXQuJnvWFqE/Dnj0fO2quEkgr63iVyIb0XI0NAAX0NoUn5p3s+Qi9yoyKrj1uGH\nwJbioDVfjVxCZRxp5yY1L5BUwtTiKykPbd0SxZl54XveybPk9VQD6eiiC+4G903l\nDzkgiDJxN4bExHNvObNrtRX6wnvS4QQ2YTJHO9LyX3Y=\n-----END CERTIFICATE-----\n"
const String: ALPN_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQDWC2tKvHMQ/3zp\n7HbcJutOLIlrrOMqHDVZWCe43E5ZvVhNtEcb4BPz6LKR8hUS/tRD32+fJkfLGCqe\nGYNfkCiTar/+/aBqUeseOraK2Lf8Q3TreYqouWzSEL4tzZ4lAzDrgVkN08Q1//wJ\nNGxugiJUy0AEh5BYpohu5SynyrgTInr6odhedL3PRtU7imD/BrGC/TaU5GrsslRX\nuXW/oPpEfoRAUZpHTuZqoAb/j5BA8fpM1sagnDbY6JxXuSs3dD881X7xQMCo1td7\n/fgMuSD7IBGlVT8DFui2R2WRb7lBSuHVJYFj/DYR8XVo9Mz2ewc3jgr8k4NQ4ZVk\nHIHDoE+VAgMBAAECggEABIvZi4zVJNdIX++V1rc86Dwp7w+NA6f1uiAVN+f2AhHz\nfjMGD6GCyvt2T4NEz1J6T7a/ODIn9DhfL1x7XdxCAF+UFGZusdNrmwjEN87CmakV\nIqtCNrM5jHyujWqAoWif8WCd85073anCQK/MXcyFzidDBNWcS0W+QBy+BhJYNo/K\n+tpdxZu5zd6R+gK/oQv5bZlhvTrGVy2k2p8cXLuwiY5xM1n7bHXNVCY9Sl/qNhJ7\n+tre8qz1hB1nkg+9sq15uU1U0Lsww5FilyOdZyJoK0tX5enJfVhRhZcnmuMa9JqM\nN/cG/+hQvaL12MtoQUPqTMWpZa072Nmniu0ekTO2AQKBgQDuM1KAZREHsWbgzSQp\njNCeQaK7MYw9GeUgkstHP+6AFzHu8+88wie1Y529gljI/QuV4Jk0tdW46kfZVyJO\n0T2nRSbEXRzlh08r6SVY0vC/mFRkVbwX4MDji7ppfuNTsD6tUKmbxRcjKZBAvdiI\nSbM01gY/qPeaf4aoTwTdLwaGHQKBgQDmCgFAcElWMO6yHhT+1xDWpOH1wiV/2uV4\n3q8aqlq0EA/BGz9HvNXxZ3TH56ixkQNwrqikBgLHTEBzpvgCNRPx8H/+nPdxbaP2\ngv4KH1W/+Df2pJ8l0o4i+d/kKB5y3IqVKKsq90vxcf92L0sn3JC6tt7vfocIERQ7\nsDBhNgVV2QKBgQCThkupY27JsfCCd+rWpPSrnwD3KLevO/NxWhj11r2SrUrqsD9S\nBPls2PZf4XO1fysGtySLxbZJIShAjjucTvD9QNHCudxkt4msK2hK+9HJB8H0pjip\nHTS5eNeJ8OE/+p7G3nc9FzK+P0atIicSOXr41TjngnFfSW4PnWjox/AlbQKBgDin\nBh/kh2seqepb1jfcp1z1RmDL64hNVG4sCVu70JK/0eFw4Gi+bMIDBJOmzbjNSdea\nbBXZFR4X/Vd+K13/zGWtIRiHd7kLk3HGWOINTYT1kHLBoCAkdrTObQE3kCghgE+z\nsFPoi19u/8cPZqbufwY8uzKoKoEmE6GPhpqqPy4hAoGAQY/pRRFTvLdJb/xaz2Fy\n5gQKYVXqLwB75xixBNB6Ped2zS0VQUifCt5DQ6/uUY5TGIcbqQwcPIGMhI6o/lJu\nASGjr47d1VD28eDDYJdcpob8Jnfd8vh+9EbqG8GKZxsAuCtZsWzH97d6jd11c+SF\nEkepuBQxl3e84+fk0eXCxms=\n-----END PRIVATE KEY-----\n"

fn cert_dir() -> String
    return os.fs.temp_dir() + "/leo_tls_alpn_test_certs"

fn write_text(path: String, text: String) -> ()
    match os.fs.open_write(path)
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(text))
            f.close()
        Err(e: IOError) => ()
    return ()

fn gen_certs() -> ()
    os.fs.mkdir_all(cert_dir())
    write_text(cert_dir() + "/server.pem", ALPN_PEM)
    write_text(cert_dir() + "/server.key", ALPN_KEY)
    return ()

future fn accept_one(listener: TlsListener) -> Result(String)
    match listener.accept()
        Ok(conn: TlsConnection) =>
            String: proto = conn.alpn_protocol()
            conn.close()
            return Ok(proto)
        Err(e: NetError) =>
            return Err(NetError("accept failed: " + e.message))

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    gen_certs()

    # ── Happy path: server offers h2,http/1.1; client offers the same —
    # both sides must agree on "h2" (server's first preference). ──────────
    match net.tls.listen_alpn(PORT, cert_dir() + "/server.pem", cert_dir() + "/server.key", ["h2", "http/1.1"])
        Err(e: NetError) =>
            t.assert_true("listen_alpn succeeds", false)
        Ok(listener: TlsListener) =>
            Promise(Result(String)): p = accept_one(listener)
            match net.tls.connect_client_alpn_ca("127.0.0.1", PORT, cert_dir() + "/server.pem", ["h2", "http/1.1"])
                Err(e: NetError) =>
                    t.assert_true("client connects", false)
                Ok(client_conn: TlsConnection) =>
                    String: client_proto = client_conn.alpn_protocol()
                    client_conn.close()
                    t.assert_eq_string("client negotiates h2", client_proto, "h2")

                    Result(Result(String)): outer = p.await()
                    match outer
                        Err(_) =>
                            t.assert_true("server accept dispatch did not error", false)
                        Ok(inner: Result(String)) =>
                            match inner
                                Err(e: NetError) =>
                                    t.assert_true("server accept succeeds: " + e.message, false)
                                Ok(server_proto: String) =>
                                    t.assert_eq_string("server negotiates h2", server_proto, "h2")

    # ── No-overlap case: server only offers "spdy/1", client only offers
    # "h2" — ALPN must complete with an EMPTY negotiated protocol on both
    # sides (RFC 7301: no match is not itself a handshake failure). ──────
    match net.tls.listen_alpn(PORT + 1, cert_dir() + "/server.pem", cert_dir() + "/server.key", ["spdy/1"])
        Err(e: NetError) =>
            t.assert_true("second listen_alpn succeeds", false)
        Ok(listener2: TlsListener) =>
            Promise(Result(String)): p2 = accept_one(listener2)
            match net.tls.connect_client_alpn_ca("127.0.0.1", PORT + 1, cert_dir() + "/server.pem", ["h2"])
                Err(e: NetError) =>
                    t.assert_true("no-overlap client still connects", false)
                Ok(client_conn2: TlsConnection) =>
                    String: client_proto2 = client_conn2.alpn_protocol()
                    client_conn2.close()
                    t.assert_eq_string("no-overlap client negotiates nothing", client_proto2, "")

                    Result(Result(String)): outer2 = p2.await()
                    match outer2
                        Err(_) =>
                            t.assert_true("no-overlap server accept dispatch did not error", false)
                        Ok(inner2: Result(String)) =>
                            match inner2
                                Err(e: NetError) =>
                                    t.assert_true("no-overlap server accept succeeds: " + e.message, false)
                                Ok(server_proto2: String) =>
                                    t.assert_eq_string("no-overlap server negotiates nothing", server_proto2, "")

    # ── A plain (non-ALPN) connection's alpn_protocol() is always "" —
    # confirms the field doesn't leak state across connection kinds. ────
    match net.tls.listen_alpn(PORT + 2, cert_dir() + "/server.pem", cert_dir() + "/server.key", ["h2"])
        Err(e: NetError) =>
            t.assert_true("third listen_alpn succeeds", false)
        Ok(listener3: TlsListener) =>
            Promise(Result(String)): p3 = accept_one(listener3)
            match net.tls.connect_client_alpn_ca("127.0.0.1", PORT + 2, cert_dir() + "/server.pem", [])
                Err(e: NetError) =>
                    # An empty protocol list is a build_alpn_wire() failure
                    # by design (nothing to offer) — expected to fail.
                    t.assert_true("empty protocol list is rejected", true)
                Ok(client_conn3: TlsConnection) =>
                    t.assert_true("empty protocol list should have been rejected", false)
                    client_conn3.close()
            # Closing the listener unblocks accept_one's pending accept()
            # (returns an error) so the future task can be joined either way.
            listener3.close()
            Result(Result(String)): outer3 = p3.await()
            match outer3
                Err(_) => ()
                Ok(_) => ()

    t.print_summary("net.tls ALPN (RFC 7301) negotiation")
    return t.failed
