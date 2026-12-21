# packages/firestore/query_test.leo — gcp.firestore.query correctness.
# Hermetic: no network, no Firestore emulator — pure StructuredQuery JSON
# encoding checked against literal wire JSON, plus the operator/direction
# translation error paths.
module tests.firestore_query_test

import core.testing
import core.strings
import gcp.firestore.value as value
import gcp.firestore.query as query

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── No filters, no order, no limit: bare collection scan ────────────
    Query: bare = query.new_query("", "users")
    match query.encode_structured_query(bare)
        Ok(j: String) =>
            t.assert_eq_string("bare query", j, "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}]}}")
        Err(e: QueryError) =>
            t.assert_true("bare query should not fail: " + e.message, false)

    # ── Subcollection query: parent_path is carried on the Query value but
    # NEVER leaks into the encoded body — only collection_id does. Firestore's
    # StructuredQuery.from.collectionId must always be a single bare
    # segment; the parent document path belongs in the request URL
    # (gcp.firestore.firestore.run_query's own job, not this module's). ──
    Query: sub = query.new_query("users/u1", "orders")
    t.assert_eq_string("subcollection query carries its own parent_path", sub.parent_path, "users/u1")
    t.assert_eq_string("subcollection query carries its own collection_id", sub.collection_id, "orders")
    match query.encode_structured_query(sub)
        Ok(j: String) =>
            t.assert_eq_string(
                "subcollection query body only names the bare collection_id, never the parent path",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\"}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("subcollection query should not fail: " + e.message, false)

    # ── parent_path survives where()/order_by()/limit() rebuilding the
    # Query (the same "must not drop a field while rebuilding" hazard
    # every one of those three already has to get right for filters/
    # orders) ────────────────────────────────────────────────────────────
    Query: sub_filtered = query.limit(query.where(sub, "status", "==", value.fv_string("shipped")), 5)
    t.assert_eq_string("parent_path survives where()+limit()", sub_filtered.parent_path, "users/u1")
    match query.encode_structured_query(sub_filtered)
        Ok(j: String) =>
            t.assert_eq_string(
                "subcollection query with filter+limit",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\"}],\"where\":{\"fieldFilter\":{\"field\":{\"fieldPath\":\"status\"},\"op\":\"EQUAL\",\"value\":{\"stringValue\":\"shipped\"}}},\"limit\":5}}"
            )
        Err(e: QueryError) =>
            t.assert_true("subcollection query with filter+limit should not fail: " + e.message, false)

    # ── A single where() renders a bare fieldFilter, no compositeFilter ──
    Query: one_filter = query.where(query.new_query("", "users"), "age", ">=", value.fv_int(21))
    match query.encode_structured_query(one_filter)
        Ok(j: String) =>
            t.assert_eq_string(
                "single filter query",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"where\":{\"fieldFilter\":{\"field\":{\"fieldPath\":\"age\"},\"op\":\"GREATER_THAN_OR_EQUAL\",\"value\":{\"integerValue\":\"21\"}}}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("single filter query should not fail: " + e.message, false)

    # ── Every operator translates to its Firestore wire spelling ────────
    t.assert_eq_string("== op", must_encode_op(t, "=="), "EQUAL")
    t.assert_eq_string("!= op", must_encode_op(t, "!="), "NOT_EQUAL")
    t.assert_eq_string("< op", must_encode_op(t, "<"), "LESS_THAN")
    t.assert_eq_string("<= op", must_encode_op(t, "<="), "LESS_THAN_OR_EQUAL")
    t.assert_eq_string("> op", must_encode_op(t, ">"), "GREATER_THAN")
    t.assert_eq_string(">= op", must_encode_op(t, ">="), "GREATER_THAN_OR_EQUAL")
    t.assert_eq_string("array-contains op", must_encode_op(t, "array-contains"), "ARRAY_CONTAINS")
    t.assert_eq_string("array-contains-any op", must_encode_op(t, "array-contains-any"), "ARRAY_CONTAINS_ANY")
    t.assert_eq_string("in op", must_encode_op(t, "in"), "IN")
    t.assert_eq_string("not-in op", must_encode_op(t, "not-in"), "NOT_IN")

    # ── An unrecognized operator is a real Err, not a silent default ────
    Query: bad_op = query.where(query.new_query("", "users"), "age", "~=", value.fv_int(1))
    match query.encode_structured_query(bad_op)
        Ok(j: String) =>
            t.assert_true("unknown operator should fail, got: " + j, false)
        Err(e: QueryError) =>
            t.assert_true("unknown operator error names the bad op", core.strings.contains(e.message, "~="))

    # ── Two where() calls AND together via compositeFilter ──────────────
    Query: two_filters = query.where(
        query.where(query.new_query("", "users"), "age", ">=", value.fv_int(21)),
        "country", "==", value.fv_string("IT")
    )
    match query.encode_structured_query(two_filters)
        Ok(j: String) =>
            t.assert_eq_string(
                "two filters composite-AND",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"where\":{\"compositeFilter\":{\"op\":\"AND\",\"filters\":[{\"fieldFilter\":{\"field\":{\"fieldPath\":\"age\"},\"op\":\"GREATER_THAN_OR_EQUAL\",\"value\":{\"integerValue\":\"21\"}}},{\"fieldFilter\":{\"field\":{\"fieldPath\":\"country\"},\"op\":\"EQUAL\",\"value\":{\"stringValue\":\"IT\"}}}]}}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("two filters query should not fail: " + e.message, false)

    # ── order_by + limit ──────────────────────────────────────────────
    Query: ordered = query.limit(query.order_by(query.new_query("", "users"), "age", "desc"), 10)
    match query.encode_structured_query(ordered)
        Ok(j: String) =>
            t.assert_eq_string(
                "order_by + limit",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"orderBy\":[{\"field\":{\"fieldPath\":\"age\"},\"direction\":\"DESCENDING\"}],\"limit\":10}}"
            )
        Err(e: QueryError) =>
            t.assert_true("order_by + limit query should not fail: " + e.message, false)

    # ── Unknown direction is a real Err ──────────────────────────────────
    Query: bad_dir = query.order_by(query.new_query("", "users"), "age", "sideways")
    match query.encode_structured_query(bad_dir)
        Ok(j: String) =>
            t.assert_true("unknown direction should fail, got: " + j, false)
        Err(e: QueryError) =>
            t.assert_true("unknown direction error names it", core.strings.contains(e.message, "sideways"))

    # ── Regression: where() called on an already-built Query must not
    # mutate the original — Leonardo's assignment-is-alias rule (docs/
    # ownership.md §3) means a naive `Array(QueryFilter): filters =
    # q.filters; filters.append(...)` would grow q's OWN backing array in
    # place. where()/order_by() rebuild a fresh array from scratch instead
    # (the same "no generic clone, rebuild by hand" shape as
    # core.datatype.HashMap.key_list()) specifically to avoid this. ──────
    Query: base = query.where(query.new_query("", "users"), "age", ">", value.fv_int(1))
    Query: extended = query.where(base, "country", "==", value.fv_string("IT"))
    match query.encode_structured_query(base)
        Ok(j: String) =>
            t.assert_eq_string(
                "original query untouched by a later where() on the derived query",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"where\":{\"fieldFilter\":{\"field\":{\"fieldPath\":\"age\"},\"op\":\"GREATER_THAN\",\"value\":{\"integerValue\":\"1\"}}}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("base query should not fail: " + e.message, false)
    match query.encode_structured_query(extended)
        Ok(j: String) =>
            t.assert_true("extended query has both filters", core.strings.contains(j, "compositeFilter"))
        Err(e: QueryError) =>
            t.assert_true("extended query should not fail: " + e.message, false)

    # ── Aggregation queries (:runAggregationQuery) ───────────────────────

    # A bare count() over a top-level collection.
    AggregationQuery: count_agg = query.count(query.new_aggregation_query(query.new_query("", "users")), "total")
    match query.encode_aggregation_query(count_agg)
        Ok(j: String) =>
            t.assert_eq_string(
                "bare count() aggregation",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}]},\"aggregations\":[{\"alias\":\"total\",\"count\":{}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("bare count() should not fail: " + e.message, false)

    # sum() and avg() each name their own field.
    AggregationQuery: sum_agg = query.sum(query.new_aggregation_query(query.new_query("", "orders")), "total_amount", "amount")
    match query.encode_aggregation_query(sum_agg)
        Ok(j: String) =>
            t.assert_eq_string(
                "sum() aggregation",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\"}]},\"aggregations\":[{\"alias\":\"total_amount\",\"sum\":{\"field\":{\"fieldPath\":\"amount\"}}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("sum() should not fail: " + e.message, false)

    AggregationQuery: avg_agg = query.avg(query.new_aggregation_query(query.new_query("", "orders")), "avg_amount", "amount")
    match query.encode_aggregation_query(avg_agg)
        Ok(j: String) =>
            t.assert_eq_string(
                "avg() aggregation",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\"}]},\"aggregations\":[{\"alias\":\"avg_amount\",\"avg\":{\"field\":{\"fieldPath\":\"amount\"}}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("avg() should not fail: " + e.message, false)

    # Multiple aggregations in one request — count() and sum() together.
    AggregationQuery: combined = query.sum(query.count(query.new_aggregation_query(query.new_query("", "orders")), "n"), "total", "amount")
    match query.encode_aggregation_query(combined)
        Ok(j: String) =>
            t.assert_eq_string(
                "count()+sum() combined aggregation",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\"}]},\"aggregations\":[{\"alias\":\"n\",\"count\":{}},{\"alias\":\"total\",\"sum\":{\"field\":{\"fieldPath\":\"amount\"}}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("combined aggregation should not fail: " + e.message, false)

    # An aggregation over a filtered query still carries its own where()
    # — aggregation is applied over whatever the underlying Query matches.
    AggregationQuery: filtered_agg = query.count(query.new_aggregation_query(query.where(query.new_query("", "users"), "age", ">=", value.fv_int(21))), "adults")
    match query.encode_aggregation_query(filtered_agg)
        Ok(j: String) =>
            t.assert_eq_string(
                "count() over a filtered query carries the where clause",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"where\":{\"fieldFilter\":{\"field\":{\"fieldPath\":\"age\"},\"op\":\"GREATER_THAN_OR_EQUAL\",\"value\":{\"integerValue\":\"21\"}}}},\"aggregations\":[{\"alias\":\"adults\",\"count\":{}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("count() over a filtered query should not fail: " + e.message, false)

    # An aggregation over a SUBCOLLECTION query — parent_path folds into
    # the request URL (gcp.firestore.firestore's own job), never into this
    # module's JSON body, exactly like a plain subcollection run_query.
    AggregationQuery: sub_agg = query.count(query.new_aggregation_query(query.new_query("users/u1", "orders")), "n")
    match query.encode_aggregation_query(sub_agg)
        Ok(j: String) =>
            t.assert_eq_string(
                "count() over a subcollection query never leaks parent_path into the body",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\"}]},\"aggregations\":[{\"alias\":\"n\",\"count\":{}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("count() over a subcollection query should not fail: " + e.message, false)

    # Encoding an AggregationQuery with no count()/sum()/avg() called is a
    # real Err, not an empty "aggregations":[] request Firestore would
    # reject anyway.
    match query.encode_aggregation_query(query.new_aggregation_query(query.new_query("", "users")))
        Ok(j: String) =>
            t.assert_true("empty aggregation query should fail, got: " + j, false)
        Err(e: QueryError) =>
            t.assert_true("empty aggregation query error names the problem", core.strings.contains(e.message, "aggregation"))

    # ── Collection-group queries (StructuredQuery.from.allDescendants) ──

    # A bare collection_group() adds "allDescendants":true INSIDE the
    # "from" entry, as a sibling of "collectionId" — not a top-level key.
    Query: cg = query.collection_group(query.new_query("", "orders"))
    t.assert_eq_bool("collection_group() sets all_descendants", cg.all_descendants, true)
    match query.encode_structured_query(cg)
        Ok(j: String) =>
            t.assert_eq_string(
                "bare collection-group query",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\",\"allDescendants\":true}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("bare collection-group query should not fail: " + e.message, false)

    # Combined with a filter — allDescendants sits inside "from", the
    # filter is still its own sibling "where" key, unaffected.
    Query: cg_filtered = query.where(query.collection_group(query.new_query("", "orders")), "status", "==", value.fv_string("shipped"))
    match query.encode_structured_query(cg_filtered)
        Ok(j: String) =>
            t.assert_eq_string(
                "collection-group query with a filter",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\",\"allDescendants\":true}],\"where\":{\"fieldFilter\":{\"field\":{\"fieldPath\":\"status\"},\"op\":\"EQUAL\",\"value\":{\"stringValue\":\"shipped\"}}}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("collection-group query with a filter should not fail: " + e.message, false)

    # A collection-group query can still be scoped to a specific parent
    # document (narrows the search to that document's own subtree rather
    # than the whole database) — parent_path and all_descendants are
    # independent knobs, not mutually exclusive.
    Query: cg_scoped = query.collection_group(query.new_query("users/u1", "orders"))
    t.assert_eq_string("scoped collection-group query keeps its own parent_path", cg_scoped.parent_path, "users/u1")
    match query.encode_structured_query(cg_scoped)
        Ok(j: String) =>
            t.assert_eq_string(
                "collection-group query scoped to a parent document — parent_path never leaks into the body, same as a plain subcollection query",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\",\"allDescendants\":true}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("scoped collection-group query should not fail: " + e.message, false)

    # all_descendants survives where()/order_by()/limit() rebuilding the
    # Query — same thread-through discipline parent_path already has.
    Query: cg_rebuilt = query.limit(query.order_by(query.where(cg, "status", "==", value.fv_string("shipped")), "amount", "desc"), 5)
    t.assert_eq_bool("all_descendants survives where()+order_by()+limit()", cg_rebuilt.all_descendants, true)

    # A plain (non-collection-group) query never emits "allDescendants" at
    # all — not even as "allDescendants":false. Matches Firestore's own
    # convention (the field defaults to false when omitted) and keeps
    # every OTHER already-tested encoding above byte-for-byte unchanged.
    match query.encode_structured_query(query.new_query("", "orders"))
        Ok(j: String) =>
            t.assert_true("plain query never emits allDescendants", not core.strings.contains(j, "allDescendants"))
        Err(e: QueryError) =>
            t.assert_true("plain query should not fail: " + e.message, false)

    # Aggregation over a collection-group query — allDescendants sits
    # inside the nested structuredQuery, same as a plain run_query.
    AggregationQuery: cg_agg = query.count(query.new_aggregation_query(query.collection_group(query.new_query("", "orders"))), "n")
    match query.encode_aggregation_query(cg_agg)
        Ok(j: String) =>
            t.assert_eq_string(
                "count() over a collection-group query",
                j,
                "{\"structuredAggregationQuery\":{\"structuredQuery\":{\"from\":[{\"collectionId\":\"orders\",\"allDescendants\":true}]},\"aggregations\":[{\"alias\":\"n\",\"count\":{}}]}}"
            )
        Err(e: QueryError) =>
            t.assert_true("count() over a collection-group query should not fail: " + e.message, false)

    # ── Cursors and offset (query-result pagination) ─────────────────────

    # offset() alone.
    match query.encode_structured_query(query.offset(query.new_query("", "users"), 20))
        Ok(j: String) =>
            t.assert_eq_string(
                "offset() alone",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"offset\":20}}"
            )
        Err(e: QueryError) =>
            t.assert_true("offset() should not fail: " + e.message, false)

    # start_at() — INCLUSIVE ("before":true).
    match query.encode_structured_query(query.start_at(query.order_by(query.new_query("", "users"), "age", "asc"), [value.fv_int(21)]))
        Ok(j: String) =>
            t.assert_eq_string(
                "start_at() is inclusive (before:true)",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"orderBy\":[{\"field\":{\"fieldPath\":\"age\"},\"direction\":\"ASCENDING\"}],\"startAt\":{\"values\":[{\"integerValue\":\"21\"}],\"before\":true}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("start_at() should not fail: " + e.message, false)

    # start_after() — EXCLUSIVE (before:false) — the "next page" cursor.
    match query.encode_structured_query(query.start_after(query.order_by(query.new_query("", "users"), "age", "asc"), [value.fv_int(21)]))
        Ok(j: String) =>
            t.assert_eq_string(
                "start_after() is exclusive (before:false)",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"orderBy\":[{\"field\":{\"fieldPath\":\"age\"},\"direction\":\"ASCENDING\"}],\"startAt\":{\"values\":[{\"integerValue\":\"21\"}],\"before\":false}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("start_after() should not fail: " + e.message, false)

    # end_before() — EXCLUSIVE (before:true on the END cursor).
    match query.encode_structured_query(query.end_before(query.order_by(query.new_query("", "users"), "age", "asc"), [value.fv_int(65)]))
        Ok(j: String) =>
            t.assert_eq_string(
                "end_before() is exclusive (before:true)",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"orderBy\":[{\"field\":{\"fieldPath\":\"age\"},\"direction\":\"ASCENDING\"}],\"endAt\":{\"values\":[{\"integerValue\":\"65\"}],\"before\":true}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("end_before() should not fail: " + e.message, false)

    # end_at() — INCLUSIVE (before:false on the END cursor).
    match query.encode_structured_query(query.end_at(query.order_by(query.new_query("", "users"), "age", "asc"), [value.fv_int(65)]))
        Ok(j: String) =>
            t.assert_eq_string(
                "end_at() is inclusive (before:false)",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"orderBy\":[{\"field\":{\"fieldPath\":\"age\"},\"direction\":\"ASCENDING\"}],\"endAt\":{\"values\":[{\"integerValue\":\"65\"}],\"before\":false}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("end_at() should not fail: " + e.message, false)

    # Both a start AND an end cursor together, plus a multi-value cursor
    # (matching a two-field order_by) and offset+limit — the full
    # pagination shape a real page-through call would use.
    Query: page_q = query.limit(
        query.offset(
            query.end_at(
                query.start_after(
                    query.order_by(query.order_by(query.new_query("", "users"), "age", "asc"), "name", "asc"),
                    [value.fv_int(21), value.fv_string("Ada")]),
                [value.fv_int(65), value.fv_string("Zoe")]),
            5),
        10)
    match query.encode_structured_query(page_q)
        Ok(j: String) =>
            t.assert_eq_string(
                "combined start+end cursor, multi-value, with offset+limit",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"orderBy\":[{\"field\":{\"fieldPath\":\"age\"},\"direction\":\"ASCENDING\"},{\"field\":{\"fieldPath\":\"name\"},\"direction\":\"ASCENDING\"}],\"startAt\":{\"values\":[{\"integerValue\":\"21\"},{\"stringValue\":\"Ada\"}],\"before\":false},\"endAt\":{\"values\":[{\"integerValue\":\"65\"},{\"stringValue\":\"Zoe\"}],\"before\":false},\"offset\":5,\"limit\":10}}"
            )
        Err(e: QueryError) =>
            t.assert_true("combined cursor query should not fail: " + e.message, false)

    # A second start_at()/start_after() call REPLACES the previous start
    # cursor rather than accumulating — same "last call wins" contract
    # limit()/offset() already have for their own single Int field.
    Query: replaced = query.start_after(query.start_at(query.new_query("", "users"), [value.fv_int(1)]), [value.fv_int(2)])
    match query.encode_structured_query(replaced)
        Ok(j: String) =>
            t.assert_eq_string(
                "a later start cursor call replaces an earlier one, not accumulates",
                j,
                "{\"structuredQuery\":{\"from\":[{\"collectionId\":\"users\"}],\"startAt\":{\"values\":[{\"integerValue\":\"2\"}],\"before\":false}}}"
            )
        Err(e: QueryError) =>
            t.assert_true("replaced-cursor query should not fail: " + e.message, false)

    # offset()/cursors survive where()/limit()/collection_group()
    # rebuilding the Query — same thread-through discipline every other
    # Query field already has.
    Query: cursor_rebuilt = query.collection_group(query.limit(query.where(query.start_after(query.new_query("", "users"), [value.fv_int(1)]), "age", ">", value.fv_int(0)), 3))
    match cursor_rebuilt.start_cursor
        Some(c: QueryCursor) => t.assert_true("start_cursor survives where()+limit()+collection_group()", c.before == false)
        None => t.assert_true("start_cursor survives where()+limit()+collection_group()", false)

    # A plain query never emits offset/startAt/endAt at all — matches the
    # same "omit, don't emit a false/zero default" convention
    # allDescendants already has.
    match query.encode_structured_query(query.new_query("", "users"))
        Ok(j: String) =>
            t.assert_true("plain query never emits offset", not core.strings.contains(j, "offset"))
            t.assert_true("plain query never emits startAt", not core.strings.contains(j, "startAt"))
            t.assert_true("plain query never emits endAt", not core.strings.contains(j, "endAt"))
        Err(e: QueryError) =>
            t.assert_true("plain query should not fail: " + e.message, false)

    t.print_summary("gcp.firestore.query")
    return 0

sync fn must_encode_op(t: TestReport, op: String) -> String
    Query: q = query.where(query.new_query("", "c"), "f", op, value.fv_int(1))
    match query.encode_structured_query(q)
        Err(e: QueryError) =>
            t.assert_true("op '" + op + "' should not fail: " + e.message, false)
            return ""
        Ok(j: String) =>
            match core.strings.index_of(j, "\"op\":\"")
                None =>
                    t.assert_true("op '" + op + "' produced no op field", false)
                    return ""
                Some(op_start: Int) =>
                    Int: from = op_start + 6
                    match core.strings.index_of_from(j, "\"", from)
                        None =>
                            t.assert_true("op '" + op + "' op field never closes", false)
                            return ""
                        Some(op_end: Int) =>
                            return j.substring(from, op_end)
