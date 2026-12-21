# gcp.firestore.query — structured queries (`:runQuery`
# https://cloud.google.com/firestore/docs/reference/rest/v1/StructuredQuery)
# and aggregation queries (`:runAggregationQuery` — count/sum/avg, see
# `AggregationQuery` below): a `where`/`order_by`/`limit` builder plus its
# JSON encoding. Pure marshaling, no I/O — gcp.firestore.firestore owns
# the actual POST to `:runQuery`/`:runAggregationQuery` and the response
# decode (mirrors gcp.firestore.value/gcp.firestore.document's own "wire
# framing, no transport" split).
#
# `Query` is a plain, explicitly-immutable value: `new_query`/`where`/
# `order_by`/`limit` each return a NEW Query rather than mutating one in
# place. Leonardo has no `self` — a method cannot return "this instance",
# so there is no way to write a fluent `q.where(...).limit(...)` chain on
# an `interface` here — this instead follows the same plain-`type`-plus-
# free-functions shape every other wire value in this package already
# uses (`gcp.firestore.document.Document`, `gcp.firestore.value.
# FirestoreValue`'s own constructors). Callers chain by nesting calls:
# `query.limit(query.where(query.new_query("", "users"), "age", ">=",
# value.fv_int(21)), 10)`.
#
# `parent_path`/`collection_id` (not a single "collection path" string,
# unlike `gcp.firestore.document`'s own CRUD helpers, which DO already
# accept an arbitrary multi-segment path like "users/u1/orders" — see
# `join_path`'s own comment) — Firestore's `StructuredQuery.from` field is
# strict: `collectionId` must be exactly one path segment, never a
# `/`-joined path; the REST API instead expects a query rooted at some
# document to name that document as the URL's own `parent` resource
# (`.../documents/users/u1:runQuery`), with `collectionId` in the request
# BODY naming only the immediate subcollection under it (e.g. "orders").
# `new_query("", "users")` queries the top-level `users` collection — the
# only shape this package supported before subcollection queries existed.
# `new_query("users/u1", "orders")` queries the `orders` subcollection
# nested under document `users/u1` — `gcp.firestore.firestore.run_query`
# folds `parent_path` into the request URL, never into this module's own
# JSON body, which only ever emits `collectionId`.
#
# `collection_group(q)` flips `Query.all_descendants` on, turning a plain
# collection scan into a COLLECTION-GROUP query — every collection named
# `collection_id`, at ANY depth, not just the one directly under
# `parent_path`. Firestore's own `StructuredQuery.from.allDescendants`
# field; combines with `parent_path` rather than replacing it:
# `new_query("", "orders")` + `collection_group` matches every "orders"
# collection anywhere in the whole database (top-level ones included —
# a top-level collection IS a "descendant" of the database root);
# `new_query("users/u1", "orders")` + `collection_group` narrows that to
# every "orders" collection nested anywhere under document `users/u1`
# specifically (still recursive below it, just bounded to that subtree).
#
# `run_query` returns its whole result set in one call — genuine
# pagination through a large result set is done with CURSORS
# (`start_at`/`start_after`/`end_before`/`end_at`), Firestore's own
# recommended mechanism (`offset` also exists — see below — but Firestore
# itself documents it as O(offset) work server-side, since it still has
# to read and discard the skipped documents, unlike a cursor's O(1)
# seek). Each cursor takes an `Array(FirestoreValue)`, one entry per
# `order_by` field IN THE SAME ORDER — Firestore requires that shape; a
# mismatched count/order is a real Firestore-side `Err`, not caught here.
# The typical page-through-results pattern: run a query with `order_by`+
# `limit`, take the LAST returned document's own field values for those
# same order_by fields, and pass them to `start_after` for the next
# page's `Query` — this module has no `start_after_document(q, doc)`
# convenience wrapper (several official client libraries offer one) since
# that would need to resolve `q`'s `order_by` field names against `doc`'s
# own fields (plus the implicit `__name__` document-id tiebreaker) on the
# caller's behalf; the caller already has both `q` and `doc` in hand and
# can build the values array directly with no information this module
# doesn't already expose. `start_at`/`end_at` are INCLUSIVE of the given
# values; `start_after`/`end_before` are EXCLUSIVE — matching every
# official Firestore client library's own naming. Only one start cursor
# and one end cursor are meaningful at a time (Firestore's own
# constraint): calling `start_at`/`start_after` again simply REPLACES the
# previous start cursor, same "last call wins" contract `limit`/`offset`
# already have for their own single Int field.
module gcp.firestore.query

