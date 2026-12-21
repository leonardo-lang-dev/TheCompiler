# gcp.pubsub.subscription — Subscription/ReceivedMessage/Snapshot wire
# types and their JSON marshaling, on top of gcp.pubsub.topic's
# PubsubMessage. Pure, no I/O — gcp.pubsub.pubsub owns the actual HTTP
# calls and response-status handling, the same "wire framing, no
# transport" split every other package here already establishes.
#
# Every field/shape below was pulled directly from Google's own official
# Pub/Sub API Discovery document
# (https://pubsub.googleapis.com/$discovery/rest?version=v1), not
# assumed.
module gcp.pubsub.subscription

import core.json
import core.datatype.HashMap
import gcp.pubsub.topic as topic

type SubscriptionError(message: String)

# TTL only — `expirationPolicy.ttl` unset (empty string here) means
# Pub/Sub's own default (31 days of inactivity), not "never expires";
# `ttl: ""` on the WIRE (as opposed to the field simply absent) is what
# actually means never-expiring, a real but rarely-used distinction this
# type deliberately preserves rather than collapsing (see
# encode_subscription_body's own comment on expiration below).
public type ExpirationPolicy(ttl: String)
public type RetryPolicy(minimum_backoff: String, maximum_backoff: String)
public type DeadLetterPolicy(dead_letter_topic: String, max_delivery_attempts: Int)

# `pushConfig`/`bigqueryConfig`/`cloudStorageConfig`/`bigtableConfig`
# (export/push subscriptions), `kmsKeyName`, `schemaSettings`,
# `messageTransforms`, `tags`, `state`/`topicMessageRetentionDuration`
# (read-only), `detached`, `analyticsHubSubscriptionInfo` are out of v1
# scope — see docs/gcp-pubsub-design.md's own scope section for why.
# Every subscription here is pull-only.
public type Subscription(name: String, topic: String, ack_deadline_seconds: Int, retain_acked_messages: Bool, message_retention_duration: String, labels: HashMap(String, String), enable_message_ordering: Bool, filter: String, enable_exactly_once_delivery: Bool, expiration: Option(ExpirationPolicy), dead_letter: Option(DeadLetterPolicy), retry: Option(RetryPolicy))

# `delivery_attempt` is only meaningful when the subscription has a
# DeadLetterPolicy attached — 0 otherwise, not a sentinel for "unknown".
public type ReceivedMessage(ack_id: String, message: PubsubMessage, delivery_attempt: Int)

public type Snapshot(name: String, topic: String, expire_time: String, labels: HashMap(String, String))

# A pull-only subscription with every optional policy left at Pub/Sub's
# own server-side default (10s ack deadline, 7-day retention, no
# ordering, no filter, at-least-once delivery, 31-day expiration, no
# dead-letter, default retry backoff). `topic_name` is the FULL resource
# name (`projects/{project}/topics/{topic}`) — gcp.pubsub.pubsub's own
# create_subscription builds that from a bare topic ID, this constructor
# takes whatever the caller already has.
public fn new_subscription(topic_name: String) -> Subscription
    return Subscription(name: "", topic: topic_name, ack_deadline_seconds: 0, retain_acked_messages: false, message_retention_duration: "", labels: topic.new_string_map(), enable_message_ordering: false, filter: "", enable_exactly_once_delivery: false, expiration: None, dead_letter: None, retry: None)

fn read_string_field(j: JsonValue, key: String) -> String
    match j.get(key)
        None => return ""
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) => return s
                None => return ""

fn read_bool_field(j: JsonValue, key: String) -> Bool
    match j.get(key)
        None => return false
        Some(v: JsonValue) => return v.as_bool()

fn read_int_field(j: JsonValue, key: String) -> Int
    match j.get(key)
        None => return 0
        Some(v: JsonValue) => return v.as_number() as Int

# ── Subscription ─────────────────────────────────────────────────────────

