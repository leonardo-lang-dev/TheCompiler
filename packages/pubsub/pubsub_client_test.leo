# packages/pubsub/pubsub_client_test.leo — gcp.pubsub.pubsub real
# end-to-end integration test, run against the official local Pub/Sub
# emulator (`gcloud beta emulators pubsub start`, see
# runtime/demo_pubsub_smoke.sh), never mocked and never real GCP
# credentials. Mirrors packages/firestore/firestore_client_test.leo's own
# "real local server, real wire round trip" discipline: the emulator
# speaks the identical REST API on localhost and does not validate the
# bearer token's contents, but a request still has to be genuinely
# well-formed for it to accept one — this is not a stub.
module tests.pubsub_client_test

import core.testing
import core.strings
import core.bytes
import core.datatype.HashMap
import os.time
import gcp.auth as auth
import gcp.pubsub.topic as topic
import gcp.pubsub.subscription as subscription
import gcp.pubsub.pubsub as pubsub

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Credentials: creds = auth.static_token("owner")
    String: project_id = "leo-pubsub-test"
    PubsubClient: c = pubsub.new_client(project_id, creds, "http://127.0.0.1:8085/v1")
    String: topic_id = "leo_client_test_topic"
    String: sub_id = "leo_client_test_sub"
    String: snap_id = "leo_client_test_snap"

    # ── create_topic / get_topic ─────────────────────────────────────────
    match pubsub.create_topic(c, topic_id)
        Err(e: PubsubError) => t.assert_true("create_topic succeeds (" + e.message + ")", false)
        Ok(tp: Topic) => t.assert_true("create_topic returns a non-empty name", tp.name.len() > 0)

    match pubsub.get_topic(c, topic_id)
        Err(e: PubsubError) => t.assert_true("get_topic succeeds (" + e.message + ")", false)
        Ok(tp: Topic) => t.assert_eq_string("get_topic returns the expected resource name", tp.name, pubsub.topic_full_name(project_id, topic_id))

    # ── create_subscription (pull-only) / get_subscription — BEFORE the
    # first publish below: a subscription only receives messages
    # published after it exists, exactly like real Pub/Sub (and its own
    # emulator) — creating it first is not incidental ordering, it's a
    # correctness requirement for the pull assertions further down. ────
    Subscription: sub_req = Subscription(name: "", topic: pubsub.topic_full_name(project_id, topic_id), ack_deadline_seconds: 20, retain_acked_messages: false, message_retention_duration: "", labels: topic.new_string_map(), enable_message_ordering: false, filter: "", enable_exactly_once_delivery: false, expiration: None, dead_letter: None, retry: None)
    match pubsub.create_subscription(c, sub_id, sub_req)
        Err(e: PubsubError) => t.assert_true("create_subscription succeeds (" + e.message + ")", false)
        Ok(s: Subscription) => t.assert_eq_string("create_subscription returns the expected topic", s.topic, pubsub.topic_full_name(project_id, topic_id))

    match pubsub.get_subscription(c, sub_id)
        Err(e: PubsubError) => t.assert_true("get_subscription succeeds (" + e.message + ")", false)
        Ok(s: Subscription) => t.assert_eq_int("get_subscription returns the ackDeadlineSeconds we set", s.ack_deadline_seconds, 20)

    # ── publish: one message with data+attributes, one attribute-only ────
    HashMap(String, String): attrs = topic.new_string_map()
    attrs.set("kind", "greeting")
    PubsubMessage: msg1 = PubsubMessage(data: core.bytes.from_string("hello pubsub"), attributes: attrs, message_id: "", publish_time: "", ordering_key: "")
    Array(Byte): empty_data = []
    HashMap(String, String): attrs2 = topic.new_string_map()
    attrs2.set("kind", "empty")
    PubsubMessage: msg2 = PubsubMessage(data: empty_data, attributes: attrs2, message_id: "", publish_time: "", ordering_key: "")
    Array(PubsubMessage): batch1 = [msg1, msg2]
    match pubsub.publish(c, topic_id, batch1)
        Err(e: PubsubError) => t.assert_true("publish succeeds (" + e.message + ")", false)
        Ok(ids: Array(String)) => t.assert_eq_int("publish returns one messageId per message", ids.len(), 2)

    # ── pull: retry a few times — the emulator delivers asynchronously,
    # so an immediate single pull can legitimately race the publish above
    # and come back empty; this is a real timing property of Pub/Sub
    # itself, not something to paper over with a longer single wait. ─────
    Array(ReceivedMessage): received = []
    Int: attempt = 0
    loop
        match attempt >= 10 or received.len() >= 2
            true => break
            false => ()
        match pubsub.pull(c, sub_id, 10)
            Err(e: PubsubError) => t.assert_true("pull succeeds (" + e.message + ")", false)
            Ok(batch: Array(ReceivedMessage)) =>
                Int: i = 0
                Int: n = batch.len()
                loop
                    match i >= n
                        true => break
                        false => ()
                    received.append(batch.get(i))
                    i = i + 1
        match received.len() >= 2
            true => ()
            false => os.time.sleep_millis(500)
        attempt = attempt + 1
    t.assert_eq_int("pull (with retry) eventually sees both published messages", received.len(), 2)

    # ── acknowledge the first batch ───────────────────────────────────────
    Array(String): ack_ids = []
    Int: ri = 0
    Int: rn = received.len()
    loop
        match ri >= rn
            true => break
            false => ()
        ReceivedMessage: rm = received.get(ri)
        ack_ids.append(rm.ack_id)
        ri = ri + 1
    match ack_ids.len() > 0
        true =>
            match pubsub.acknowledge(c, sub_id, ack_ids)
                Err(e: PubsubError) => t.assert_true("acknowledge succeeds (" + e.message + ")", false)
                Ok(ok: Bool) => t.assert_true("acknowledge succeeds", ok)
        false => t.assert_true("acknowledge succeeds (no messages were pulled to ack)", false)

    # ── publish + pull again, this time modify-ack-deadline instead of ack ─
    PubsubMessage: msg3 = topic.new_message(core.bytes.from_string("third message"))
    Array(PubsubMessage): batch2 = [msg3]
    match pubsub.publish(c, topic_id, batch2)
        Err(e: PubsubError) => t.assert_true("second publish succeeds (" + e.message + ")", false)
        Ok(ids: Array(String)) => t.assert_eq_int("second publish returns one messageId", ids.len(), 1)

    Array(ReceivedMessage): received2 = []
    Int: attempt2 = 0
    loop
        match attempt2 >= 10 or received2.len() >= 1
            true => break
            false => ()
        match pubsub.pull(c, sub_id, 10)
            Err(e: PubsubError) => ()
            Ok(batch: Array(ReceivedMessage)) =>
                Int: j = 0
                Int: n2 = batch.len()
                loop
                    match j >= n2
                        true => break
                        false => ()
                    received2.append(batch.get(j))
                    j = j + 1
        match received2.len() >= 1
            true => ()
            false => os.time.sleep_millis(500)
        attempt2 = attempt2 + 1
    match received2.len() > 0
        true =>
            ReceivedMessage: rm2 = received2.get(0)
            Array(String): mod_ids = [rm2.ack_id]
            match pubsub.modify_ack_deadline(c, sub_id, mod_ids, 60)
                Err(e: PubsubError) => t.assert_true("modify_ack_deadline succeeds (" + e.message + ")", false)
                Ok(ok: Bool) => t.assert_true("modify_ack_deadline succeeds", ok)
            # Acknowledge it too, so it doesn't linger and get redelivered
            # during the seek step below.
            match pubsub.acknowledge(c, sub_id, mod_ids)
                Err(e: PubsubError) => ()
                Ok(ok: Bool) => ()
        false => t.assert_true("second pull sees the third message", false)

    # ── snapshot create / seek / delete ───────────────────────────────────
    match pubsub.create_snapshot(c, snap_id, sub_id)
        Err(e: PubsubError) => t.assert_true("create_snapshot succeeds (" + e.message + ")", false)
        Ok(snap: Snapshot) => t.assert_true("create_snapshot returns a non-empty name", snap.name.len() > 0)

    match pubsub.get_snapshot(c, snap_id)
        Err(e: PubsubError) => t.assert_true("get_snapshot succeeds (" + e.message + ")", false)
        Ok(snap: Snapshot) => t.assert_eq_string("get_snapshot returns the expected topic", snap.topic, pubsub.topic_full_name(project_id, topic_id))

    match pubsub.seek_to_snapshot(c, sub_id, pubsub.snapshot_full_name(project_id, snap_id))
        Err(e: PubsubError) => t.assert_true("seek_to_snapshot succeeds (" + e.message + ")", false)
        Ok(ok: Bool) => t.assert_true("seek_to_snapshot succeeds", ok)

    # ── list_topics / list_subscriptions / list_snapshots see our resources ─
    match pubsub.list_topics(c, 100, "")
        Err(e: PubsubError) => t.assert_true("list_topics succeeds (" + e.message + ")", false)
        Ok(r: TopicListResult) => t.assert_true("list_topics sees at least our topic", r.topics.len() >= 1)

    match pubsub.list_subscriptions(c, 100, "")
        Err(e: PubsubError) => t.assert_true("list_subscriptions succeeds (" + e.message + ")", false)
        Ok(r: SubscriptionListResult) => t.assert_true("list_subscriptions sees at least our subscription", r.subscriptions.len() >= 1)

    match pubsub.list_snapshots(c, 100, "")
        Err(e: PubsubError) => t.assert_true("list_snapshots succeeds (" + e.message + ")", false)
        Ok(r: SnapshotListResult) => t.assert_true("list_snapshots sees at least our snapshot", r.snapshots.len() >= 1)

    # ── teardown: delete snapshot, subscription, topic ────────────────────
    match pubsub.delete_snapshot(c, snap_id)
        Err(e: PubsubError) => t.assert_true("delete_snapshot succeeds (" + e.message + ")", false)
        Ok(ok: Bool) => t.assert_true("delete_snapshot succeeds", ok)

    match pubsub.delete_subscription(c, sub_id)
        Err(e: PubsubError) => t.assert_true("delete_subscription succeeds (" + e.message + ")", false)
        Ok(ok: Bool) => t.assert_true("delete_subscription succeeds", ok)

    match pubsub.delete_topic(c, topic_id)
        Err(e: PubsubError) => t.assert_true("delete_topic succeeds (" + e.message + ")", false)
        Ok(ok: Bool) => t.assert_true("delete_topic succeeds", ok)

    # ── genuine 404 NotFound path: the topic no longer exists ─────────────
    match pubsub.get_topic(c, topic_id)
        Ok(tp: Topic) => t.assert_true("get_topic on a deleted topic returns an error", false)
        Err(e: PubsubError) => t.assert_eq_int("get_topic on a deleted topic returns HTTP 404", e.status, 404)

    t.print_summary("gcp.pubsub.pubsub (real Pub/Sub emulator integration)")
    return t.failed
