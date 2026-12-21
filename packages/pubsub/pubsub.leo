# gcp.pubsub.pubsub — the actual REST client: topic/subscription/
# snapshot CRUD + list, publish, pull (synchronous REST `:pull`, NOT
# `StreamingPull` — see docs/gcp-pubsub-design.md's own "Real-time
# StreamingPull" section for why), acknowledge, modify-ack-deadline,
# seek, on top of gcp.pubsub.topic/gcp.pubsub.subscription's wire
# marshaling and gcp.auth's bearer token, via net.http. Every
# request/response shape was pulled directly from Google's own official
# API Discovery document
# (https://pubsub.googleapis.com/$discovery/rest?version=v1), not
# assumed — the same "verify, don't guess" habit every other GCP
# package here already follows.
#
# v1 scope (see README.md for the full list): topic/subscription/
# snapshot CRUD + list, publish, pull-only subscriptions (no
# PushConfig), acknowledge/modify-ack-deadline/seek. No transactions
# (Pub/Sub has none), no StreamingPull, no schema resource, no export
# subscriptions (BigQuery/GCS/Bigtable), no IAM policy methods.
module gcp.pubsub.pubsub

import net.http
import core.json
import core.bytes
import core.strings
import gcp.pubsub.topic as topic
import gcp.pubsub.subscription as subscription
import gcp.auth as auth

public type PubsubClient(project_id: String, creds: Credentials, api_base: String)
type PubsubError(message: String, status: Int)
type TopicListResult(topics: Array(Topic), next_page_token: String)
type SubscriptionListResult(subscriptions: Array(Subscription), next_page_token: String)
type SnapshotListResult(snapshots: Array(Snapshot), next_page_token: String)

# Real Pub/Sub's own fixed REST host — same "explicit, never hardcoded
# past this one named constant" shape as
# gcp.firestore.firestore.PRODUCTION_API_BASE/gcp.secretmanager.
# secretmanager.PRODUCTION_API_BASE. Pass a different `api_base` (e.g.
# "http://localhost:8085/v1", see README.md's Testing section) for the
# local Pub/Sub emulator.
public const String: PRODUCTION_API_BASE = "https://pubsub.googleapis.com/v1"

public fn new_client(project_id: String, creds: Credentials, api_base: String) -> PubsubClient
    return PubsubClient(project_id, creds, api_base)

fn topics_url(c: PubsubClient, trailing_path: String) -> String
    return c.api_base + "/projects/" + c.project_id + "/topics" + trailing_path

fn subscriptions_url(c: PubsubClient, trailing_path: String) -> String
    return c.api_base + "/projects/" + c.project_id + "/subscriptions" + trailing_path

fn snapshots_url(c: PubsubClient, trailing_path: String) -> String
    return c.api_base + "/projects/" + c.project_id + "/snapshots" + trailing_path

# Full resource names — required inside request BODIES (Subscription.
# topic, DeadLetterPolicy.deadLetterTopic, CreateSnapshotRequest.
# subscription, SeekRequest.snapshot), as opposed to the bare ID a URL
# PATH segment takes.
public fn topic_full_name(project_id: String, topic_id: String) -> String
    return "projects/" + project_id + "/topics/" + topic_id

public fn subscription_full_name(project_id: String, subscription_id: String) -> String
    return "projects/" + project_id + "/subscriptions/" + subscription_id

public fn snapshot_full_name(project_id: String, snapshot_id: String) -> String
    return "projects/" + project_id + "/snapshots/" + snapshot_id

fn auth_header(c: PubsubClient) -> Result(String)
    String: tok = c.creds.access_token() bail fn(e: AuthError) => PubsubError(message: "auth: " + e.message, status: 0)
    return Ok("Authorization: Bearer " + tok + "\r\n")

fn is_success(status: Int) -> Bool
    return status >= 200 and status < 300

