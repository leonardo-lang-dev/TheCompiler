# s3.client — AWS S3 REST client: object + bucket operations over
# net.http (SigV4-signed via s3.sigv4, responses parsed via core.xml).
#
# v1 scope, deliberately: put_object/get_object/delete_object/head_object/
# list_objects_v2, create_bucket/delete_bucket/list_buckets. Path-style
# addressing only (`http(s)://endpoint/bucket/key`) — works against both
# real AWS (still supported, if deprecated for brand-new buckets outside
# us-east-1) and a local test double (moto/MinIO) that has no working
# virtual-hosted-style DNS. NOT in scope, same "documented gap" precedent
# as db.postgres.postgres.leo's own sslmode=disable-only note:
# multipart upload (needed for objects too large for one PUT) and
# presigned URLs (a different, query-string SigV4 signing variant —
# s3.sigv4 only implements the header-based Authorization variant).
#
# `net.http.request`'s own Host header is always built from the URL's
# bare hostname (no port, see net.http.build_request_bytes) — so this
# module signs with that same bare-hostname `host` string rather than
# re-deriving one that includes the port, or the signature the server
# recomputes from the ACTUAL received Host header would silently
# disagree with ours whenever `endpoint` carries a non-default port
# (every local test server case).
module s3.s3

import core.strings
import core.bytes
import core.datetime
import core.xml
import net.http
import s3.sigv4 as sigv4

public type S3Config(access_key: String, secret_key: String, session_token: String, region: String, endpoint: String)

type S3Error(message: String, status: Int)

type S3ObjectMeta(content_length: Int, etag: String, content_type: String)
type S3ObjectSummary(key: String, size: Int, etag: String, last_modified: String, storage_class: String)
type S3BucketSummary(name: String, creation_date: String)

# ── Timestamp: SigV4's own `YYYYMMDDTHHMMSSZ` form, distinct from
# DateTime.format_iso8601()'s "-"/":"-separated, millis-bearing form. ───────
public fn amz_date_now() -> String
    DateTime: now = core.datetime.now()
    String: y = core.strings.pad_left(now.year as String, 4, "0")
    String: mo = core.strings.pad_left(now.month as String, 2, "0")
    String: d = core.strings.pad_left(now.day as String, 2, "0")
    String: h = core.strings.pad_left(now.hour as String, 2, "0")
    String: mi = core.strings.pad_left(now.minute as String, 2, "0")
    String: s = core.strings.pad_left(now.second as String, 2, "0")
    return y + mo + d + "T" + h + mi + s + "Z"

fn creds_of(cfg: S3Config) -> SigV4Credentials
    return SigV4Credentials(access_key: cfg.access_key, secret_key: cfg.secret_key, session_token: cfg.session_token)

# Percent-encodes a bucket/key path segment-wise, preserving '/' as a
# path separator (never itself percent-encoded — this is a canonical URI
# path, not a query value).
fn encoded_path(bucket: String, key: String) -> String
    String: b = sigv4.uri_encode(bucket, false)
    match key.len() == 0
        true => return "/" + b
        false => ()
    return "/" + b + "/" + sigv4.uri_encode(key, false)

fn error_body_message(body: Array(Byte)) -> String
    match core.xml.parse(core.bytes.to_string(body))
        Err(e: XmlError) => return "(unparseable error body: " + e.message + ")"
        Ok(root: XmlElement) => return root.text_of("Code") + ": " + root.text_of("Message")

# Shared request/sign/send path for every operation below. `extra_headers`
# use lowercase names (matches s3.sigv4's own convention — HTTP header
# names are case-insensitive on the wire either way). `query_params`
# becomes both the signed canonical query string AND the literal query
# string sent (reusing sigv4's own sorted+encoded rendering keeps the two
# from ever silently disagreeing).
fn do_request(cfg: S3Config, method: String, path: String, query_params: Array(QueryParam), extra_headers: Array(SigV4Header), body: Array(Byte)) -> Result(HttpResponse)
    Option(UrlParts): parts_opt = net.http.parse_url(cfg.endpoint)
    match parts_opt
        None => return Err(S3Error(message: "invalid endpoint URL: " + cfg.endpoint, status: 0))
        Some(parts: UrlParts) =>
            String: amz_date = amz_date_now()
            Array(SigV4Header): signed = sigv4.sign(method, parts.host, path, query_params, extra_headers, body, creds_of(cfg), cfg.region, "s3", amz_date)
            String: header_lines = ""
            Int: i = 0
            Int: n = signed.len()
            loop
                match i >= n
                    true => break
                    false => ()
                SigV4Header: h = signed.get(i)
                match h.name == "Host"
                    true => ()
                    false =>
                        header_lines = header_lines + h.name + ": " + h.value + "\r\n"
                i = i + 1
            Int: j = 0
            Int: en = extra_headers.len()
            loop
                match j >= en
                    true => break
                    false => ()
                SigV4Header: eh = extra_headers.get(j)
                header_lines = header_lines + eh.name + ": " + eh.value + "\r\n"
                j = j + 1
            String: qs = sigv4.canonical_query_string(query_params)
            String: full_url = cfg.endpoint + path
            match qs.len() > 0
                true =>
                    full_url = full_url + "?" + qs
                false => ()
            match net.http.request(method, full_url, header_lines, body)
                Err(e: HttpError) => return Err(S3Error(message: "HTTP transport error: " + e.message, status: 0))
                Ok(resp: HttpResponse) => return Ok(resp)

fn is_success(status: Int) -> Bool
    return status >= 200 and status < 300

# ── Object operations ────────────────────────────────────────────────────