import core.json
import gcp.firestore.value as value

type QueryError(message: String)
type QueryFilter(field: String, op: String, fv: FirestoreValue)
type QueryOrder(field: String, direction: String)
type QueryCursor(values: Array(FirestoreValue), before: Bool)
public type Query(parent_path: String, collection_id: String, filters: Array(QueryFilter), orders: Array(QueryOrder), limit_count: Int, all_descendants: Bool, offset_count: Int, start_cursor: Option(QueryCursor), end_cursor: Option(QueryCursor))

# `parent_path`: "" for a top-level collection, or the document path a
# subcollection is nested under (e.g. "users/u1") — see this module's own
# header comment. `collection_id`: always a single bare segment, e.g.
# "users" or "orders" — never a `/`-joined path.
public fn new_query(parent_path: String, collection_id: String) -> Query
    Array(QueryFilter): filters = []
    Array(QueryOrder): orders = []
    return Query(parent_path, collection_id, filters, orders, 0, false, 0, None, None)

# Turns `q` into a collection-group query — see this module's own header
# comment for the full "what does this actually match" explanation.
public fn collection_group(q: Query) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, q.limit_count, true, q.offset_count, q.start_cursor, q.end_cursor)

# `op`: one of "==", "!=", "<", "<=", ">", ">=", "array-contains",
# "array-contains-any", "in", "not-in" — the same operator spellings the
# official Firestore client libraries use; translated to the REST API's
# own SCREAMING_CASE enum by `op_code` at encode time, so callers never
# need to know the wire spelling (an unrecognized `op` is only caught
# then, not here — building a Query never fails, only encoding one can).
# Multiple `where()` calls AND together (Firestore's own compositeFilter
# "AND") — there is no OR support in Firestore queries at all, not just a
# gap in this client.
public fn where(q: Query, field: String, op: String, fv: FirestoreValue) -> Query
    Array(QueryFilter): filters = []
    Int: i = 0
    Int: n = q.filters.len()
    loop
        match i >= n
            true => break
            false => ()
        filters.append(q.filters.get(i))
        i = i + 1
    filters.append(QueryFilter(field, op, fv))
    return Query(q.parent_path, q.collection_id, filters, q.orders, q.limit_count, q.all_descendants, q.offset_count, q.start_cursor, q.end_cursor)

# `direction`: "asc" or "desc". Firestore requires the first `order_by` to
# match any inequality filter's field — a Firestore-side constraint
# (surfaced as a real FAILED_PRECONDITION error from the server, same as
# every REST call in this package), not validated client-side here.
public fn order_by(q: Query, field: String, direction: String) -> Query
    Array(QueryOrder): orders = []
    Int: i = 0
    Int: n = q.orders.len()
    loop
        match i >= n
            true => break
            false => ()
        orders.append(q.orders.get(i))
        i = i + 1
    orders.append(QueryOrder(field, direction))
    return Query(q.parent_path, q.collection_id, q.filters, orders, q.limit_count, q.all_descendants, q.offset_count, q.start_cursor, q.end_cursor)

public fn limit(q: Query, n: Int) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, n, q.all_descendants, q.offset_count, q.start_cursor, q.end_cursor)

# Skips the first `n` matching results — see this module's own header
# comment for why a cursor (`start_after`) is Firestore's own recommended
# alternative for paging through a large result set.
public fn offset(q: Query, n: Int) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, q.limit_count, q.all_descendants, n, q.start_cursor, q.end_cursor)

