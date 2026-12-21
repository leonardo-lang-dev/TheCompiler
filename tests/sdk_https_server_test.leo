# sdk_https_server_test.leo — end-to-end coverage for net.https_server (the
# TlsConnection-typed twin of net.http_server, docs/status.md's "PWA
# support" writeup), mirroring tests/sdk_http_server_test.leo's shape but
# over a real mTLS handshake instead of plain TCP.
#
# Fully self-contained, like every other tests/sdk_*.leo file (no external
# shell-script setup step required by tests/run_sdk_tests.sh): writes its
# own throwaway CA + server/client leaf certs, embedded below as PEM
# (made by tests/fixtures/tls/regenerate.sh), to a temporary directory,
# rather than reading files by a repo-relative path (this file's CWD when
# run isn't guaranteed to be the repo root) or running openssl through a
# POSIX shell (which Windows doesn't have).
#
# net.http.request()'s own https:// support only ever does
# net.tls.connect_client (system trust store) — useless against a
# self-signed test cert — so the client side here uses net.tls.connect
# directly (mTLS, CA-pinned) plus net.http's now-public
# build_request_bytes/parse_response_bytes to build/parse real HTTP/1.1
# bytes without hand-rolling that logic again.
module tests.sdk_https_server_test

import net.tcp
import net.tls
import net.http
import net.https_server
import net.http_server
import core.strings
import core.bytes
import core.testing
import os.fs

const Int: PORT = 59234