public fn put_object(cfg: S3Config, bucket: String, key: String, body: Array(Byte), content_type: String) -> Result(())
    Array(QueryParam): no_params = []
    Array(SigV4Header): extra = []
    match content_type.len() > 0
        true => extra.append(SigV4Header(name: "content-type", value: content_type))
        false => ()
    HttpResponse: resp = do_request(cfg, "PUT", encoded_path(bucket, key), no_params, extra, body) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => return Ok(())
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))

public fn get_object(cfg: S3Config, bucket: String, key: String) -> Result(Array(Byte))
    Array(QueryParam): no_params = []
    Array(SigV4Header): no_extra = []
    Array(Byte): empty = []
    HttpResponse: resp = do_request(cfg, "GET", encoded_path(bucket, key), no_params, no_extra, empty) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => return Ok(resp.body)
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))

public fn delete_object(cfg: S3Config, bucket: String, key: String) -> Result(())
    Array(QueryParam): no_params = []
    Array(SigV4Header): no_extra = []
    Array(Byte): empty = []
    HttpResponse: resp = do_request(cfg, "DELETE", encoded_path(bucket, key), no_params, no_extra, empty) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => return Ok(())
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))

public fn head_object(cfg: S3Config, bucket: String, key: String) -> Result(S3ObjectMeta)
    Array(QueryParam): no_params = []
    Array(SigV4Header): no_extra = []
    Array(Byte): empty = []
    HttpResponse: resp = do_request(cfg, "HEAD", encoded_path(bucket, key), no_params, no_extra, empty) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true =>
            Int: content_length = 0
            match net.http.find_header(resp, "Content-Length")
                Some(v: String) =>
                    content_length = (v as Int) otherwise 0
                None => ()
            String: etag = ""
            match net.http.find_header(resp, "ETag")
                Some(v: String) =>
                    etag = v
                None => ()
            String: content_type = ""
            match net.http.find_header(resp, "Content-Type")
                Some(v: String) =>
                    content_type = v
                None => ()
            return Ok(S3ObjectMeta(content_length: content_length, etag: etag, content_type: content_type))
        false => return Err(S3Error(message: "head_object failed", status: resp.status))

public fn list_objects_v2(cfg: S3Config, bucket: String, prefix: String) -> Result(Array(S3ObjectSummary))
    Array(QueryParam): params = [QueryParam(key: "list-type", value: "2")]
    match prefix.len() > 0
        true => params.append(QueryParam(key: "prefix", value: prefix))
        false => ()
    Array(SigV4Header): no_extra = []
    Array(Byte): empty = []
    HttpResponse: resp = do_request(cfg, "GET", encoded_path(bucket, ""), params, no_extra, empty) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => ()
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))
    match core.xml.parse(core.bytes.to_string(resp.body))
        Err(e: XmlError) => return Err(S3Error(message: "malformed ListBucketResult: " + e.message, status: resp.status))
        Ok(root: XmlElement) =>
            Array(XmlElement): contents = root.children_named("Contents")
            Array(S3ObjectSummary): out = []
            Int: i = 0
            Int: n = contents.len()
            loop
                match i >= n
                    true => break
                    false => ()
                XmlElement: c = contents.get(i)
                Int: size = (c.text_of("Size") as Int) otherwise 0
                out.append(S3ObjectSummary(key: c.text_of("Key"), size: size, etag: c.text_of("ETag"), last_modified: c.text_of("LastModified"), storage_class: c.text_of("StorageClass")))
                i = i + 1
            return Ok(out)

# ── Bucket operations ────────────────────────────────────────────────────

public fn create_bucket(cfg: S3Config, bucket: String) -> Result(())
    Array(QueryParam): no_params = []
    Array(SigV4Header): no_extra = []
    Array(Byte): body = []
    # us-east-1 rejects a CreateBucketConfiguration body outright — every
    # other region requires one naming itself as the LocationConstraint.
    match cfg.region != "us-east-1"
        true =>
            String: xml_body = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><CreateBucketConfiguration xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><LocationConstraint>" + cfg.region + "</LocationConstraint></CreateBucketConfiguration>"
            body = core.bytes.from_string(xml_body)
        false => ()
    HttpResponse: resp = do_request(cfg, "PUT", encoded_path(bucket, ""), no_params, no_extra, body) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => return Ok(())
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))

public fn delete_bucket(cfg: S3Config, bucket: String) -> Result(())
    Array(QueryParam): no_params = []
    Array(SigV4Header): no_extra = []
    Array(Byte): empty = []
    HttpResponse: resp = do_request(cfg, "DELETE", encoded_path(bucket, ""), no_params, no_extra, empty) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => return Ok(())
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))

public fn list_buckets(cfg: S3Config) -> Result(Array(S3BucketSummary))
    Array(QueryParam): no_params = []
    Array(SigV4Header): no_extra = []
    Array(Byte): empty = []
    HttpResponse: resp = do_request(cfg, "GET", "/", no_params, no_extra, empty) bail fn(e: S3Error) => e
    match is_success(resp.status)
        true => ()
        false => return Err(S3Error(message: error_body_message(resp.body), status: resp.status))
    match core.xml.parse(core.bytes.to_string(resp.body))
        Err(e: XmlError) => return Err(S3Error(message: "malformed ListAllMyBucketsResult: " + e.message, status: resp.status))
        Ok(root: XmlElement) =>
            Array(S3BucketSummary): out = []
            match root.child("Buckets")
                None => ()
                Some(buckets_el: XmlElement) =>
                    Array(XmlElement): bucket_els = buckets_el.children_named("Bucket")
                    Int: i = 0
                    Int: n = bucket_els.len()
                    loop
                        match i >= n
                            true => break
                            false => ()
                        XmlElement: b = bucket_els.get(i)
                        out.append(S3BucketSummary(name: b.text_of("Name"), creation_date: b.text_of("CreationDate")))
                        i = i + 1
            return Ok(out)