# Request body for subscriptions.create/subscriptions.patch — omits
# `name` (the URL path segment carries it) and every read-only field
# (`state`, `topicMessageRetentionDuration`, `detached`,
# `analyticsHubSubscriptionInfo`).
public fn encode_subscription_body(s: Subscription) -> String
    Array(String): parts = []
    parts.append("\"topic\":\"" + core.json.escape_string(s.topic) + "\"")
    match s.ack_deadline_seconds > 0
        true => parts.append("\"ackDeadlineSeconds\":" + (s.ack_deadline_seconds as String))
        false => ()
    parts.append("\"retainAckedMessages\":" + (s.retain_acked_messages as String))
    match s.message_retention_duration.len() > 0
        true => parts.append("\"messageRetentionDuration\":\"" + core.json.escape_string(s.message_retention_duration) + "\"")
        false => ()
    parts.append("\"labels\":{" + encode_string_map(s.labels) + "}")
    parts.append("\"enableMessageOrdering\":" + (s.enable_message_ordering as String))
    match s.filter.len() > 0
        true => parts.append("\"filter\":\"" + core.json.escape_string(s.filter) + "\"")
        false => ()
    parts.append("\"enableExactlyOnceDelivery\":" + (s.enable_exactly_once_delivery as String))
    match s.expiration
        Some(e: ExpirationPolicy) => parts.append("\"expirationPolicy\":{\"ttl\":\"" + core.json.escape_string(e.ttl) + "\"}")
        None => ()
    match s.dead_letter
        Some(d: DeadLetterPolicy) => parts.append("\"deadLetterPolicy\":{\"deadLetterTopic\":\"" + core.json.escape_string(d.dead_letter_topic) + "\",\"maxDeliveryAttempts\":" + (d.max_delivery_attempts as String) + "}")
        None => ()
    match s.retry
        Some(r: RetryPolicy) => parts.append("\"retryPolicy\":{\"minimumBackoff\":\"" + core.json.escape_string(r.minimum_backoff) + "\",\"maximumBackoff\":\"" + core.json.escape_string(r.maximum_backoff) + "\"}")
        None => ()
    return "{" + join_comma(parts) + "}"

fn join_comma(parts: Array(String)) -> String
    String: out = ""
    Int: i = 0
    Int: n = parts.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        out = out + parts.get(i)
        i = i + 1
    return out

# Duplicated from gcp.pubsub.topic's own private encode_string_map/
# decode_string_map — same "each wire module owns its own small
# encode/decode helpers" precedent gcp.firestore.document's/
# gcp.secretmanager.secretmanager's percent-encoders already establish,
# not something worth a shared module for two ~15-line functions.
fn encode_string_map(m: HashMap(String, String)) -> String
    String: out = ""
    Array(String): ks = m.key_list()
    Int: i = 0
    Int: n = ks.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        String: k = ks.get(i)
        match m.get(k)
            Some(v: String) =>
                out = out + "\"" + core.json.escape_string(k) + "\":\"" + core.json.escape_string(v) + "\""
            None => ()
        i = i + 1
    return out

fn decode_string_map(j: JsonValue) -> HashMap(String, String)
    HashMap(String, String): m = topic.new_string_map()
    Array(String): ks = j.keys()
    Int: i = 0
    Int: n = ks.len()
    loop
        match i >= n
            true => break
            false => ()
        String: k = ks.get(i)
        match j.get(k)
            Some(vj: JsonValue) =>
                match vj.as_string()
                    Some(s: String) => m.set(k, s)
                    None => ()
            None => ()
        i = i + 1
    return m

