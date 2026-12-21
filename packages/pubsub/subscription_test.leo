# packages/pubsub/subscription_test.leo — gcp.pubsub.subscription wire
# encode/decode correctness. Hermetic — no network, fixed JSON vectors,
# same discipline as gcp.pubsub.topic_test.leo/gcp.secretmanager.
# secret_test.leo.
module tests.pubsub_subscription_test

import core.testing
import core.json
import core.datatype.HashMap
import gcp.pubsub.topic as topic
import gcp.pubsub.subscription as subscription

fn get_or_empty(m: HashMap(String, String), k: String) -> String
    match m.get(k)
        Some(v: String) => return v
        None => return ""

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Subscription round trip: every optional policy present ──────────
    Subscription: base = Subscription(name: "", topic: "projects/p/topics/t", ack_deadline_seconds: 30, retain_acked_messages: true, message_retention_duration: "", labels: topic.new_string_map(), enable_message_ordering: true, filter: "attributes.kind = \"test\"", enable_exactly_once_delivery: true, expiration: Some(ExpirationPolicy(ttl: "86400s")), dead_letter: Some(DeadLetterPolicy(dead_letter_topic: "projects/p/topics/dlq", max_delivery_attempts: 5)), retry: Some(RetryPolicy(minimum_backoff: "10s", maximum_backoff: "600s")))

    String: encoded = subscription.encode_subscription_body(base)
    match core.json.parse(encoded)
        Err(e: JsonError) => t.assert_true("encode_subscription_body produces valid JSON (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Subscription: decoded = subscription.decode_subscription(j)
            t.assert_eq_string("round trip: topic", decoded.topic, "projects/p/topics/t")
            t.assert_eq_int("round trip: ackDeadlineSeconds", decoded.ack_deadline_seconds, 30)
            t.assert_eq_bool("round trip: retainAckedMessages", decoded.retain_acked_messages, true)
            t.assert_eq_bool("round trip: enableMessageOrdering", decoded.enable_message_ordering, true)
            t.assert_eq_string("round trip: filter", decoded.filter, "attributes.kind = \"test\"")
            t.assert_eq_bool("round trip: enableExactlyOnceDelivery", decoded.enable_exactly_once_delivery, true)
            match decoded.expiration
                Some(e: ExpirationPolicy) => t.assert_eq_string("round trip: expirationPolicy.ttl", e.ttl, "86400s")
                None => t.assert_true("round trip: expirationPolicy present", false)
            match decoded.dead_letter
                Some(d: DeadLetterPolicy) =>
                    t.assert_eq_string("round trip: deadLetterPolicy.deadLetterTopic", d.dead_letter_topic, "projects/p/topics/dlq")
                    t.assert_eq_int("round trip: deadLetterPolicy.maxDeliveryAttempts", d.max_delivery_attempts, 5)
                None => t.assert_true("round trip: deadLetterPolicy present", false)
            match decoded.retry
                Some(r: RetryPolicy) =>
                    t.assert_eq_string("round trip: retryPolicy.minimumBackoff", r.minimum_backoff, "10s")
                    t.assert_eq_string("round trip: retryPolicy.maximumBackoff", r.maximum_backoff, "600s")
                None => t.assert_true("round trip: retryPolicy present", false)

    # ── Subscription round trip: every optional policy ABSENT (defaults) ─
    Subscription: bare = subscription.new_subscription("projects/p/topics/t")
    String: bare_encoded = subscription.encode_subscription_body(bare)
    match core.json.parse(bare_encoded)
        Err(e: JsonError) => t.assert_true("encode bare subscription produces valid JSON (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match j.get("ackDeadlineSeconds")
                None => t.assert_true("bare subscription omits ackDeadlineSeconds (0 means unset)", true)
                Some(v: JsonValue) => t.assert_true("bare subscription omits ackDeadlineSeconds (0 means unset)", false)
            Subscription: decoded = subscription.decode_subscription(j)
            match decoded.expiration
                None => t.assert_true("bare subscription decodes with no expirationPolicy", true)
                Some(e: ExpirationPolicy) => t.assert_true("bare subscription decodes with no expirationPolicy", false)
            match decoded.dead_letter
                None => t.assert_true("bare subscription decodes with no deadLetterPolicy", true)
                Some(d: DeadLetterPolicy) => t.assert_true("bare subscription decodes with no deadLetterPolicy", false)

    # ── ReceivedMessage / pull response ───────────────────────────────────
    match core.json.parse("{\"ackId\":\"ack-123\",\"deliveryAttempt\":2,\"message\":{\"data\":\"aGVsbG8=\",\"messageId\":\"m1\"}}")
        Err(e: JsonError) => t.assert_true("parse received-message fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            ReceivedMessage: rm = subscription.decode_received_message(j)
            t.assert_eq_string("decode_received_message: ackId", rm.ack_id, "ack-123")
            t.assert_eq_int("decode_received_message: deliveryAttempt", rm.delivery_attempt, 2)
            t.assert_eq_string("decode_received_message: nested message.messageId", rm.message.message_id, "m1")

    match core.json.parse("{\"receivedMessages\":[{\"ackId\":\"a\",\"message\":{}},{\"ackId\":\"b\",\"message\":{}}]}")
        Err(e: JsonError) => t.assert_true("parse pull-response fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Array(ReceivedMessage): msgs = subscription.decode_pull_response(j)
            t.assert_eq_int("decode_pull_response returns 2 messages", msgs.len(), 2)
            t.assert_eq_string("decode_pull_response preserves order", msgs.get(1).ack_id, "b")

    # A subscription with genuinely nothing to deliver omits
    # 'receivedMessages' entirely — the empty case, not a decode error.
    match core.json.parse("{}")
        Err(e: JsonError) => t.assert_true("parse empty pull-response fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Array(ReceivedMessage): msgs = subscription.decode_pull_response(j)
            t.assert_eq_int("decode_pull_response with no 'receivedMessages' key returns an empty array, not an error", msgs.len(), 0)

    # ── Snapshot ───────────────────────────────────────────────────────────
    HashMap(String, String): snap_labels = topic.new_string_map()
    snap_labels.set("purpose", "backfill")
    String: snapshot_body = subscription.encode_create_snapshot_body("projects/p/subscriptions/s", snap_labels)
    match core.json.parse(snapshot_body)
        Err(e: JsonError) => t.assert_true("encode_create_snapshot_body produces valid JSON (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            match j.get("subscription")
                Some(v: JsonValue) =>
                    match v.as_string()
                        Some(s: String) => t.assert_eq_string("create-snapshot body: subscription", s, "projects/p/subscriptions/s")
                        None => t.assert_true("create-snapshot body: subscription is a string", false)
                None => t.assert_true("create-snapshot body has 'subscription'", false)

    match core.json.parse("{\"name\":\"projects/p/snapshots/snap1\",\"topic\":\"projects/p/topics/t\",\"expireTime\":\"2024-06-01T00:00:00Z\",\"labels\":{\"purpose\":\"backfill\"}}")
        Err(e: JsonError) => t.assert_true("parse snapshot fixture (" + e.message + ")", false)
        Ok(j: JsonValue) =>
            Snapshot: snap = subscription.decode_snapshot(j)
            HashMap(String, String): snap_decoded_labels = snap.labels
            t.assert_eq_string("decode_snapshot: name", snap.name, "projects/p/snapshots/snap1")
            t.assert_eq_string("decode_snapshot: topic", snap.topic, "projects/p/topics/t")
            t.assert_eq_string("decode_snapshot: expireTime", snap.expire_time, "2024-06-01T00:00:00Z")
            t.assert_eq_string("decode_snapshot: labels.purpose", get_or_empty(snap_decoded_labels, "purpose"), "backfill")

    t.print_summary("gcp.pubsub.subscription")
    return t.failed
