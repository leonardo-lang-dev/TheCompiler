# gcp.firestore.firestore — the actual REST client: single-document
# get/create/update/delete + collection list + structured query
# (`:runQuery`), on top of gcp.firestore.document/gcp.firestore.value's
# wire marshaling, gcp.firestore.query's StructuredQuery encoding, and
# gcp.auth's bearer token, via net.http.
#
# v1 scope (see README.md for the full list): single-document CRUD +
# list + structured queries against a top-level collection or a
# subcollection nested under a specific document (see `run_query`'s own
# comment). No transactions, no batch ops (`batchGet`/`batchWrite`), no
# collection-group queries (a query across every subcollection with a
# given ID at any depth — a different `StructuredQuery.from.
# allDescendants` shape, not yet exposed here), no real-time `Listen`
# (that's Firestore's gRPC/HTTP2 streaming API, not REST — a different
# transport entirely, not just unimplemented REST surface).
module gcp.firestore.firestore

import net.http
import core.json
import core.bytes
import core.strings
import core.datatype.HashMap
import gcp.firestore.value as value
import gcp.firestore.document as document
import gcp.auth as auth
import gcp.firestore.query as query

public type FirestoreClient(project_id: String, database_id: String, creds: Credentials, api_base: String)
type FirestoreError(message: String, status: Int)
type FirestoreListResult(documents: Array(Document), next_page_token: String)

# Real Firestore's own fixed REST host — same "explicit, never hardcoded
# past this one named constant" shape as s3.S3Config.endpoint: `api_base`
# is a real FirestoreClient field, always supplied by the caller, so
# pointing at the local emulator (`http://localhost:8080/v1`, see
# README.md's Testing section) for firestore_client_test.leo needs no
# separate code path.
public const String: PRODUCTION_API_BASE = "https://firestore.googleapis.com/v1"

# `database_id` is almost always "(default)" — Firestore's own name for
# a project's default database — but multi-database projects use others,
# so this takes it explicitly rather than hardcoding it. `api_base`:
# pass `PRODUCTION_API_BASE` for real Firestore, or e.g.
# "http://localhost:8080/v1" for the local emulator.
public fn new_client(project_id: String, database_id: String, creds: Credentials, api_base: String) -> FirestoreClient
    return FirestoreClient(project_id, database_id, creds, api_base)

fn documents_url(c: FirestoreClient, trailing_path: String) -> String
    return c.api_base + "/projects/" + c.project_id + "/databases/" + c.database_id + "/documents/" + trailing_path

fn auth_header(c: FirestoreClient) -> Result(String)
    String: tok = c.creds.access_token() bail fn(e: AuthError) => FirestoreError(message: "auth: " + e.message, status: 0)
    return Ok("Authorization: Bearer " + tok + "\r\n")

fn is_success(status: Int) -> Bool
    return status >= 200 and status < 300

# Firestore's own error body shape: {"error":{"code":N,"message":"...",
# "status":"..."}}. Falls back to a bare "HTTP <status>" message if the
# body isn't that shape (a proxy/load-balancer error page, a transport
# hiccup) rather than surfacing a JSON parse error for what's already an
# error path.
fn error_from_response(resp: HttpResponse) -> FirestoreError
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return FirestoreError(message: "HTTP " + (resp.status as String), status: resp.status)
        Ok(j: JsonValue) =>
            match j.get("error")
                None => return FirestoreError(message: "HTTP " + (resp.status as String), status: resp.status)
                Some(errv: JsonValue) =>
                    String: msg = "HTTP " + (resp.status as String)
                    match errv.get("message")
                        None => ()
                        Some(mv: JsonValue) =>
                            match mv.as_string()
                                Some(s: String) =>
                                    msg = s
                                None => ()
                    return FirestoreError(message: msg, status: resp.status)