public fn decode_subscription(j: JsonValue) -> Subscription
    String: name = read_string_field(j, "name")
    String: topic_name = read_string_field(j, "topic")
    Int: ack_deadline = read_int_field(j, "ackDeadlineSeconds")
    Bool: retain_acked = read_bool_field(j, "retainAckedMessages")
    String: retention = read_string_field(j, "messageRetentionDuration")
    HashMap(String, String): labels = topic.new_string_map()
    match j.get("labels")
        Some(lv: JsonValue) =>
            labels = decode_string_map(lv)
        None => ()
    Bool: ordering = read_bool_field(j, "enableMessageOrdering")
    String: filter = read_string_field(j, "filter")
    Bool: exactly_once = read_bool_field(j, "enableExactlyOnceDelivery")
    Option(ExpirationPolicy): expiration = None
    match j.get("expirationPolicy")
        Some(ev: JsonValue) =>
            expiration = Some(ExpirationPolicy(ttl: read_string_field(ev, "ttl")))
        None => ()
    Option(DeadLetterPolicy): dead_letter = None
    match j.get("deadLetterPolicy")
        Some(dv: JsonValue) =>
            dead_letter = Some(DeadLetterPolicy(dead_letter_topic: read_string_field(dv, "deadLetterTopic"), max_delivery_attempts: read_int_field(dv, "maxDeliveryAttempts")))
        None => ()
    Option(RetryPolicy): retry = None
    match j.get("retryPolicy")
        Some(rv: JsonValue) =>
            retry = Some(RetryPolicy(minimum_backoff: read_string_field(rv, "minimumBackoff"), maximum_backoff: read_string_field(rv, "maximumBackoff")))
        None => ()
    return Subscription(name: name, topic: topic_name, ack_deadline_seconds: ack_deadline, retain_acked_messages: retain_acked, message_retention_duration: retention, labels: labels, enable_message_ordering: ordering, filter: filter, enable_exactly_once_delivery: exactly_once, expiration: expiration, dead_letter: dead_letter, retry: retry)

# ── Pull / ReceivedMessage ───────────────────────────────────────────────

public fn decode_received_message(j: JsonValue) -> ReceivedMessage
    String: ack_id = read_string_field(j, "ackId")
    PubsubMessage: msg = topic.new_message([])
    match j.get("message")
        Some(mv: JsonValue) =>
            msg = topic.decode_message(mv)
        None => ()
    Int: attempt = read_int_field(j, "deliveryAttempt")
    return ReceivedMessage(ack_id: ack_id, message: msg, delivery_attempt: attempt)

# `receivedMessages` missing entirely means "no messages available right
# now" — Pub/Sub's own documented pull() behavior when the subscription
# genuinely has nothing to deliver, not a decode error (the same
# "missing key is the empty case" leniency gcp.firestore.value's own
# header comment documents elsewhere in this SDK).
public fn decode_pull_response(j: JsonValue) -> Array(ReceivedMessage)
    Array(ReceivedMessage): out = []
    match j.get("receivedMessages")
        None => return out
        Some(arr: JsonValue) =>
            Int: i = 0
            Int: n = arr.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match arr.at(i)
                    Some(rm: JsonValue) => out.append(decode_received_message(rm))
                    None => ()
                i = i + 1
            return out

# ── Snapshot ─────────────────────────────────────────────────────────────

# CreateSnapshotRequest body — `{"subscription":"projects/.../subscriptions/...","labels":{...}}`.
public fn encode_create_snapshot_body(subscription_full_name: String, labels: HashMap(String, String)) -> String
    return "{\"subscription\":\"" + core.json.escape_string(subscription_full_name) + "\",\"labels\":{" + encode_string_map(labels) + "}}"

public fn decode_snapshot(j: JsonValue) -> Snapshot
    String: name = read_string_field(j, "name")
    String: topic_name = read_string_field(j, "topic")
    String: expire_time = read_string_field(j, "expireTime")
    HashMap(String, String): labels = topic.new_string_map()
    match j.get("labels")
        Some(lv: JsonValue) =>
            labels = decode_string_map(lv)
        None => ()
    return Snapshot(name: name, topic: topic_name, expire_time: expire_time, labels: labels)
