# s3.sigv4 — AWS Signature Version 4 request signing (RFC: "Signing AWS
# API requests", https://docs.aws.amazon.com/general/latest/gr/
# sigv4-signing.html). Pure request-signing math, no socket I/O — mirrors
# db.postgres.message's own "wire framing, no transport" scoping, and
# crypto.scram's "the auth math is a pure function of its inputs, the
# caller owns the network" split.
#
# v1 scope: header-based auth only (Authorization header, not the
# query-string/presigned-URL signing variant — a different canonical-
# request shape entirely, out of scope here same as
# db.postgres.postgres.leo's own documented sslmode=disable-only gap).
# Signed payload only (x-amz-content-sha256 is always the real SHA-256
# hex digest of the body, never the streaming "UNSIGNED-PAYLOAD"/
# "STREAMING-AWS4-HMAC-SHA256-PAYLOAD" sentinels multipart/chunked
# uploads use).
module s3.sigv4

import core.strings
import core.bytes
import crypto.hashing
import crypto.hmac
import crypto.encoding

public type SigV4Credentials(access_key: String, secret_key: String, session_token: String)
public type QueryParam(key: String, value: String)
public type SigV4Header(name: String, value: String)

# ── RFC 3986 percent-encoding, SigV4's own flavor ───────────────────────────
#
# Unreserved characters (A-Z a-z 0-9 - _ . ~) always pass through
# unescaped; everything else becomes %XX with UPPERCASE hex digits (AWS
# rejects lowercase escape digits — this is NOT the same convention
# crypto.encoding.to_hex uses for hash/signature hex output, which stays
# lowercase per the SigV4 spec's OWN separate convention for those).
# `encode_slash`: false for a canonical URI PATH segment (SigV4 leaves
# '/' path separators unescaped there), true for a query-string key or
# value (every '/' inside one DOES get escaped there).
public fn uri_encode(s: String, encode_slash: Bool) -> String
    String: out = ""
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = s.byte_at(i)
        match is_unreserved(b) or (b == 47 and not encode_slash)
            true =>
                out = out + core.strings.char_at(s, i)
            false =>
                out = out + "%" + hex_upper_digit((b >> 4) & 15) + hex_upper_digit(b & 15)
        i = i + 1
    return out

