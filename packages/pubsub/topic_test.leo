# packages/pubsub/topic_test.leo — gcp.pubsub.topic wire encode/decode
# correctness. Hermetic — no network, fixed JSON vectors, same
# discipline as gcp.secretmanager.secret_test.leo.
module tests.pubsub_topic_test

import core.testing
import core.json
import core.bytes
import core.datatype.HashMap
import gcp.pubsub.topic as topic

fn get_or_empty(m: HashMap(String, String), k: String) -> String
    match m.get(k)
        Some(v: String) => return v
        None => return ""

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Topic round trip ──────────────────────────────────────────────
    HashMap(String, String): labels = topic.new_string_map()
    labels.set("env", "prod")
    Topic: full_topic = Topic(name: "projects/p/topics/t", labels: labels, message_retention_duration: "600s")
    String: encoded = topic.encode_topic_body(full_topic)
    match core.json.parse(encoded)
        Err(e: JsonError) => t.assert_true("encode_topic_body produces valid JSON (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Topic: decoded = topic.decode_topic(j)
            HashMap(String, String): decoded_labels = decoded.labels
            t.assert_eq_string("encode/decode round trip: labels.env", get_or_empty(decoded_labels, "env"), "prod")
            t.assert_eq_string("encode/decode round trip: messageRetentionDuration", decoded.message_retention_duration, "600s")

    # `name` is never part of the encoded create/patch body (server-assigned) —
    # decoding a real GET/create RESPONSE still picks it up.
    match core.json.parse("{\"name\":\"projects/p/topics/t\",\"labels\":{},\"messageRetentionDuration\":\"\"}")
        Err(e: JsonError) => t.assert_true("parse fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Topic: decoded = topic.decode_topic(j)
            t.assert_eq_string("decode_topic reads 'name' from a response", decoded.name, "projects/p/topics/t")

    # Missing 'labels'/'messageRetentionDuration' entirely — the same
    # "missing key is the empty case, not a parse error" leniency every
    # other GCP package's own wire decoder documents.
    match core.json.parse("{\"name\":\"projects/p/topics/bare\"}")
        Err(e: JsonError) => t.assert_true("parse bare fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Topic: decoded = topic.decode_topic(j)
            HashMap(String, String): decoded_labels = decoded.labels
            t.assert_eq_int("decode_topic defaults labels to an empty map when absent", decoded_labels.len(), 0)
            t.assert_eq_string("decode_topic defaults messageRetentionDuration to \"\" when absent", decoded.message_retention_duration, "")

    # ── PubsubMessage / publish encode ──────────────────────────────────
    Array(Byte): payload = core.bytes.from_string("hello pubsub")
    PubsubMessage: m1 = topic.new_message(payload)
    Array(Byte): empty_bytes = []
    HashMap(String, String): attrs = topic.new_string_map()
    attrs.set("kind", "test")
    PubsubMessage: m2 = PubsubMessage(data: empty_bytes, attributes: attrs, message_id: "", publish_time: "", ordering_key: "order-1")

    Array(PubsubMessage): msgs = [m1, m2]
    String: publish_body = topic.encode_publish_body(msgs)
    match core.json.parse(publish_body)
        Err(e: JsonError) => t.assert_true("encode_publish_body produces valid JSON (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match j.get("messages")
                None => t.assert_true("publish body has a 'messages' array", false)
                Some(arr: JsonValue) =>
                    t.assert_eq_int("publish body has 2 messages", arr.len(), 2)
                    match arr.at(0)
                        Some(m0: JsonValue) =>
                            PubsubMessage: decoded0 = topic.decode_message(m0)
                            t.assert_eq_string("message 0 data round-trips through base64", core.bytes.to_string(decoded0.data), "hello pubsub")
                        None => t.assert_true("message 0 present", false)
                    match arr.at(1)
                        Some(m1v: JsonValue) =>
                            PubsubMessage: decoded1 = topic.decode_message(m1v)
                            Array(Byte): decoded1_data = decoded1.data
                            HashMap(String, String): decoded1_attrs = decoded1.attributes
                            t.assert_eq_int("message 1 (empty data, attribute-only) decodes with 0-length data", decoded1_data.len(), 0)
                            t.assert_eq_string("message 1 attribute round-trips", get_or_empty(decoded1_attrs, "kind"), "test")
                            t.assert_eq_string("message 1 orderingKey round-trips", decoded1.ordering_key, "order-1")
                        None => t.assert_true("message 1 present", false)

    # ── decode_message: server-populated fields (messageId/publishTime) ──
    match core.json.parse("{\"data\":\"\",\"messageId\":\"123456\",\"publishTime\":\"2024-01-01T00:00:00Z\"}")
        Err(e: JsonError) => t.assert_true("parse message fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            PubsubMessage: decoded = topic.decode_message(j)
            Array(Byte): decoded_data = decoded.data
            t.assert_eq_string("decode_message reads messageId", decoded.message_id, "123456")
            t.assert_eq_string("decode_message reads publishTime", decoded.publish_time, "2024-01-01T00:00:00Z")
            t.assert_eq_int("decode_message with empty 'data' string decodes to 0-length bytes", decoded_data.len(), 0)

    # ── decode_publish_response ──────────────────────────────────────────
    match core.json.parse("{\"messageIds\":[\"1\",\"2\",\"3\"]}")
        Err(e: JsonError) => t.assert_true("parse publish-response fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match topic.decode_publish_response(j)
                Err(e: TopicError) => t.assert_true("decode_publish_response succeeds on a well-formed response (" + e.message + ")", false)
                Ok(ids: Array(String)) =>
                    t.assert_eq_int("decode_publish_response returns 3 IDs", ids.len(), 3)
                    t.assert_eq_string("decode_publish_response preserves order", ids.get(1), "2")

    match core.json.parse("{}")
        Err(e: JsonError) => t.assert_true("parse empty fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match topic.decode_publish_response(j)
                Err(e: TopicError) => t.assert_true("decode_publish_response rejects a response missing 'messageIds'", true)
                Ok(ids: Array(String)) => t.assert_true("decode_publish_response rejects a response missing 'messageIds'", false)

    t.print_summary("gcp.pubsub.topic")
    return t.failed
