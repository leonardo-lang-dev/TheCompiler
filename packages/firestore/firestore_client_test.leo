# packages/firestore/firestore_client_test.leo — gcp.firestore.firestore
# real end-to-end integration test, run against the official local
# Firestore emulator (`gcloud emulators firestore start`, or the
# standalone jar — see runtime/demo_firestore_smoke.sh), never mocked and
# never real GCP credentials. Mirrors packages/s3/s3_client_test.leo's own
# "real local server, real wire round trip" discipline: the emulator
# speaks the identical REST API on localhost and does not validate the
# bearer token's contents, but a request still has to be genuinely
# well-formed (right URL shape, right JSON body shape) for it to accept
# one — this is not a stub.
module tests.firestore_client_test

import core.testing
import core.datatype.HashMap
import gcp.firestore.value as value
import gcp.firestore.document as document
import gcp.auth as auth
import gcp.firestore.firestore as firestore
import gcp.firestore.query as query

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Credentials: creds = auth.static_token("owner")
    FirestoreClient: c = firestore.new_client("leo-firestore-test", "(default)", creds, "http://127.0.0.1:8080/v1")
    String: collection = "leo_client_test_users"

    # ── create with an explicit document ID ──────────────────────────────
    HashMap(String, FirestoreValue): fields1 = document.new_fields()
    fields1.set("name", value.fv_string("Ada Lovelace"))
    fields1.set("age", value.fv_int(36))
    fields1.set("active", value.fv_bool(true))
    match firestore.create(c, collection, "ada", fields1)
        Err(e: FirestoreError) => t.assert_true("create('ada') succeeds (" + e.message + ")", false)
        Ok(doc: Document) =>
            t.assert_true("create('ada') returns a non-empty name", doc.name.len() > 0)

    # ── get: round-trips the fields ──────────────────────────────────────
    match firestore.get(c, collection, "ada")
        Err(e: FirestoreError) => t.assert_true("get('ada') succeeds (" + e.message + ")", false)
        Ok(doc: Document) =>
            match doc.fields.get("name")
                Some(v: FirestoreValue) => t.assert_eq_string("get('ada').name round-trips", v.as_string(), "Ada Lovelace")
                None => t.assert_true("get('ada') has a 'name' field", false)
            match doc.fields.get("age")
                Some(v: FirestoreValue) => t.assert_eq_int("get('ada').age round-trips", v.as_int(), 36)
                None => t.assert_true("get('ada') has an 'age' field", false)

    # ── create with a server-generated ID ────────────────────────────────
    HashMap(String, FirestoreValue): fields2 = document.new_fields()
    fields2.set("name", value.fv_string("Grace Hopper"))
    match firestore.create(c, collection, "", fields2)
        Err(e: FirestoreError) => t.assert_true("create('') with generated ID succeeds (" + e.message + ")", false)
        Ok(doc: Document) => t.assert_true("create('') with generated ID returns a non-empty name", doc.name.len() > 0)

    # ── update: partial, via an explicit field mask ──────────────────────
    HashMap(String, FirestoreValue): fields3 = document.new_fields()
    fields3.set("age", value.fv_int(37))
    Array(String): mask = ["age"]
    match firestore.update(c, collection, "ada", fields3, mask)
        Err(e: FirestoreError) => t.assert_true("update('ada', mask=[age]) succeeds (" + e.message + ")", false)
        Ok(u: Document) => ()
    match firestore.get(c, collection, "ada")
        Err(e: FirestoreError) => t.assert_true("get('ada') after masked update succeeds (" + e.message + ")", false)
        Ok(doc: Document) =>
            match doc.fields.get("age")
                Some(v: FirestoreValue) => t.assert_eq_int("masked update changed 'age'", v.as_int(), 37)
                None => t.assert_true("masked update kept an 'age' field", false)
            match doc.fields.get("name")
                Some(v: FirestoreValue) => t.assert_eq_string("masked update left 'name' untouched", v.as_string(), "Ada Lovelace")
                None => t.assert_true("masked update did not delete 'name'", false)

    # ── list: sees both created documents ────────────────────────────────
    match firestore.list(c, collection, 0, "")
        Err(e: FirestoreError) => t.assert_true("list(collection) succeeds (" + e.message + ")", false)
        Ok(res: FirestoreListResult) =>
            t.assert_true("list(collection) sees at least 2 documents", res.documents.len() >= 2)

    # ── run_query: a where() filter finds 'ada' (age=37) but not
    # 'Grace Hopper' (no 'age' field at all — Firestore excludes documents
    # missing the filtered field from an inequality query, not just ones
    # that fail the comparison) ──────────────────────────────────────────
    Query: q = query.limit(query.where(query.new_query("", collection), "age", ">=", value.fv_int(30)), 10)
    match firestore.run_query(c, q)
        Err(e: FirestoreError) => t.assert_true("run_query(age >= 30) succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("run_query(age >= 30) finds exactly 'ada'", docs.len(), 1)
            match docs.len() == 1
                true =>
                    match docs.get(0).fields.get("name")
                        Some(v: FirestoreValue) => t.assert_eq_string("run_query result is 'ada'", v.as_string(), "Ada Lovelace")
                        None => t.assert_true("run_query result has a 'name' field", false)
                false => ()

    # ── run_query: an equality filter that matches nothing ──────────────
    Query: q_none = query.where(query.new_query("", collection), "age", "==", value.fv_int(999))
    match firestore.run_query(c, q_none)
        Err(e: FirestoreError) => t.assert_true("run_query(age == 999) succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) => t.assert_eq_int("run_query(age == 999) finds nothing", docs.len(), 0)

    # ── run_query: subcollection query, scoped to 'ada's own "orders"
    # subcollection (leo_client_test_users/ada/orders) — must see ONLY the
    # document created there, never a document in a DIFFERENT top-level
    # collection that happens to share the same collection ID ("orders").
    # This is the actual regression this test exists for: before
    # subcollection query support, query.new_query only ever accepted a
    # single collection-path string with no way to distinguish "the
    # top-level orders collection" from "ada's own orders subcollection" —
    # a query.leo bug would have silently folded a "/"-containing path
    # into StructuredQuery.from.collectionId (which Firestore's real API
    # rejects outright — a genuine wire-level distinction, not just a
    # naming convenience). ──────────────────────────────────────────────
    String: parent_doc_path = document.join_path(collection, "ada")
    HashMap(String, FirestoreValue): sub_order_fields = document.new_fields()
    sub_order_fields.set("item", value.fv_string("keyboard"))
    sub_order_fields.set("amount", value.fv_int(40))
    match firestore.create(c, parent_doc_path + "/orders", "order1", sub_order_fields)
        Err(e: FirestoreError) => t.assert_true("create subcollection order succeeds (" + e.message + ")", false)
        Ok(doc: Document) => t.assert_true("create subcollection order returns a non-empty name", doc.name.len() > 0)

    HashMap(String, FirestoreValue): decoy_fields = document.new_fields()
    decoy_fields.set("item", value.fv_string("decoy-top-level-order"))
    decoy_fields.set("amount", value.fv_int(999))
    match firestore.create(c, "orders", "decoy1", decoy_fields)
        Err(e: FirestoreError) => t.assert_true("create decoy top-level 'orders' doc succeeds (" + e.message + ")", false)
        Ok(doc: Document) => ()

    Query: sub_q = query.new_query(parent_doc_path, "orders")
    match firestore.run_query(c, sub_q)
        Err(e: FirestoreError) => t.assert_true("subcollection run_query succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("subcollection run_query finds exactly the one order under 'ada', not the top-level decoy", docs.len(), 1)
            match docs.len() == 1
                true =>
                    match docs.get(0).fields.get("item")
                        Some(v: FirestoreValue) => t.assert_eq_string("subcollection run_query result is 'ada's own order", v.as_string(), "keyboard")
                        None => t.assert_true("subcollection run_query result has an 'item' field", false)
                false => ()

    # ── same query scoped to the top-level "orders" collection instead
    # must see the decoy and NOT 'ada's subcollection order — proves
    # isolation holds in both directions, not just one. ──────────────────
    Query: top_q = query.new_query("", "orders")
    match firestore.run_query(c, top_q)
        Err(e: FirestoreError) => t.assert_true("top-level 'orders' run_query succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("top-level 'orders' run_query finds exactly the decoy, not 'ada's subcollection order", docs.len(), 1)
            match docs.len() == 1
                true =>
                    match docs.get(0).fields.get("item")
                        Some(v: FirestoreValue) => t.assert_eq_string("top-level 'orders' run_query result is the decoy", v.as_string(), "decoy-top-level-order")
                        None => t.assert_true("top-level 'orders' run_query result has an 'item' field", false)
                false => ()

    # ── run_aggregation_query: count/sum/avg over 'ada's own "orders"
    # subcollection — add a second order (amount 60, alongside order1's
    # amount 40) so count/sum/avg are all genuinely distinguishable from a
    # single-document result. Scoped the same way a plain subcollection
    # run_query is (AggregationQuery.query.parent_path), so this is also
    # the aggregation side of the isolation proof above: it must count the
    # TWO subcollection orders, never the top-level decoy. ──────────────
    HashMap(String, FirestoreValue): sub_order2_fields = document.new_fields()
    sub_order2_fields.set("item", value.fv_string("mouse"))
    sub_order2_fields.set("amount", value.fv_int(60))
    match firestore.create(c, parent_doc_path + "/orders", "order2", sub_order2_fields)
        Err(e: FirestoreError) => t.assert_true("create second subcollection order succeeds (" + e.message + ")", false)
        Ok(doc: Document) => ()

    AggregationQuery: sub_count_agg = query.count(query.new_aggregation_query(query.new_query(parent_doc_path, "orders")), "n")
    match firestore.run_aggregation_query(c, sub_count_agg)
        Err(e: FirestoreError) => t.assert_true("subcollection count() succeeds (" + e.message + ")", false)
        Ok(m: HashMap(String, FirestoreValue)) =>
            match m.get("n")
                Some(v: FirestoreValue) => t.assert_eq_int("subcollection count() finds exactly the two orders under 'ada', not the top-level decoy", v.as_int(), 2)
                None => t.assert_true("subcollection count() result has an 'n' field", false)

    AggregationQuery: sub_sum_agg = query.sum(query.new_aggregation_query(query.new_query(parent_doc_path, "orders")), "total", "amount")
    match firestore.run_aggregation_query(c, sub_sum_agg)
        Err(e: FirestoreError) => t.assert_true("subcollection sum() succeeds (" + e.message + ")", false)
        Ok(m: HashMap(String, FirestoreValue)) =>
            match m.get("total")
                Some(v: FirestoreValue) => t.assert_eq_int("subcollection sum(amount) is 40 + 60", v.as_int(), 100)
                None => t.assert_true("subcollection sum() result has a 'total' field", false)

    AggregationQuery: sub_avg_agg = query.avg(query.new_aggregation_query(query.new_query(parent_doc_path, "orders")), "average", "amount")
    match firestore.run_aggregation_query(c, sub_avg_agg)
        Err(e: FirestoreError) => t.assert_true("subcollection avg() succeeds (" + e.message + ")", false)
        Ok(m: HashMap(String, FirestoreValue)) =>
            match m.get("average")
                Some(v: FirestoreValue) => t.assert_eq_float("subcollection avg(amount) is (40 + 60) / 2", v.as_double(), 50.0, 0.001)
                None => t.assert_true("subcollection avg() result has an 'average' field", false)

    # ── same aggregation scoped to the top-level "orders" collection
    # instead must count only the decoy — the reverse isolation check,
    # matching the plain run_query pair above. ──────────────────────────
    AggregationQuery: top_count_agg = query.count(query.new_aggregation_query(query.new_query("", "orders")), "n")
    match firestore.run_aggregation_query(c, top_count_agg)
        Err(e: FirestoreError) => t.assert_true("top-level count() succeeds (" + e.message + ")", false)
        Ok(m: HashMap(String, FirestoreValue)) =>
            match m.get("n")
                Some(v: FirestoreValue) => t.assert_eq_int("top-level count() finds exactly the decoy, not 'ada's two subcollection orders", v.as_int(), 1)
                None => t.assert_true("top-level count() result has an 'n' field", false)

    # ── run_query/run_aggregation_query: collection-group query
    # (StructuredQuery.from.allDescendants) — a SECOND user 'bob' gets his
    # own independent "orders" subcollection (a DIFFERENT parent document
    # from 'ada's), so a collection-group scan over "orders" has three
    # genuinely distinct sources to find: 'ada's 2 orders, 'bob's 1 order,
    # and the top-level decoy (a top-level collection IS itself a
    # "descendant" of the database root, per Firestore's own semantics) —
    # 4 total. This is the thing a plain (non-collection-group) query,
    # scoped to any single parent, structurally cannot do: it proves
    # `collection_group()` genuinely searches across independent parents,
    # not just a wider single subtree. ───────────────────────────────────
    HashMap(String, FirestoreValue): bob_fields = document.new_fields()
    bob_fields.set("name", value.fv_string("Bob Builder"))
    match firestore.create(c, collection, "bob", bob_fields)
        Err(e: FirestoreError) => t.assert_true("create('bob') succeeds (" + e.message + ")", false)
        Ok(doc: Document) => ()

    String: bob_doc_path = document.join_path(collection, "bob")
    HashMap(String, FirestoreValue): bob_order_fields = document.new_fields()
    bob_order_fields.set("item", value.fv_string("monitor"))
    bob_order_fields.set("amount", value.fv_int(200))
    match firestore.create(c, bob_doc_path + "/orders", "order1", bob_order_fields)
        Err(e: FirestoreError) => t.assert_true("create bob's subcollection order succeeds (" + e.message + ")", false)
        Ok(doc: Document) => ()

    Query: cg_q = query.collection_group(query.new_query("", "orders"))
    match firestore.run_query(c, cg_q)
        Err(e: FirestoreError) => t.assert_true("collection-group run_query succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("collection-group run_query finds all four orders across ada, bob, and the top-level decoy", docs.len(), 4)

    AggregationQuery: cg_count_agg = query.count(query.new_aggregation_query(query.collection_group(query.new_query("", "orders"))), "n")
    match firestore.run_aggregation_query(c, cg_count_agg)
        Err(e: FirestoreError) => t.assert_true("collection-group count() succeeds (" + e.message + ")", false)
        Ok(m: HashMap(String, FirestoreValue)) =>
            match m.get("n")
                Some(v: FirestoreValue) => t.assert_eq_int("collection-group count() agrees with collection-group run_query", v.as_int(), 4)
                None => t.assert_true("collection-group count() result has an 'n' field", false)

    # A collection-group query SCOPED to 'ada's own document instead must
    # see only 'ada's two orders — parent_path narrows a collection-group
    # query to that document's own subtree, same as it does for a plain
    # subcollection query, rather than being ignored once all_descendants
    # is set.
    Query: cg_scoped_q = query.collection_group(query.new_query(parent_doc_path, "orders"))
    match firestore.run_query(c, cg_scoped_q)
        Err(e: FirestoreError) => t.assert_true("parent-scoped collection-group run_query succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("parent-scoped collection-group run_query finds only 'ada's own two orders, not bob's or the decoy", docs.len(), 2)

    # ── run_query: cursor-based pagination (start_at/start_after/
    # end_before/end_at) and offset — a dedicated collection with 5
    # documents ranked 1..5, paged through 2 at a time via start_after,
    # proving each page picks up exactly where the previous one left off
    # (no gaps, no overlap, no duplicates) — the actual regression this
    # exists for: a cursor built from the wrong field, or an inclusive/
    # exclusive mixup, would silently repeat or skip a rank. ─────────────
    String: page_collection = "leo_client_test_pagination"
    Int: rank = 1
    loop
        match rank > 5
            true => break
            false => ()
        HashMap(String, FirestoreValue): rank_fields = document.new_fields()
        rank_fields.set("rank", value.fv_int(rank))
        match firestore.create(c, page_collection, "doc" + (rank as String), rank_fields)
            Err(e: FirestoreError) => t.assert_true("create pagination doc " + (rank as String) + " succeeds (" + e.message + ")", false)
            Ok(doc: Document) => ()
        rank = rank + 1

    Query: page1_q = query.limit(query.order_by(query.new_query("", page_collection), "rank", "asc"), 2)
    Array(Int): page1_ranks = []
    match firestore.run_query(c, page1_q)
        Err(e: FirestoreError) => t.assert_true("pagination page 1 succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("pagination page 1 has exactly 2 docs", docs.len(), 2)
            page1_ranks = doc_ranks(docs)
            t.assert_eq_int("pagination page 1 starts at rank 1", page1_ranks.get(0), 1)
            t.assert_eq_int("pagination page 1 ends at rank 2", page1_ranks.get(1), 2)

    Query: page2_q = query.limit(query.start_after(query.order_by(query.new_query("", page_collection), "rank", "asc"), [value.fv_int(2)]), 2)
    Array(Int): page2_ranks = []
    match firestore.run_query(c, page2_q)
        Err(e: FirestoreError) => t.assert_true("pagination page 2 succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("pagination page 2 has exactly 2 docs", docs.len(), 2)
            page2_ranks = doc_ranks(docs)
            t.assert_eq_int("pagination page 2 starts at rank 3 (start_after is exclusive of rank 2)", page2_ranks.get(0), 3)
            t.assert_eq_int("pagination page 2 ends at rank 4", page2_ranks.get(1), 4)

    Query: page3_q = query.limit(query.start_after(query.order_by(query.new_query("", page_collection), "rank", "asc"), [value.fv_int(4)]), 2)
    match firestore.run_query(c, page3_q)
        Err(e: FirestoreError) => t.assert_true("pagination page 3 succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("pagination page 3 has exactly the last doc (rank 5)", docs.len(), 1)
            match docs.len() == 1
                true => t.assert_eq_int("pagination page 3 is rank 5", doc_ranks(docs).get(0), 5)
                false => ()

    # start_at() is INCLUSIVE — starting at rank 3 must include rank 3
    # itself, unlike start_after(3) (which page 2/3 above already prove
    # excludes it).
    Query: start_at_q = query.limit(query.start_at(query.order_by(query.new_query("", page_collection), "rank", "asc"), [value.fv_int(3)]), 1)
    match firestore.run_query(c, start_at_q)
        Err(e: FirestoreError) => t.assert_true("start_at(3) succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("start_at(3) has exactly 1 doc", docs.len(), 1)
            match docs.len() == 1
                true => t.assert_eq_int("start_at(3) includes rank 3 itself", doc_ranks(docs).get(0), 3)
                false => ()

    # offset() reaches the same page 2 a cursor does — cross-validating
    # the two pagination mechanisms agree with each other, not just with
    # themselves.
    Query: offset_q = query.limit(query.offset(query.order_by(query.new_query("", page_collection), "rank", "asc"), 2), 2)
    match firestore.run_query(c, offset_q)
        Err(e: FirestoreError) => t.assert_true("offset(2) succeeds (" + e.message + ")", false)
        Ok(docs: Array(Document)) =>
            t.assert_eq_int("offset(2) has exactly 2 docs", docs.len(), 2)
            match docs.len() == 2
                true =>
                    Array(Int): offset_ranks = doc_ranks(docs)
                    t.assert_eq_int("offset(2) reaches the same page cursor-based start_after(2) does — rank 3", offset_ranks.get(0), 3)
                    t.assert_eq_int("offset(2) reaches the same page cursor-based start_after(2) does — rank 4", offset_ranks.get(1), 4)
                false => ()

    # ── get on a missing document: real NOT_FOUND error path ────────────
    match firestore.get(c, collection, "does-not-exist")
        Err(e: FirestoreError) =>
            t.assert_true("get on a missing document returns an error", true)
            t.assert_eq_int("get on a missing document returns 404", e.status, 404)
        Ok(doc: Document) => t.assert_true("get on a missing document returns an error", false)

    # ── delete ────────────────────────────────────────────────────────────
    match firestore.delete(c, collection, "ada")
        Err(e: FirestoreError) => t.assert_true("delete('ada') succeeds (" + e.message + ")", false)
        Ok(u: Bool) => t.assert_true("delete('ada') succeeds", true)

    match firestore.get(c, collection, "ada")
        Err(e: FirestoreError) => t.assert_true("get('ada') after delete returns an error", true)
        Ok(doc: Document) => t.assert_true("get('ada') after delete returns an error", false)

    t.print_summary("gcp.firestore.firestore (real Firestore emulator integration)")
    return t.failed

# Extracts the "rank" field (Int) from each document, in the SAME order
# the array itself is in — pagination assertions above check both the
# count AND the exact rank sequence, not just "some docs came back".
sync fn doc_ranks(docs: Array(Document)) -> Array(Int)
    Array(Int): ranks = []
    Int: i = 0
    Int: n = docs.len()
    loop
        match i >= n
            true => break
            false => ()
        match docs.get(i).fields.get("rank")
            Some(v: FirestoreValue) => ranks.append(v.as_int())
            None => ()
        i = i + 1
    return ranks