# INCLUSIVE start cursor — the query includes a result exactly matching
# `values` (given in the same order as `q`'s own `order_by` fields), if
# one exists. Replaces any previous start cursor.
public fn start_at(q: Query, values: Array(FirestoreValue)) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, q.limit_count, q.all_descendants, q.offset_count, Some(QueryCursor(values, true)), q.end_cursor)

# EXCLUSIVE start cursor — the query begins strictly after `values`. The
# typical "next page" cursor: pass the LAST document's own order_by field
# values from the previous page.
public fn start_after(q: Query, values: Array(FirestoreValue)) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, q.limit_count, q.all_descendants, q.offset_count, Some(QueryCursor(values, false)), q.end_cursor)

# EXCLUSIVE end cursor — the query ends strictly before `values`.
# Replaces any previous end cursor.
public fn end_before(q: Query, values: Array(FirestoreValue)) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, q.limit_count, q.all_descendants, q.offset_count, q.start_cursor, Some(QueryCursor(values, true)))

# INCLUSIVE end cursor — the query includes a result exactly matching
# `values`, if one exists.
public fn end_at(q: Query, values: Array(FirestoreValue)) -> Query
    return Query(q.parent_path, q.collection_id, q.filters, q.orders, q.limit_count, q.all_descendants, q.offset_count, q.start_cursor, Some(QueryCursor(values, false)))

fn op_code(op: String) -> Result(String)
    match op == "=="
        true => return Ok("EQUAL")
        false => ()
    match op == "!="
        true => return Ok("NOT_EQUAL")
        false => ()
    match op == "<"
        true => return Ok("LESS_THAN")
        false => ()
    match op == "<="
        true => return Ok("LESS_THAN_OR_EQUAL")
        false => ()
    match op == ">"
        true => return Ok("GREATER_THAN")
        false => ()
    match op == ">="
        true => return Ok("GREATER_THAN_OR_EQUAL")
        false => ()
    match op == "array-contains"
        true => return Ok("ARRAY_CONTAINS")
        false => ()
    match op == "array-contains-any"
        true => return Ok("ARRAY_CONTAINS_ANY")
        false => ()
    match op == "in"
        true => return Ok("IN")
        false => ()
    match op == "not-in"
        true => return Ok("NOT_IN")
        false => ()
    return Err(QueryError(message: "unknown query operator '" + op + "' — expected one of ==, !=, <, <=, >, >=, array-contains, array-contains-any, in, not-in"))

fn direction_code(direction: String) -> Result(String)
    match direction == "asc"
        true => return Ok("ASCENDING")
        false => ()
    match direction == "desc"
        true => return Ok("DESCENDING")
        false => ()
    return Err(QueryError(message: "unknown order direction '" + direction + "' — expected 'asc' or 'desc'"))

fn encode_field_filter(f: QueryFilter) -> Result(String)
    match op_code(f.op)
        Err(e: QueryError) => return Err(e)
        Ok(code: String) =>
            return Ok("{\"fieldFilter\":{\"field\":{\"fieldPath\":\"" + core.json.escape_string(f.field) + "\"},\"op\":\"" + code + "\",\"value\":" + value.encode(f.fv) + "}}")

# A single filter is a bare `fieldFilter`; more than one is Firestore's
# own `compositeFilter` wrapper with `"op":"AND"` — matching the REST
# API's own shape rather than always wrapping (which the emulator and
# production both also accept, but this mirrors what the official client
# libraries themselves emit for a single filter).
fn encode_where(filters: Array(QueryFilter)) -> Result(String)
    match filters.len() == 0
        true => return Ok("")
        false => ()
    match filters.len() == 1
        true =>
            match encode_field_filter(filters.get(0))
                Err(e: QueryError) => return Err(e)
                Ok(fj: String) => return Ok(",\"where\":" + fj)
        false => ()
    String: parts = ""
    Int: i = 0
    Int: n = filters.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                parts = parts + ","
            false => ()
        match encode_field_filter(filters.get(i))
            Err(e: QueryError) => return Err(e)
            Ok(fj: String) =>
                parts = parts + fj
        i = i + 1
    return Ok(",\"where\":{\"compositeFilter\":{\"op\":\"AND\",\"filters\":[" + parts + "]}}")