# Test-only certificates, made by tests/fixtures/tls/regenerate.sh (the
# same openssl commands this test used to run through a POSIX shell, with a
# long validity), written to a temporary directory at the start.
const String: CA_PEM = "-----BEGIN CERTIFICATE-----\nMIIDLTCCAhWgAwIBAgIUKFzj0o5+EOmDNH/gbO2ps4wxggYwDQYJKoZIhvcNAQEL\nBQAwJTEWMBQGA1UECgwNbGVvbmFyZG8tdGVzdDELMAkGA1UEAwwCY2EwIBcNMjYx\nMTEyMDYzMTU5WhgPMjEyNjEwMTkwNjMxNTlaMCUxFjAUBgNVBAoMDWxlb25hcmRv\nLXRlc3QxCzAJBgNVBAMMAmNhMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKC\nAQEA6gqDWIV135iHKI23LBGFomSeAi6sGJG4p356pX1G/C4daVebxil3WzUXjF07\n91ZtXAMFzuSViW0sE94vQ/YaUP1CLGTqwmTZP4s4F6K2Hs4B/g958cbZ8QPKFn0Z\n/SwCbX0LnG7rXI8+4m33Cr0yzRoWZG2yrBU6HnIejR5fOHHIuPLVTn6NqJ+jt85t\n1IcGCRmnmj06rRUZ8l8ve6GheAqOGiyEKCi4avuMrbKuQEnFhe/fO80T2wlKp5xM\nHlpB+36TZOYoTxNPSitVp+pCpawdZowoQG0ZL+UVPSX+uxp2IfVVTFA2syFLWm6Y\nusN0QLyDCMRReqc6NDfDWe5ppQIDAQABo1MwUTAdBgNVHQ4EFgQUCfRKmINZ4/li\ny0jOItSAo2WZ028wHwYDVR0jBBgwFoAUCfRKmINZ4/liy0jOItSAo2WZ028wDwYD\nVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEAMYV0CXgDf7Z5A780EfLh\nt8RAny5SN+j2egdiAnuTl9JK+N5H6EuXLUtT000P2e7dec068C+27f5OWNl6gMyo\ntGkcqKVx3XVZUGgprH0QohZJP4af1kvtb/SNB48bwrTza8/CCV+McaIp2P87uTvL\nCO55JCBMzp6huvTWH05P1qFKg+NlujYK2YEIgvZey1Rj8UxxyIGqxolq/IliX0XC\nXfhCSxIXhId7F5/yur12rbMCL67C64CgRIgbsCD0mdz6Jp4BTtGGEiQ8o8v17u0a\nKDpUIRAm8/bm2dQmnFPNxqx+cyjIv/WLiEwlUGXZFzgq9pOdfgroP1NCc4Awe1/X\nkA==\n-----END CERTIFICATE-----\n"
const String: SERVER_PEM = "-----BEGIN CERTIFICATE-----\nMIIC1zCCAb8CFGscQsfzf/CB/XXlSgiCcLWN77fCMA0GCSqGSIb3DQEBCwUAMCUx\nFjAUBgNVBAoMDWxlb25hcmRvLXRlc3QxCzAJBgNVBAMMAmNhMCAXDTI2MTExMjA2\nMzE1OVoYDzIxMjYxMDE5MDYzMTU5WjApMRYwFAYDVQQKDA1sZW9uYXJkby10ZXN0\nMQ8wDQYDVQQDDAZzZXJ2ZXIwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIB\nAQC2j9f6yIQIcRk7ghLMv4hGTf3Zzei1LebS541I5+hkkm9uav9/IwGw9bwKHDDb\nsghLyvEykTvTiPKOiHMlQCLfcysB9I03WK5va3jH2zDuETBURuItjZ37qS8bl7FI\n/nVUGhI4x1Y7F/BU5+V1bzukbr0YBgSxsSYpJpZc+zSGziClZTJzzWylIaPF06wt\nZlaG/B90mTqx3nMzZybxrE7zzaBLlGJQwhWd6jb9WxuGbSKCbRjFeTqgYa9IDi/1\ngDVgxaawBgXDiVbc/Ildp6xktMdwP9j7jGbB26iWFl5JXu3li8FFDWdA70D57ORv\nT6wczVneNIvPdknoTXmXtGNnAgMBAAEwDQYJKoZIhvcNAQELBQADggEBABWGiUoC\n+Zm9I4mlzq0KYJs4c9GR5aAl5q/6HY9rvEG+Pq1xv5fMPki5efI2jrMeugbQuyyz\ndL6dRCqb1K5SHMw0lHu54p5VC6WFuYwWDCSAL+db6lkRxtTBdmkeqhmyG/EJw3J+\ns9FwwVVsbFuutMyaW4tm+0cDV0pPjecaQFGqDn+MME5qImzMXEX4lqSaJ6E69eIT\nBt20JeaEqMxII1aGlvbL8hMV7uJ84M5a8NnSY/JGV2rv7GlJ5EBXwSFORyPF39t0\nClqjF9e2BhdTjfiDPFHpN+w9kNtJXmHr+5rzWkv4M15Ntp4hZ3dDJcXT6uvXgttT\nJmShZ6NhhrhxmhA=\n-----END CERTIFICATE-----\n"
const String: SERVER_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC2j9f6yIQIcRk7\nghLMv4hGTf3Zzei1LebS541I5+hkkm9uav9/IwGw9bwKHDDbsghLyvEykTvTiPKO\niHMlQCLfcysB9I03WK5va3jH2zDuETBURuItjZ37qS8bl7FI/nVUGhI4x1Y7F/BU\n5+V1bzukbr0YBgSxsSYpJpZc+zSGziClZTJzzWylIaPF06wtZlaG/B90mTqx3nMz\nZybxrE7zzaBLlGJQwhWd6jb9WxuGbSKCbRjFeTqgYa9IDi/1gDVgxaawBgXDiVbc\n/Ildp6xktMdwP9j7jGbB26iWFl5JXu3li8FFDWdA70D57ORvT6wczVneNIvPdkno\nTXmXtGNnAgMBAAECggEAFez6tIzmhpkGvcXmeh66wC7XwRPg0fm8UjIrHslzeLi5\nl1pUazGKH3Wz6sbt+0TLiEbMZxVYSRSWhRXQNnYYehu725VCbJZDBPC0ZdRmcQEx\ne72zpmLuyW3NUZQLX8fn0Xz8GUOfkKNUYu4i+dKtKBeAsGTwpWKwQZr3zh0BdvsQ\nlAtnECHjumpNeI+T9KrHl2KxULCMJDP17T9mP+XFg19iTivRMB8wcGTbvaVp7y0u\nJB+VMz5OrDgyznAkb8RSE+y0vKXePLKc2uBSA5rk8AknsCSO99wnJwqC9F9z7/s4\n814kB+dIMKtBl6JsPew+RSD/KTpGnoIc8elXyzPgCQKBgQDn8+6kPL8LkqhoGzrG\nNqnPjpuCYm5jQrCSKFtrQXAxrLsbS5beOrP3cL+A2yLzF6Tqaa3GuhD8fFcjXGF5\npRREUsZ95ufhKuu7y9+JFzR+60usgrj0p6jT4bSz/mJInaj0Y+ykMRKz7BUVQ8D5\npCm9PFODWQ2/M5NZTtuxmN9Z0wKBgQDJfREbtinNRWfmt4pX0u+EZTo+kzJDOnx8\niSpB6D3Cf0cnklirmvhn4/HSYYoZxwy84lfI3K+BrUxwtZ7ksmz8ybwjLg3RxT58\neltSTeangh/FgkkoKPw6E9gubMIHDZqwVvJMVaskhKYO3bAyufWgxgZd4S564cpN\n2KFPHedfnQKBgQCRLkEkU1FQsQ7venujLPvEigIT7gAh6NAT62atD1xl+zNxtjJM\nDnouWkfDI2YQua/jeRnn1PZk0n7IBz6LoSO6UAUlMK3aZb7+4HCdogSdnDDVXUze\n9UHavN8Z+hMSWHwz24d2jbCjJRVdJfdXScVGSMgM4mSUVHfZ4l3oH0NNOQKBgCVY\nU/px6g+M5LQjorWieBhu9ruwZqmFRpuChN2QYRoSoyqXem3cHFyNKD4ZLBKZDShZ\nP3IQTUtYxolBcIDs/TxhW8ideZw+1dUWjKSVocG8YY0nF84kwpM1KGV6bQAHqnsy\nslgprL3pBCpPNqBATWGOMpHl8cp+3RNOqp9SaJcVAoGAH2jtyiYLPjIr1A0RrkmR\nyHqUaA4DUiUV4LckLa5lfv1Vh0s5KWUXu/Fh9kz9ri7Iov2zQPryppx/YosUAwHV\nINfeim/NFWoPAkfnfkyuxtSW6CLrM15wc1SUlrsNwY+DbUIQj73BBPPJkhNErP1E\nJL+AocxI/qJL6FCLTRKZ2uc=\n-----END PRIVATE KEY-----\n"
const String: CLIENT_PEM = "-----BEGIN CERTIFICATE-----\nMIIC1zCCAb8CFGscQsfzf/CB/XXlSgiCcLWN77fDMA0GCSqGSIb3DQEBCwUAMCUx\nFjAUBgNVBAoMDWxlb25hcmRvLXRlc3QxCzAJBgNVBAMMAmNhMCAXDTI2MTExMjA2\nMzIwMFoYDzIxMjYxMDE5MDYzMjAwWjApMRYwFAYDVQQKDA1sZW9uYXJkby10ZXN0\nMQ8wDQYDVQQDDAZjbGllbnQwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIB\nAQCuCN8b0T+tRBgom7spP/Oe0Com194DK0V65wrVXbx/eABQkq9j5OtyVgXYOdx2\nVsZbJwYX1sUbHni4W3EQRNKudNXHPwcmqs3pjpylJT5LkyfRQ79RdIgYhW0ydCms\nLwzjdP59NGCxl29xZN8MqPJe74DLu2tfdowRpQqp82+AC9vjtT3OR8CDHmEcTkvC\nhYRzDDWhuwk1DHIgTIMsGVDoNkxphbG7692XTyezsf9sDMVkOgtuXbJk+BGW3QrP\nvR/z2SE+kG4UJv2SQwpjVzNd61Vq/wd6MnCUYvNTnmezzwhHISReVoaN2/IzeT1K\nyEusAv7se2GdFrnX72hjk+pFAgMBAAEwDQYJKoZIhvcNAQELBQADggEBAKAw+gxo\nns6aURoEnhybCkL9Fn2MLpo5Y4rHsFQ2GDTZ8akCJzYWUXWYpMbJixvpXMreVWQd\nTSRxYsjsBgTV2Ooa8k+CyL+MibMUGFlvnM8Xv2Ri8yTxWaCvpcvkb3AYkOmoMcJW\nIytmvV8OeEKsujjBiptKqg1Ijam3zz77XPwT+hf8bICrWGP7K6EnkcfF/k3LjIYL\nrUWtegxGpuWRkWgQZegsEl7hdTcgLUDX2FAppw71SPEFl1Dp3zmyA7NV7upqJ19G\nEBoKgqnJWy1+PNVcrWBvURhFRgV8qyMky61ZKZz6+G2FZdPNdFOhTOIcAjx/NYzU\nuJLEg2SKbDdGPDU=\n-----END CERTIFICATE-----\n"
const String: CLIENT_KEY = "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCuCN8b0T+tRBgo\nm7spP/Oe0Com194DK0V65wrVXbx/eABQkq9j5OtyVgXYOdx2VsZbJwYX1sUbHni4\nW3EQRNKudNXHPwcmqs3pjpylJT5LkyfRQ79RdIgYhW0ydCmsLwzjdP59NGCxl29x\nZN8MqPJe74DLu2tfdowRpQqp82+AC9vjtT3OR8CDHmEcTkvChYRzDDWhuwk1DHIg\nTIMsGVDoNkxphbG7692XTyezsf9sDMVkOgtuXbJk+BGW3QrPvR/z2SE+kG4UJv2S\nQwpjVzNd61Vq/wd6MnCUYvNTnmezzwhHISReVoaN2/IzeT1KyEusAv7se2GdFrnX\n72hjk+pFAgMBAAECggEACP5a30JjPsY51GFl3OYZ5h9eSkcWCUZjbwxBBlEzhEfU\nhlVqPGiQVUaGQ0wMLU5jLkM4QKOf6Hyc4vQQxfU0iQDvKj6C1Vf2z6bHyA4CZ9/p\nKxqL6L7zqIa+o6CWpbgBu8BoRVqfU5Yek3bRwwL5EXhhiMW88QA8kU3c3PcAUFbW\nnQcLrji+ntndg0AGJcu/qRuQa42AS5MM3oBYd5WZxYjoODfnk3ewWE/ru/UAUko+\n8/a0OlMeL9ppDQEQhXVcdaAtMh9Kzb07P4vF0EsB3rLLaQBJzduV30ShR/7xd00v\nN4WUXJ9zYRbujTV/bIe2FMcQf+REwQixdM+Vw+gdgQKBgQDqWDqkuSEdy5V7GBWE\n9SPWbpdFA4VZWdl5nPUMGMskoAvLwi9fVyL7J90vq8FmNlD3PjO3UlCPZxsECS1N\nZnVwVZSW8XDGmogA3z/lwsYzIyKNh1zCm0O4c4LbdmEY1Z/LxtcLWB2Usr3e/bRf\nofmCTyO8PQ7OjyOtumb4kxEAgQKBgQC+HeuDAmkb4N0r2gpfcscHUUG+0KvORmVC\nqWJj3L59YNnjCrBrkws6Tp6ej+f11zlIdD9FKOTnWreC8vxKWDmJyX6C6KX2Rh+j\n17pXxuJvdjQW85ZD4IwPAoHn7nTs4u9rUA9zIS8ZYsG7l5O5IQpN47YZs1p1vbJ1\nIGvNQvsHxQKBgQC847r5NUPNOWDWpFYMIm/tkpyZgzoECFk0HmCijIWJkvuPFImM\nprbKjJpLp3yu/48JiviyhkXrIOd0vFTos3Jrxn+LnzcQzlRbp5dggjux0lsyiu4o\n6m+OiITskqG3G9G+thp1yWOmjOBgkkzGXM+5ykJ6oxiBRH00ti/zos8sgQKBgHf2\n1UeD2+NVjvo+ydDU0jYR1hScA+1Tik34KDevcRwYYyTa99vJm4odVgXj9JCyUFkh\n0VLIrTg3jBi7TutypEwHsybTuvWd5hUy6Ui+HOAMjG33ItiN9pL6GBLL60gXItBq\nYnVZeSjhojHHQdXNvXzMtXmeLPSi0NsLrDqHi3OpAoGAHCq7STbQU2VOOPxLCwS1\ngGk3CuOBO99TpLn1HesV1DLCCosHoN9vULLnxg7roEST89qO3084corcRJ2S/WzX\nKyJOXMS/gjgP3DSEGlW435HLXQYh6s3Kk2axTXQsVMOzzrKumxFa52tX4CtU5LTW\nZftf+o0DXg+Ymo3zJlwsbTo=\n-----END PRIVATE KEY-----\n"