# ── RFC 3986 percent-encoding for a single path/query SEGMENT — same
# primitive gcp.firestore.document.percent_encode_segment/gcp.
# secretmanager.secretmanager.percent_encode_segment already are,
# duplicated rather than shared (see either's own header comment for
# why — this precedent stands independent of the gcp.auth extraction,
# which was specific to 3 copies of genuinely identical JWT logic, not a
# general reversal). Topic/subscription/snapshot IDs are restricted by
# Pub/Sub itself to a safe character set, but a pageToken is opaque
# server-issued data. ─────────────────────────────────────────────────
fn percent_encode_segment(s: String) -> String
    String: out = ""
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = s.byte_at(i)
        match is_unreserved(b)
            true =>
                out = out + core.strings.char_at(s, i)
            false =>
                out = out + "%" + hex_upper_digit((b >> 4) & 15) + hex_upper_digit(b & 15)
        i = i + 1
    return out

fn is_unreserved(b: Int) -> Bool
    return (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 45 or b == 95 or b == 46 or b == 126

sync fn hex_upper_digit(nibble: Int) -> String
    Int: v = when
        nibble < 10 => 48 + nibble
        _ => 55 + nibble
    Byte: vb = v as Byte
    return vb as String

fn encode_string_array(arr: Array(String)) -> String
    String: out = ""
    Int: i = 0
    Int: n = arr.len()
    loop
        match i >= n
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        out = out + "\"" + core.json.escape_string(arr.get(i)) + "\""
        i = i + 1
    return "[" + out + "]"

# Pub/Sub's own error body shape is identical to Firestore's/Secret
# Manager's: {"error":{"code":N,"message":"...","status":"..."}}. Falls
# back to a bare "HTTP <status>" message if the body isn't that shape.
fn error_from_response(resp: HttpResponse) -> PubsubError
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return PubsubError(message: "HTTP " + (resp.status as String), status: resp.status)
        Ok(j: JsonValue) =>
            match j.get("error")
                None => return PubsubError(message: "HTTP " + (resp.status as String), status: resp.status)
                Some(errv: JsonValue) =>
                    String: msg = "HTTP " + (resp.status as String)
                    match errv.get("message")
                        None => ()
                        Some(mv: JsonValue) =>
                            match mv.as_string()
                                Some(s: String) =>
                                    msg = s
                                None => ()
                    return PubsubError(message: msg, status: resp.status)

fn parse_body(resp: HttpResponse) -> Result(JsonValue)
    match core.json.parse(core.bytes.to_string(resp.body))
        Err(e: JsonError) => return Err(PubsubError(message: "malformed response JSON: " + e.message, status: resp.status))
        Ok(j: JsonValue) => return Ok(j)

# ── Topics ───────────────────────────────────────────────────────────────

public fn create_topic(c: PubsubClient, topic_id: String) -> Result(Topic)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = topics_url(c, "/" + percent_encode_segment(topic_id))
    Array(Byte): body = core.bytes.from_string(topic.encode_topic_body(Topic(name: "", labels: topic.new_string_map(), message_retention_duration: "")))
    match net.http.request("PUT", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(topic.decode_topic(j))

public fn get_topic(c: PubsubClient, topic_id: String) -> Result(Topic)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = topics_url(c, "/" + percent_encode_segment(topic_id))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(topic.decode_topic(j))

public fn delete_topic(c: PubsubClient, topic_id: String) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = topics_url(c, "/" + percent_encode_segment(topic_id))
    Array(Byte): empty = []
    match net.http.request("DELETE", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

fn pagination_query(page_size: Int, page_token: String) -> String
    Array(String): qparts = []
    match page_size > 0
        true => qparts.append("pageSize=" + (page_size as String))
        false => ()
    match page_token.len() > 0
        true => qparts.append("pageToken=" + percent_encode_segment(page_token))
        false => ()
    match qparts.len() > 0
        true => return "?" + core.strings.join(qparts, "&")
        false => return ""

public fn list_topics(c: PubsubClient, page_size: Int, page_token: String) -> Result(TopicListResult)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = topics_url(c, pagination_query(page_size, page_token))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    Array(Topic): topics = []
                    match j.get("topics")
                        None => ()
                        Some(arr: JsonValue) =>
                            Int: i = 0
                            Int: n = arr.len()
                            loop
                                match i >= n
                                    true => break
                                    false => ()
                                match arr.at(i)
                                    Some(tv: JsonValue) => topics.append(topic.decode_topic(tv))
                                    None => ()
                                i = i + 1
                    String: next_token = ""
                    match j.get("nextPageToken")
                        None => ()
                        Some(v: JsonValue) =>
                            match v.as_string()
                                Some(s: String) =>
                                    next_token = s
                                None => ()
                    return Ok(TopicListResult(topics: topics, next_page_token: next_token))

public fn publish(c: PubsubClient, topic_id: String, messages: Array(PubsubMessage)) -> Result(Array(String))
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = topics_url(c, "/" + percent_encode_segment(topic_id) + ":publish")
    Array(Byte): body = core.bytes.from_string(topic.encode_publish_body(messages))
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    match topic.decode_publish_response(j)
                        Err(e: TopicError) => return Err(PubsubError(message: e.message, status: resp.status))
                        Ok(ids: Array(String)) => return Ok(ids)

# ── Subscriptions (pull-only in v1 — no PushConfig) ────────────────────────

# `sub` is a Subscription value built via subscription.new_subscription
# (or hand-constructed) — its own `name`/`topic` fields don't need to be
# pre-populated with full resource names by the caller for `topic`
# specifically, since encode_subscription_body sends whatever `sub.topic`
# already holds verbatim; pass `pubsub.topic_full_name(c.project_id,
# topic_id)` there. `name` is always ignored (the URL path segment
# carries it).
public fn create_subscription(c: PubsubClient, subscription_id: String, sub: Subscription) -> Result(Subscription)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id))
    Array(Byte): body = core.bytes.from_string(subscription.encode_subscription_body(sub))
    match net.http.request("PUT", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(subscription.decode_subscription(j))

public fn get_subscription(c: PubsubClient, subscription_id: String) -> Result(Subscription)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(subscription.decode_subscription(j))

public fn delete_subscription(c: PubsubClient, subscription_id: String) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id))
    Array(Byte): empty = []
    match net.http.request("DELETE", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

public fn list_subscriptions(c: PubsubClient, page_size: Int, page_token: String) -> Result(SubscriptionListResult)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, pagination_query(page_size, page_token))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    Array(Subscription): subs = []
                    match j.get("subscriptions")
                        None => ()
                        Some(arr: JsonValue) =>
                            Int: i = 0
                            Int: n = arr.len()
                            loop
                                match i >= n
                                    true => break
                                    false => ()
                                match arr.at(i)
                                    Some(sv: JsonValue) => subs.append(subscription.decode_subscription(sv))
                                    None => ()
                                i = i + 1
                    String: next_token = ""
                    match j.get("nextPageToken")
                        None => ()
                        Some(v: JsonValue) =>
                            match v.as_string()
                                Some(s: String) =>
                                    next_token = s
                                None => ()
                    return Ok(SubscriptionListResult(subscriptions: subs, next_page_token: next_token))