fn encode_order_by(orders: Array(QueryOrder)) -> Result(String)
    match orders.len() == 0
        true => return Ok("")
        false => ()
    String: parts = ""
    Int: i = 0
    Int: n = orders.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                parts = parts + ","
            false => ()
        QueryOrder: o = orders.get(i)
        match direction_code(o.direction)
            Err(e: QueryError) => return Err(e)
            Ok(code: String) =>
                parts = parts + "{\"field\":{\"fieldPath\":\"" + core.json.escape_string(o.field) + "\"},\"direction\":\"" + code + "\"}"
        i = i + 1
    return Ok(",\"orderBy\":[" + parts + "]")

# Renders just the INNER `StructuredQuery` object — `{"from":[...],
# "where":...,"orderBy":...,"limit":...}` — with none of the wrapper keys
# any particular endpoint puts around it. Factored out of
# `encode_structured_query` so `encode_aggregation_query` (`:
# runAggregationQuery`'s request body nests a `structuredQuery` field of
# exactly this same shape one level deeper, under `"aggregations"`'s own
# sibling key — see that function's own comment) can reuse the identical
# from/where/orderBy/limit encoding rather than a second, drift-prone
# copy of it.
fn encode_structured_query_inner(q: Query) -> Result(String)
    String: where_part = ""
    match encode_where(q.filters)
        Err(e: QueryError) => return Err(e)
        Ok(w: String) =>
            where_part = w
    String: order_part = ""
    match encode_order_by(q.orders)
        Err(e: QueryError) => return Err(e)
        Ok(o: String) =>
            order_part = o
    String: limit_part = ""
    match q.limit_count > 0
        true =>
            limit_part = ",\"limit\":" + (q.limit_count as String)
        false => ()
    String: offset_part = ""
    match q.offset_count > 0
        true =>
            offset_part = ",\"offset\":" + (q.offset_count as String)
        false => ()
    String: start_part = ""
    match q.start_cursor
        Some(c: QueryCursor) =>
            start_part = ",\"startAt\":" + encode_cursor(c)
        None => ()
    String: end_part = ""
    match q.end_cursor
        Some(c: QueryCursor) =>
            end_part = ",\"endAt\":" + encode_cursor(c)
        None => ()
    String: all_descendants_part = ""
    match q.all_descendants
        true =>
            all_descendants_part = ",\"allDescendants\":true"
        false => ()
    return Ok("{\"from\":[{\"collectionId\":\"" + core.json.escape_string(q.collection_id) + "\"" + all_descendants_part + "}]" + where_part + order_part + start_part + end_part + offset_part + limit_part + "}")

# `{"values":[...],"before":bool}` — see this module's own header comment
# for the inclusive("before":true for a START cursor)/exclusive mapping
# `start_at`/`start_after`/`end_before`/`end_at` each use.
fn encode_cursor(c: QueryCursor) -> String
    String: vals = ""
    Int: i = 0
    Int: n = c.values.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                vals = vals + ","
            false => ()
        vals = vals + value.encode(c.values.get(i))
        i = i + 1
    String: before_str = "false"
    match c.before
        true =>
            before_str = "true"
        false => ()
    return "{\"values\":[" + vals + "],\"before\":" + before_str + "}"

# Renders the FULL `:runQuery` request body — `{"structuredQuery": {...}}`.
public fn encode_structured_query(q: Query) -> Result(String)
    String: inner = ""
    match encode_structured_query_inner(q)
        Err(e: QueryError) => return Err(e)
        Ok(i: String) =>
            inner = i
    return Ok("{\"structuredQuery\":" + inner + "}")