fn cert_dir() -> String
    return os.fs.temp_dir() + "/leo_https_server_test_certs"

fn write_text(path: String, text: String) -> ()
    match os.fs.open_write(path)
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(text))
            f.close()
        Err(e: IOError) => ()
    return ()

fn gen_certs() -> ()
    os.fs.mkdir_all(cert_dir())
    write_text(cert_dir() + "/ca.pem", CA_PEM)
    write_text(cert_dir() + "/server.pem", SERVER_PEM)
    write_text(cert_dir() + "/server.key", SERVER_KEY)
    write_text(cert_dir() + "/client.pem", CLIENT_PEM)
    write_text(cert_dir() + "/client.key", CLIENT_KEY)
    return ()

fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/"
        true =>
            return net.http_server.text_response(200, "hello from leonardo (https)")
        false =>
            match core.strings.starts_with(req.path, "/echo/")
                true =>
                    String: name = req.path.substring(6, req.path.len())
                    return net.http_server.text_response(200, "echo: " + name)
                false =>
                    match req.path == "/echo-body"
                        true =>
                            return net.http_server.text_response(200, "body: " + core.bytes.to_string(req.body))
                        false =>
                            return net.http_server.not_found()

future fn handle_one(conn: TlsConnection) -> ()
    match net.https_server.read_request_tls(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn accept_loop(listener: TlsListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn)
            Err(_) => ()
        i = i + 1
    return ()

# Real mTLS client request: connect (CA-pinned, client cert presented since
# the server's own leo_tls_listen requires one), build request bytes,
# send, read until the server closes (Connection: close, matching
# net.http_server.write_response's own contract), parse.
fn fetch_tls(path: String, method: String, body: Array(Byte)) -> Result(HttpResponse)
    match net.tls.connect("127.0.0.1", PORT, cert_dir() + "/ca.pem", cert_dir() + "/client.pem", cert_dir() + "/client.key")
        Err(e: NetError) =>
            return Err(HttpError("cannot connect: " + e.message))
        Ok(conn: TlsConnection) =>
            Array(Byte): req = net.http.build_request_bytes(method, path, "127.0.0.1", "", body)
            conn.send_bytes(req)
            Array(Byte): raw = []
            loop
                Array(Byte): chunk = conn.recv_bytes(65536)
                match chunk.len() == 0
                    true  => break
                    false =>
                        raw = raw.concat(chunk)
            conn.close()
            return net.http.parse_response_bytes(raw)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    gen_certs()

    match net.tls.listen(PORT, cert_dir() + "/ca.pem", cert_dir() + "/server.pem", cert_dir() + "/server.key")
        Err(e: NetError) =>
            t.assert_true("tls listen on port " + (PORT as String) + " succeeded: " + e.message, false)
        Ok(listener) =>
            Promise(()): server = accept_loop(listener, 3)

            match fetch_tls("/", "GET", [])
                Ok(resp: HttpResponse) =>
                    t.assert_eq_int("GET / status", resp.status, 200)
                    t.assert_true("GET / body", core.strings.contains(core.bytes.to_string(resp.body), "hello from leonardo (https)"))
                Err(e: HttpError) =>
                    t.assert_true("GET / http-level error: " + e.message, false)

            match fetch_tls("/echo/leonardo", "GET", [])
                Ok(resp: HttpResponse) =>
                    t.assert_eq_int("GET /echo/leonardo status", resp.status, 200)
                    t.assert_true("GET /echo/leonardo body", core.strings.contains(core.bytes.to_string(resp.body), "echo: leonardo"))
                Err(e: HttpError) =>
                    t.assert_true("GET /echo/leonardo http-level error: " + e.message, false)

            match fetch_tls("/echo-body", "POST", core.bytes.from_string("hello, tls server"))
                Ok(resp: HttpResponse) =>
                    t.assert_eq_int("POST /echo-body status", resp.status, 200)
                    t.assert_true("POST /echo-body reflects request body", core.strings.contains(core.bytes.to_string(resp.body), "body: hello, tls server"))
                Err(e: HttpError) =>
                    t.assert_true("POST /echo-body http-level error: " + e.message, false)

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("net.https_server (real mTLS HTTP/1.1, future fn concurrency)")
    return t.failed
