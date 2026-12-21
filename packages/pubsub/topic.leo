# gcp.pubsub.topic — Topic + PubsubMessage wire types and their JSON
# marshaling. Pure, no I/O — gcp.pubsub.pubsub owns the actual HTTP calls
# and response-status handling, the same "wire framing, no transport"
# split gcp.firestore.value/gcp.secretmanager.secret already establish.
#
# Every field/shape below was pulled directly from Google's own official
# Pub/Sub API Discovery document
# (https://pubsub.googleapis.com/$discovery/rest?version=v1), not
# assumed.
module gcp.pubsub.topic

import core.json
import core.datatype.HashMap
import crypto.hashing
import crypto.encoding

type TopicError(message: String)

# `labels`/`messageRetentionDuration` are the only Topic fields kept in
# v1 — `kmsKeyName`/`messageStoragePolicy`/`schemaSettings`/
# `ingestionDataSourceSettings`/`messageTransforms`/`tags`/`state`
# (read-only) are narrower/advanced surface, left off for the same
# reason gcp.firestore.value's own coverage stops where it does: not
# exercised by the emulator smoke test, added later if a real need
# shows up (see docs/gcp-pubsub-design.md's own scope section).
public type Topic(name: String, labels: HashMap(String, String), message_retention_duration: String)

# `data` is arbitrary binary data, base64 on the wire (a message is
# rarely plain UTF-8 text) — the same "explicit base64, never implicit"
# convention gcp.secretmanager.secret's own payload encoding already
# uses. `message_id`/`publish_time` are server-assigned, output-only —
# always "" on a message a caller BUILDS for publish(), only populated
# after decode from a pull response. `ordering_key` is "" for an
# unordered message (the common case); a subscription must have
# enable_message_ordering set for a non-empty key to actually change
# delivery order, otherwise Pub/Sub accepts but ignores it.
public type PubsubMessage(data: Array(Byte), attributes: HashMap(String, String), message_id: String, publish_time: String, ordering_key: String)

public sync fn new_string_map() -> HashMap(String, String)
    return HashMap(hasher: fn(k) => crypto.hashing.hash_str(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

# Builds an unordered message with no attributes — the common case.
# Use the Topic(...)/PubsubMessage(...) constructors directly for
# attributes/ordering_key.
public fn new_message(data: Array(Byte)) -> PubsubMessage
    return PubsubMessage(data: data, attributes: new_string_map(), message_id: "", publish_time: "", ordering_key: "")

fn read_string_field(j: JsonValue, key: String) -> String
    match j.get(key)
        None => return ""
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) => return s
                None => return ""

# `{"k1":"v1","k2":"v2"}` — no surrounding braces, same "caller wraps"
# convention gcp.firestore.value.encode_fields's own header comment
# documents.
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
    HashMap(String, String): m = new_string_map()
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

# ── Topic ────────────────────────────────────────────────────────────────

# Request body for topics.create/topics.patch — omits `name` (the URL
# path segment already carries it; Pub/Sub's own Topic.name is
# effectively read-only on write, always echoing the path).
public fn encode_topic_body(t: Topic) -> String
    String: out = "{\"labels\":{" + encode_string_map(t.labels) + "}"
    match t.message_retention_duration.len() > 0
        true =>
            out = out + ",\"messageRetentionDuration\":\"" + core.json.escape_string(t.message_retention_duration) + "\""
        false => ()
    return out + "}"

# Decodes a PubsubMessage as it appears NESTED inside a ReceivedMessage
# (`gcp.pubsub.subscription`'s own `decode_received_message` calls this)
# — never a top-level response shape on its own.
public fn decode_message(j: JsonValue) -> PubsubMessage
    Array(Byte): data = []
    match j.get("data")
        Some(v: JsonValue) =>
            match v.as_string()
                Some(s: String) =>
                    data = crypto.encoding.from_base64(s)
                None => ()
        None => ()
    HashMap(String, String): attrs = new_string_map()
    match j.get("attributes")
        Some(av: JsonValue) =>
            attrs = decode_string_map(av)
        None => ()
    String: message_id = read_string_field(j, "messageId")
    String: publish_time = read_string_field(j, "publishTime")
    String: ordering_key = read_string_field(j, "orderingKey")
    return PubsubMessage(data: data, attributes: attrs, message_id: message_id, publish_time: publish_time, ordering_key: ordering_key)

public fn decode_topic(j: JsonValue) -> Topic
    String: name = read_string_field(j, "name")
    HashMap(String, String): labels = new_string_map()
    match j.get("labels")
        Some(lv: JsonValue) =>
            labels = decode_string_map(lv)
        None => ()
    String: retention = read_string_field(j, "messageRetentionDuration")
    return Topic(name: name, labels: labels, message_retention_duration: retention)

# ── Publish ──────────────────────────────────────────────────────────────

fn encode_message(m: PubsubMessage) -> String
    Array(String): parts = []
    match m.data.len() > 0
        true => parts.append("\"data\":\"" + crypto.encoding.to_base64(m.data) + "\"")
        false => ()
    match m.attributes.len() > 0
        true => parts.append("\"attributes\":{" + encode_string_map(m.attributes) + "}")
        false => ()
    match m.ordering_key.len() > 0
        true => parts.append("\"orderingKey\":\"" + core.json.escape_string(m.ordering_key) + "\"")
        false => ()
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
    return "{" + out + "}"

public fn encode_publish_body(messages: Array(PubsubMessage)) -> String
    String: out = ""
    Int: i = 0
    Int: n = messages.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        out = out + encode_message(messages.get(i))
        i = i + 1
    return "{\"messages\":[" + out + "]}"

# `{"messageIds":["1234...", ...]}` — one ID per message, in the same
# order the request supplied them.
public fn decode_publish_response(j: JsonValue) -> Result(Array(String))
    match j.get("messageIds")
        None => return Err(TopicError(message: "publish response missing 'messageIds'"))
        Some(arr: JsonValue) =>
            Array(String): ids = []
            Int: i = 0
            Int: n = arr.len()
            loop
                match i >= n
                    true => break
                    false => ()
                match arr.at(i)
                    Some(v: JsonValue) =>
                        match v.as_string()
                            Some(s: String) => ids.append(s)
                            None => ()
                    None => ()
                i = i + 1
            return Ok(ids)