fn decode_document_response(resp: HttpResponse) -> Result(Document)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(FirestoreError(message: "malformed document JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            match document.decode(j)
                Err(e: DocumentError) => return Err(FirestoreError(message: e.message, status: resp.status))
                Ok(doc: Document) => return Ok(doc)

# ── get ──────────────────────────────────────────────────────────────────

public fn get(c: FirestoreClient, collection_path: String, document_id: String) -> Result(Document)
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: url = documents_url(c, document.join_path(collection_path, document_id))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_document_response(resp)

# ── create ───────────────────────────────────────────────────────────────
#
# `document_id`: pass "" to let Firestore generate one (the response's
# own `.name` carries the assigned ID either way).
public fn create(c: FirestoreClient, collection_path: String, document_id: String, fields: HashMap(String, FirestoreValue)) -> Result(Document)
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: url = documents_url(c, collection_path)
    match document_id.len() > 0
        true =>
            url = url + "?documentId=" + document.percent_encode_segment(document_id)
        false => ()
    Array(Byte): body = core.bytes.from_string(document.encode_fields_body(fields))
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_document_response(resp)

# ── update ───────────────────────────────────────────────────────────────
#
# `update_mask`: field-path names to overwrite. An EMPTY mask is
# Firestore's own "no mask" behavior — the whole document is replaced with
# exactly `fields` (any field not in `fields` is deleted), not merged. Pass
# a non-empty mask for a genuine partial update.
public fn update(c: FirestoreClient, collection_path: String, document_id: String, fields: HashMap(String, FirestoreValue), update_mask: Array(String)) -> Result(Document)
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: url = documents_url(c, document.join_path(collection_path, document_id))
    match update_mask.len() > 0
        true =>
            url = url + "?" + mask_query(update_mask)
        false => ()
    Array(Byte): body = core.bytes.from_string(document.encode_fields_body(fields))
    match net.http.request("PATCH", url, hdr, body)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_document_response(resp)

fn mask_query(update_mask: Array(String)) -> String
    Array(String): parts = []
    Int: i = 0
    Int: n = update_mask.len()
    loop
        match i >= n
            true => break
            false => ()
        parts.append("updateMask.fieldPaths=" + document.percent_encode_segment(update_mask.get(i)))
        i = i + 1
    return core.strings.join(parts, "&")

# ── delete ───────────────────────────────────────────────────────────────

public fn delete(c: FirestoreClient, collection_path: String, document_id: String) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: url = documents_url(c, document.join_path(collection_path, document_id))
    Array(Byte): empty = []
    match net.http.request("DELETE", url, hdr, empty)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

# ── list ─────────────────────────────────────────────────────────────────

public fn list(c: FirestoreClient, collection_path: String, page_size: Int, page_token: String) -> Result(FirestoreListResult)
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: url = documents_url(c, collection_path)
    Array(String): qparts = []
    match page_size > 0
        true =>
            qparts.append("pageSize=" + (page_size as String))
        false => ()
    match page_token.len() > 0
        true =>
            qparts.append("pageToken=" + document.percent_encode_segment(page_token))
        false => ()
    match qparts.len() > 0
        true =>
            url = url + "?" + core.strings.join(qparts, "&")
        false => ()
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_list_response(resp)

fn decode_list_response(resp: HttpResponse) -> Result(FirestoreListResult)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(FirestoreError(message: "malformed list response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            Array(Document): docs = []
            match j.get("documents")
                None => ()
                Some(arr: JsonValue) =>
                    Int: i = 0
                    Int: n = arr.len()
                    loop
                        match i >= n
                            true => break
                            false => ()
                        match arr.at(i)
                            None => ()
                            Some(dj: JsonValue) =>
                                match document.decode(dj)
                                    Err(e: DocumentError) => return Err(FirestoreError(message: e.message, status: resp.status))
                                    Ok(d: Document) =>
                                        docs.append(d)
                        i = i + 1
            String: next_token = ""
            match j.get("nextPageToken")
                None => ()
                Some(v: JsonValue) =>
                    match v.as_string()
                        Some(s: String) =>
                            next_token = s
                        None => ()
            return Ok(FirestoreListResult(documents: docs, next_page_token: next_token))

# ── run_query ────────────────────────────────────────────────────────────
#
# Structured query (`gcp.firestore.query.Query`, built with `query.
# new_query`/`query.where`/`query.order_by`/`query.limit`) — against a
# top-level collection (`new_query("", "users")`) or a subcollection
# nested under a specific document (`new_query("users/u1", "orders")`).
# Firestore's own `runQuery` REST endpoint takes the QUERY ROOT as the URL
# itself, not the request body: `.../documents:runQuery` for a top-level
# query, `.../documents/users/u1:runQuery` for one scoped to a
# subcollection — the request body's own `collectionId` always names only
# the immediate collection relative to that root (see `query.leo`'s own
# header comment). Deliberately does NOT go through `documents_url`
# (which always appends a trailing `/`-prefixed path onto
# `.../documents/`) — `run_query_url` below handles both the "no parent"
# and "parent path" cases with no trailing slash before the colon either
# way.
public fn run_query(c: FirestoreClient, q: Query) -> Result(Array(Document))
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: body_json = ""
    match query.encode_structured_query(q)
        Err(e: QueryError) => return Err(FirestoreError(message: "query: " + e.message, status: 0))
        Ok(b: String) =>
            body_json = b
    String: url = run_endpoint_url(c, q.parent_path, "runQuery")
    Array(Byte): body = core.bytes.from_string(body_json)
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_run_query_response(resp)

# Shared by `run_query`/`run_aggregation_query` — both `:runQuery` and
# `:runAggregationQuery` take the QUERY ROOT as the URL itself (never the
# request body): `.../documents:<verb>` for a top-level query,
# `.../documents/users/u1:<verb>` for one scoped to a subcollection. See
# `run_query`'s own comment for why this deliberately does NOT go through
# `documents_url` (which always appends a trailing `/`-prefixed path).
fn run_endpoint_url(c: FirestoreClient, parent_path: String, verb: String) -> String
    String: base = c.api_base + "/projects/" + c.project_id + "/databases/" + c.database_id + "/documents"
    match parent_path.len() > 0
        true  => return base + "/" + parent_path + ":" + verb
        false => return base + ":" + verb

# `runQuery`'s response is a JSON ARRAY, not a single object — one entry
# per matched document, plus (only when the result set is empty, or as a
# trailing entry in some server implementations) an entry carrying just
# `readTime` with no `document` key at all. Entries without a `document`
# key are skipped rather than treated as a decode error — the same
# "missing key is the empty case, not a parse error" leniency
# `gcp.firestore.value`'s own header comment documents for arrayValue/
# mapValue.
fn decode_run_query_response(resp: HttpResponse) -> Result(Array(Document))
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(FirestoreError(message: "malformed runQuery response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            Array(Document): docs = []
            Int: i = 0
            Int: n = j.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match j.at(i)
                    None => ()
                    Some(entry: JsonValue) =>
                        match entry.get("document")
                            None => ()
                            Some(dj: JsonValue) =>
                                match document.decode(dj)
                                    Err(e: DocumentError) => return Err(FirestoreError(message: e.message, status: resp.status))
                                    Ok(d: Document) =>
                                        docs.append(d)
                i = i + 1
            return Ok(docs)

# ── run_aggregation_query ───────────────────────────────────────────────
#
# `count()`/`sum()`/`avg()` (`gcp.firestore.query.AggregationQuery`, built
# with `query.new_aggregation_query`/`query.count`/`query.sum`/
# `query.avg`) — against a top-level collection or a subcollection,
# exactly like `run_query` (`AggregationQuery.query.parent_path` folds
# into the request URL the identical way). Returns a
# `HashMap(String, FirestoreValue)` keyed by each aggregation's own
# `alias` — e.g. `query.count(query.new_aggregation_query(q), "n")`'s
# result is read back via `result.get("n")`.
public fn run_aggregation_query(c: FirestoreClient, aq: AggregationQuery) -> Result(HashMap(String, FirestoreValue))
    String: hdr = auth_header(c) bail fn(e: FirestoreError) => e
    String: body_json = ""
    match query.encode_aggregation_query(aq)
        Err(e: QueryError) => return Err(FirestoreError(message: "query: " + e.message, status: 0))
        Ok(b: String) =>
            body_json = b
    String: url = run_endpoint_url(c, aq.query.parent_path, "runAggregationQuery")
    Array(Byte): body = core.bytes.from_string(body_json)
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(FirestoreError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true => return decode_run_aggregation_query_response(resp)

# `runAggregationQuery`'s response is a JSON ARRAY like `runQuery`'s own,
# but — unlike a document query, whose match count is genuinely
# unbounded — Firestore aggregation queries have no GROUP BY at all, so
# there is always exactly ONE result row: a single entry carrying
# `{"result":{"aggregateFields":{...}}}`. `aggregateFields`'s own shape
# (a JSON object of alias -> Firestore `Value`) is IDENTICAL to a
# Document's own "fields" object, so `value.decode_fields` — the same
# decoder `gcp.firestore.document.decode` already uses for a document's
# field bag — is reused as-is rather than duplicated. A response with no
# `result` entry at all (should never happen against a real Firestore
# server, but a proxy/emulator quirk isn't impossible) is a real decode
# error, unlike `run_query`'s empty-result-set case: an aggregation
# ALWAYS produces a row (`count` over zero matching documents is still a
# row reporting `0`), so a missing one means something is genuinely wrong
# with the response, not "no matches."
fn decode_run_aggregation_query_response(resp: HttpResponse) -> Result(HashMap(String, FirestoreValue))
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(FirestoreError(message: "malformed runAggregationQuery response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) =>
            Int: i = 0
            Int: n = j.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match j.at(i)
                    None => ()
                    Some(entry: JsonValue) =>
                        match entry.get("result")
                            None => ()
                            Some(resultv: JsonValue) =>
                                match resultv.get("aggregateFields")
                                    None => ()
                                    Some(fieldsv: JsonValue) =>
                                        match value.decode_fields(fieldsv)
                                            Err(e: FirestoreValueError) => return Err(FirestoreError(message: "decoding aggregation result: " + e.message, status: resp.status))
                                            Ok(m: HashMap(String, FirestoreValue)) => return Ok(m)
                i = i + 1
            return Err(FirestoreError(message: "malformed runAggregationQuery response: no 'result' entry found", status: resp.status))