fn is_unreserved(b: Int) -> Bool
    return (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 45 or b == 95 or b == 46 or b == 126

sync fn hex_upper_digit(nibble: Int) -> String
    Int: v = when
        nibble < 10 => 48 + nibble
        _ => 55 + nibble
    Byte: vb = v as Byte
    return vb as String

# ── Small helpers: byte-wise string comparison + insertion sort ─────────────
#
# No general Array(T) sort exists in this SDK (core.datatype.SortedArray
# is a whole standing data structure, built for repeated insertion, not
# a one-shot "sort these 3-8 header names" call) — a tiny private
# insertion sort is the right-sized tool here, same reasoning
# core.datatype.* modules give for not reaching for a heavier structure
# than the job needs.
fn str_lt(a: String, b: String) -> Bool
    Int: an = a.len()
    Int: bn = b.len()
    Int: n = when
        an < bn => an
        _ => bn
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: ab = a.byte_at(i)
        Int: bb = b.byte_at(i)
        match ab != bb
            true => return ab < bb
            false => ()
        i = i + 1
    return an < bn

fn sort_headers(headers: Array(SigV4Header)) -> Array(SigV4Header)
    Array(SigV4Header): out = []
    Int: cn = headers.len()
    Int: ci = 0
    loop
        match ci >= cn
            true => break
            false => ()
        out.append(headers.get(ci))
        ci = ci + 1
    Int: n = out.len()
    Int: i = 1
    loop
        match i >= n
            true => break
            false => ()
        SigV4Header: cur = out.get(i)
        Int: j = i - 1
        loop
            match j >= 0 and str_lt(cur.name, out.get(j).name)
                true =>
                    out.set(j + 1, out.get(j))
                    j = j - 1
                false => break
        out.set(j + 1, cur)
        i = i + 1
    return out

fn sort_query_params(params: Array(QueryParam)) -> Array(QueryParam)
    Array(QueryParam): out = []
    Int: cn = params.len()
    Int: ci = 0
    loop
        match ci >= cn
            true => break
            false => ()
        out.append(params.get(ci))
        ci = ci + 1
    Int: n = out.len()
    Int: i = 1
    loop
        match i >= n
            true => break
            false => ()
        QueryParam: cur = out.get(i)
        Int: j = i - 1
        loop
            match j >= 0 and query_param_lt(cur, out.get(j))
                true =>
                    out.set(j + 1, out.get(j))
                    j = j - 1
                false => break
        out.set(j + 1, cur)
        i = i + 1
    return out

# Sorted by ENCODED key, then ENCODED value — the spec's own tie-break
# ("If there is more than one value for a name, sort the values") — but
# comparing the pre-encoded strings gives an IDENTICAL order for every
# character this encoder ever actually escapes (percent-encoding is a
# strictly order-preserving transform over the unreserved-plus-'%'
# alphabet involved here), so this skips a redundant re-encode pass.
fn query_param_lt(a: QueryParam, b: QueryParam) -> Bool
    match a.key != b.key
        true => return str_lt(a.key, b.key)
        false => return str_lt(a.value, b.value)

# ── Canonical query string ───────────────────────────────────────────────────

public fn canonical_query_string(params: Array(QueryParam)) -> String
    Array(QueryParam): sorted_params = sort_query_params(params)
    Array(String): parts = []
    Int: i = 0
    Int: n = sorted_params.len()
    loop
        match i >= n
            true => break
            false => ()
        QueryParam: p = sorted_params.get(i)
        parts.append(uri_encode(p.key, true) + "=" + uri_encode(p.value, true))
        i = i + 1
    return core.strings.join(parts, "&")

# ── Canonical headers / signed-headers list ──────────────────────────────────

fn canonical_headers_block(sorted_headers: Array(SigV4Header)) -> String
    String: out = ""
    Int: i = 0
    Int: n = sorted_headers.len()
    loop
        match i >= n
            true => break
            false => ()
        SigV4Header: h = sorted_headers.get(i)
        out = out + core.strings.to_lower(h.name) + ":" + core.strings.trim(h.value) + "\n"
        i = i + 1
    return out

fn signed_headers_list(sorted_headers: Array(SigV4Header)) -> String
    Array(String): names = []
    Int: i = 0
    Int: n = sorted_headers.len()
    loop
        match i >= n
            true => break
            false => ()
        names.append(core.strings.to_lower(sorted_headers.get(i).name))
        i = i + 1
    return core.strings.join(names, ";")

# ── Signing-key derivation (HMAC-SHA256 chain) ───────────────────────────────

fn signing_key(secret_key: String, date_stamp: String, region: String, service: String) -> Array(Byte)
    Array(Byte): k_secret = core.bytes.from_string("AWS4" + secret_key)
    Array(Byte): k_date = crypto.hmac.hmac_sha256(k_secret, core.bytes.from_string(date_stamp))
    Array(Byte): k_region = crypto.hmac.hmac_sha256(k_date, core.bytes.from_string(region))
    Array(Byte): k_service = crypto.hmac.hmac_sha256(k_region, core.bytes.from_string(service))
    return crypto.hmac.hmac_sha256(k_service, core.bytes.from_string("aws4_request"))

# ── Public entry point ───────────────────────────────────────────────────────
#
# `raw_path`: the request's URI path, ALREADY percent-encoded exactly as
# it will appear on the wire (build it with `uri_encode(key, false)` —
# exported above for this purpose). Unlike most other AWS services, S3's
# own signing algorithm does NOT re-normalize/double-encode the canonical
# URI (see "Example Signature Calculation" in the S3 API docs: a key
# containing '$' produces a canonical URI of literal "/test%24file.text",
# not "/test%2524file.text") — so this function uses `raw_path` verbatim
# as the canonical URI rather than running it through `uri_encode` again.
# `extra_headers`: every header the CALLER wants
# included in the signature, beyond Host/X-Amz-Date/X-Amz-Content-Sha256
# (which this function adds itself) — typically just Content-Type for a
# PUT. `amz_date`: `YYYYMMDDTHHMMSSZ`, computed by the caller (from
# core.datetime.now(), formatted) rather than by this module — keeps
# this module a pure function of its inputs, matching crypto.scram's own
# "no wall-clock reads inside the signing math" discipline, and makes
# the whole thing independently testable against fixed timestamps.
#
# Returns every header the caller must ADD to the outgoing request:
# Host, X-Amz-Date, X-Amz-Content-Sha256, Authorization, and (if
# `creds.session_token` is non-empty) X-Amz-Security-Token.
public fn sign(
    method: String,
    host: String,
    raw_path: String,
    query_params: Array(QueryParam),
    extra_headers: Array(SigV4Header),
    body: Array(Byte),
    creds: SigV4Credentials,
    region: String,
    service: String,
    amz_date: String
) -> Array(SigV4Header)
    String: date_stamp = amz_date.substring(0, 8)
    Array(Byte): payload_hash_bytes = crypto.hashing.sha256(body)
    String: payload_hash = crypto.encoding.to_hex(payload_hash_bytes)

    Array(SigV4Header): headers_to_sign = [
        SigV4Header(name: "host", value: host),
        SigV4Header(name: "x-amz-content-sha256", value: payload_hash),
        SigV4Header(name: "x-amz-date", value: amz_date)
    ]
    headers_to_sign = headers_to_sign.concat(extra_headers)
    match creds.session_token.len() > 0
        true =>
            headers_to_sign.append(SigV4Header(name: "x-amz-security-token", value: creds.session_token))
        false => ()
    Array(SigV4Header): sorted_headers = sort_headers(headers_to_sign)

    String: canonical_uri = raw_path
    String: canonical_qs = canonical_query_string(query_params)
    String: canonical_headers = canonical_headers_block(sorted_headers)
    String: signed_headers = signed_headers_list(sorted_headers)

    String: canonical_request = method + "\n" + canonical_uri + "\n" + canonical_qs + "\n" + canonical_headers + "\n" + signed_headers + "\n" + payload_hash
    String: creq_hash = crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string(canonical_request)))

    String: credential_scope = date_stamp + "/" + region + "/" + service + "/aws4_request"
    String: string_to_sign = "AWS4-HMAC-SHA256\n" + amz_date + "\n" + credential_scope + "\n" + creq_hash

    Array(Byte): key = signing_key(creds.secret_key, date_stamp, region, service)
    String: signature = crypto.encoding.to_hex(crypto.hmac.hmac_sha256(key, core.bytes.from_string(string_to_sign)))

    String: authorization = "AWS4-HMAC-SHA256 Credential=" + creds.access_key + "/" + credential_scope + ", SignedHeaders=" + signed_headers + ", Signature=" + signature

    Array(SigV4Header): result = [
        SigV4Header(name: "Host", value: host),
        SigV4Header(name: "X-Amz-Date", value: amz_date),
        SigV4Header(name: "X-Amz-Content-Sha256", value: payload_hash),
        SigV4Header(name: "Authorization", value: authorization)
    ]
    match creds.session_token.len() > 0
        true =>
            result.append(SigV4Header(name: "X-Amz-Security-Token", value: creds.session_token))
        false => ()
    return result
