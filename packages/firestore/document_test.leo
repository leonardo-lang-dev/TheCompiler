# packages/firestore/document_test.leo — gcp.firestore.document
# correctness. Hermetic: no network — percent-encoding, path joining, and
# the Document JSON envelope (name/fields/createTime/updateTime) checked
# against literal wire JSON, mirroring value_test.leo's own discipline.
module tests.firestore_document_test

import core.testing
import core.json
import core.datatype.HashMap
import gcp.firestore.value as value
import gcp.firestore.document as document

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── percent_encode_segment ───────────────────────────────────────────
    t.assert_eq_string("percent_encode: unreserved chars pass through", document.percent_encode_segment("abcXYZ019-_.~"), "abcXYZ019-_.~")
    t.assert_eq_string("percent_encode: space becomes %20", document.percent_encode_segment("a b"), "a%20b")
    # Unlike s3.sigv4's path-segment encoding, a document ID is always ONE
    # segment — '/' is a literal character to escape, never a separator.
    t.assert_eq_string("percent_encode: '/' is escaped (document IDs are one segment)", document.percent_encode_segment("a/b"), "a%2Fb")
    t.assert_eq_string("percent_encode: uppercase hex digits", document.percent_encode_segment("a$b"), "a%24b")

    # ── join_path ─────────────────────────────────────────────────────────
    t.assert_eq_string("join_path: empty document_id addresses the collection itself", document.join_path("users", ""), "users")
    t.assert_eq_string("join_path: non-empty document_id is appended and encoded", document.join_path("users", "ada lovelace"), "users/ada%20lovelace")
    t.assert_eq_string("join_path: nested collection path passes through unencoded", document.join_path("users/u1/orders", "o1"), "users/u1/orders/o1")

    # ── encode_fields_body ───────────────────────────────────────────────
    HashMap(String, FirestoreValue): fields = document.new_fields()
    fields.set("name", value.fv_string("Ada"))
    t.assert_eq_string("encode_fields_body wraps fields in a top-level 'fields' key", document.encode_fields_body(fields), "{\"fields\":{\"name\":{\"stringValue\":\"Ada\"}}}")

    HashMap(String, FirestoreValue): no_fields = document.new_fields()
    t.assert_eq_string("encode_fields_body with no fields is still a valid empty object", document.encode_fields_body(no_fields), "{\"fields\":{}}")

    # ── decode: a full Document envelope ─────────────────────────────────
    String: doc_json = "{\"name\":\"projects/p/databases/(default)/documents/users/u1\",\"fields\":{\"name\":{\"stringValue\":\"Ada\"},\"age\":{\"integerValue\":\"36\"}},\"createTime\":\"2024-01-01T00:00:00.000000Z\",\"updateTime\":\"2024-06-01T00:00:00.000000Z\"}"
    match core.json.parse(doc_json)
        Err(e: JsonError) => t.assert_true("Document JSON parses (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match document.decode(j)
                Err(e: DocumentError) => t.assert_true("Document decodes (" + e.message + ")", false)
                Ok(doc: Document) =>
                    t.assert_eq_string("decoded Document.name", doc.name, "projects/p/databases/(default)/documents/users/u1")
                    t.assert_eq_string("decoded Document.create_time", doc.create_time, "2024-01-01T00:00:00.000000Z")
                    t.assert_eq_string("decoded Document.update_time", doc.update_time, "2024-06-01T00:00:00.000000Z")
                    match doc.fields.get("name")
                        Some(v: FirestoreValue) => t.assert_eq_string("decoded Document field 'name'", v.as_string(), "Ada")
                        None => t.assert_true("decoded Document has a 'name' field", false)
                    match doc.fields.get("age")
                        Some(v: FirestoreValue) => t.assert_eq_int("decoded Document field 'age'", v.as_int(), 36)
                        None => t.assert_true("decoded Document has an 'age' field", false)

    # ── decode: missing "fields"/"createTime"/"updateTime" default cleanly ──
    String: bare_json = "{\"name\":\"projects/p/databases/(default)/documents/users/u2\"}"
    match core.json.parse(bare_json)
        Err(e: JsonError) => t.assert_true("bare Document JSON parses (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match document.decode(j)
                Err(e: DocumentError) => t.assert_true("bare Document decodes (" + e.message + ")", false)
                Ok(doc: Document) =>
                    t.assert_eq_int("bare Document has 0 fields", doc.fields.len(), 0)
                    t.assert_eq_string("bare Document create_time defaults to empty", doc.create_time, "")
                    t.assert_eq_string("bare Document update_time defaults to empty", doc.update_time, "")

    # ── decode: a malformed field value propagates as a DocumentError ────
    # A field object with none of the known Value wrapper keys — value.decode
    # rejects it, and document.decode must surface that as its own error
    # rather than silently dropping the field or panicking.
    String: bad_json = "{\"name\":\"x\",\"fields\":{\"broken\":{}}}"
    match core.json.parse(bad_json)
        Err(e: JsonError) => t.assert_true("malformed-field Document JSON parses (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match document.decode(j)
                Err(e: DocumentError) => t.assert_true("malformed field value surfaces as a DocumentError", true)
                Ok(doc: Document) => t.assert_true("malformed field value surfaces as a DocumentError", false)

    t.print_summary("gcp.firestore.document")
    return t.failed