# `returnImmediately: true` — deprecated in Google's own docs (real
# Pub/Sub still honors it, but recommends against it in favor of the
# gRPC `StreamingPull` API for long-poll-style delivery). This SDK has
# no `StreamingPull` (see docs/gcp-pubsub-design.md's own "Real-time
# StreamingPull" section for why) — `pull()` is the ONLY receive path
# there is, so it MUST be a bounded, ordinary request/response call, not
# an open-ended long poll. Confirmed the hard way: omitting this field
# entirely (matching the "modern," non-deprecated shape) made a
# `pull()` against an empty subscription block INDEFINITELY on the
# local Pub/Sub emulator — no timeout, no eventual empty response, a
# genuine hang, root-caused via `/proc/<pid>/task/*/syscall` showing a
# worker thread parked in `recvfrom` on the open connection to the
# emulator for minutes with zero bytes ever arriving. Real production
# Pub/Sub client libraries never hit this because they use
# `StreamingPull`, not this REST fallback — this SDK does not have that
# option, so the deprecated flag stays.
public fn pull(c: PubsubClient, subscription_id: String, max_messages: Int) -> Result(Array(ReceivedMessage))
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id) + ":pull")
    Array(Byte): body = core.bytes.from_string("{\"maxMessages\":" + (max_messages as String) + ",\"returnImmediately\":true}")
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(subscription.decode_pull_response(j))

fn ack_verb(c: PubsubClient, subscription_id: String, verb: String, ack_ids: Array(String)) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id) + ":" + verb)
    Array(Byte): body = core.bytes.from_string("{\"ackIds\":" + encode_string_array(ack_ids) + "}")
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