# ── Aggregation queries (`:runAggregationQuery`
# https://cloud.google.com/firestore/docs/reference/rest/v1/projects.databases.documents/runAggregationQuery) ──
#
# `count()`/`sum(field)`/`avg(field)` over a `Query`'s own `where`/
# `order_by`/`limit` (Firestore aggregates over whatever the underlying
# structured query would have matched — `limit` on the underlying query
# caps how many documents are aggregated over, same semantics as a plain
# `run_query`). Same explicitly-immutable, nest-by-calling shape as
# `Query` itself: `count`/`sum`/`avg` each return a NEW
# `AggregationQuery`. `alias` is the caller-chosen key the result comes
# back under (`gcp.firestore.firestore.run_aggregation_query`'s returned
# map is keyed by exactly the aliases given here) — Firestore requires
# one, there is no positional fallback.
#
# Firestore's response holds ONE result row (no GROUP BY exists in
# Firestore aggregation queries at all, unlike SQL) — see
# `run_aggregation_query`'s own comment for the decode side.
type Aggregation(alias: String, kind: String, field: String)
public type AggregationQuery(query: Query, aggregations: Array(Aggregation))

public fn new_aggregation_query(q: Query) -> AggregationQuery
    Array(Aggregation): aggregations = []
    return AggregationQuery(q, aggregations)

fn append_aggregation(aq: AggregationQuery, a: Aggregation) -> AggregationQuery
    Array(Aggregation): aggregations = []
    Int: i = 0
    Int: n = aq.aggregations.len()
    loop
        match i >= n
            true => break
            false => ()
        aggregations.append(aq.aggregations.get(i))
        i = i + 1
    aggregations.append(a)
    return AggregationQuery(aq.query, aggregations)

# Count of matching documents, under key `alias` in the decoded result map.
public fn count(aq: AggregationQuery, alias: String) -> AggregationQuery
    return append_aggregation(aq, Aggregation(alias, "count", ""))

# Sum of `field` (numeric — Firestore ignores non-numeric/missing values
# for this document rather than erroring the whole query) across matching
# documents, under key `alias`.
public fn sum(aq: AggregationQuery, alias: String, field: String) -> AggregationQuery
    return append_aggregation(aq, Aggregation(alias, "sum", field))

# Average of `field` across matching documents, under key `alias`. Same
# non-numeric-value leniency as `sum`.
public fn avg(aq: AggregationQuery, alias: String, field: String) -> AggregationQuery
    return append_aggregation(aq, Aggregation(alias, "avg", field))

fn encode_aggregation(a: Aggregation) -> Result(String)
    String: alias_json = "\"alias\":\"" + core.json.escape_string(a.alias) + "\""
    match a.kind == "count"
        true => return Ok("{" + alias_json + ",\"count\":{}}")
        false => ()
    match a.kind == "sum"
        true => return Ok("{" + alias_json + ",\"sum\":{\"field\":{\"fieldPath\":\"" + core.json.escape_string(a.field) + "\"}}}")
        false => ()
    match a.kind == "avg"
        true => return Ok("{" + alias_json + ",\"avg\":{\"field\":{\"fieldPath\":\"" + core.json.escape_string(a.field) + "\"}}}")
        false => ()
    return Err(QueryError(message: "unknown aggregation kind '" + a.kind + "' — expected one of count, sum, avg"))

# Renders the FULL `:runAggregationQuery` request body —
# `{"structuredAggregationQuery":{"structuredQuery":{...},"aggregations":[...]}}`.
public fn encode_aggregation_query(aq: AggregationQuery) -> Result(String)
    match aq.aggregations.len() == 0
        true => return Err(QueryError(message: "aggregation query must have at least one aggregation — call count()/sum()/avg() before encoding"))
        false => ()
    String: inner = ""
    match encode_structured_query_inner(aq.query)
        Err(e: QueryError) => return Err(e)
        Ok(i: String) =>
            inner = i
    String: agg_parts = ""
    Int: i = 0
    Int: n = aq.aggregations.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                agg_parts = agg_parts + ","
            false => ()
        match encode_aggregation(aq.aggregations.get(i))
            Err(e: QueryError) => return Err(e)
            Ok(aj: String) =>
                agg_parts = agg_parts + aj
        i = i + 1
    return Ok("{\"structuredAggregationQuery\":{\"structuredQuery\":" + inner + ",\"aggregations\":[" + agg_parts + "]}}")