public fn acknowledge(c: PubsubClient, subscription_id: String, ack_ids: Array(String)) -> Result(Bool)
    return ack_verb(c, subscription_id, "acknowledge", ack_ids)

public fn modify_ack_deadline(c: PubsubClient, subscription_id: String, ack_ids: Array(String), ack_deadline_seconds: Int) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id) + ":modifyAckDeadline")
    Array(Byte): body = core.bytes.from_string("{\"ackIds\":" + encode_string_array(ack_ids) + ",\"ackDeadlineSeconds\":" + (ack_deadline_seconds as String) + "}")
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

fn seek(c: PubsubClient, subscription_id: String, body_json: String) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = subscriptions_url(c, "/" + percent_encode_segment(subscription_id) + ":seek")
    Array(Byte): body = core.bytes.from_string(body_json)
    match net.http.request("POST", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

# `time`: RFC 3339 UTC timestamp string (Pub/Sub's own SeekRequest.time
# shape). Rewinds the subscription to redeliver everything published at
# or after this time, still within the topic/subscription's own message
# retention window.
public fn seek_to_time(c: PubsubClient, subscription_id: String, time: String) -> Result(Bool)
    return seek(c, subscription_id, "{\"time\":\"" + core.json.escape_string(time) + "\"}")

# `snapshot_full_name`: pass `pubsub.snapshot_full_name(c.project_id,
# snapshot_id)`.
public fn seek_to_snapshot(c: PubsubClient, subscription_id: String, snapshot_full_name_arg: String) -> Result(Bool)
    return seek(c, subscription_id, "{\"snapshot\":\"" + core.json.escape_string(snapshot_full_name_arg) + "\"}")

# ── Snapshots ────────────────────────────────────────────────────────────

public fn create_snapshot(c: PubsubClient, snapshot_id: String, subscription_id: String) -> Result(Snapshot)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = snapshots_url(c, "/" + percent_encode_segment(snapshot_id))
    Array(Byte): body = core.bytes.from_string(subscription.encode_create_snapshot_body(subscription_full_name(c.project_id, subscription_id), topic.new_string_map()))
    match net.http.request("PUT", url, hdr, body)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(subscription.decode_snapshot(j))

public fn get_snapshot(c: PubsubClient, snapshot_id: String) -> Result(Snapshot)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = snapshots_url(c, "/" + percent_encode_segment(snapshot_id))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    return Ok(subscription.decode_snapshot(j))

public fn delete_snapshot(c: PubsubClient, snapshot_id: String) -> Result(Bool)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = snapshots_url(c, "/" + percent_encode_segment(snapshot_id))
    Array(Byte): empty = []
    match net.http.request("DELETE", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                true => return Ok(true)
                false => return Err(error_from_response(resp))

public fn list_snapshots(c: PubsubClient, page_size: Int, page_token: String) -> Result(SnapshotListResult)
    String: hdr = auth_header(c) bail fn(e: PubsubError) => e
    String: url = snapshots_url(c, pagination_query(page_size, page_token))
    Array(Byte): empty = []
    match net.http.request("GET", url, hdr, empty)
        Err(e: HttpError) => return Err(PubsubError(message: "HTTP transport error: " + e.message, status: 0))
        Ok(resp: HttpResponse) =>
            match is_success(resp.status)
                false => return Err(error_from_response(resp))
                true =>
                    JsonValue: j = parse_body(resp) bail fn(e: PubsubError) => e
                    Array(Snapshot): snaps = []
                    match j.get("snapshots")
                        None => ()
                        Some(arr: JsonValue) =>
                            Int: i = 0
                            Int: n = arr.len()
                            loop
                                match i >= n
                                    true => break
                                    false => ()
                                match arr.at(i)
                                    Some(sv: JsonValue) => snaps.append(subscription.decode_snapshot(sv))
                                    None => ()
                                i = i + 1
                    String: next_token = ""
                    match j.get("nextPageToken")
                        None => ()
                        Some(v: JsonValue) =>
                            match v.as_string()
                                Some(s: String) =>
                                    next_token = s
                                None => ()
                    return Ok(SnapshotListResult(snapshots: snaps, next_page_token: next_token))
