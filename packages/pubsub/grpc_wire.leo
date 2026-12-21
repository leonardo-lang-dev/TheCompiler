# gcp.pubsub.grpc_wire — the hand-coded StreamingPullRequest/
# StreamingPullResponse/ReceivedMessage/PubsubMessage Protobuf message
# schemas, on top of core.protobuf's wire codec and net.grpc_wire's
# generic gRPC message framing (GrpcWireError/DecodedGrpcFrame/
# encode_grpc_message/decode_grpc_frame — moved there once a second,
# unrelated consumer needed the framing without any of Pub/Sub's own
# message types; see docs/grpc-callable-design.md). Pure, no I/O — the
# actual HTTP/2 connection lives in a later phase
# (docs/gcp-pubsub-design.md's own "StreamingPull" section tracks the
# staged plan).
#
# `ReceivedMessage`/`PubsubMessage` are the SAME types
# gcp.pubsub.subscription/gcp.pubsub.topic already declare for the REST
# pull() client — deliberately reused, not redeclared: a received
# message is the same shape regardless of which transport delivered it,
# and callers should be able to treat gcp.pubsub.streaming's eventual
# Stream(ReceivedMessage) results identically to pull()'s own
# Array(ReceivedMessage). Only the WIRE representation differs (JSON
# for REST, Protobuf here), which is exactly what this module's own
# encode/decode functions bridge.
#
# Every field number below was verified against the real
# `google/pubsub/v1/pubsub.proto` source, fetched and read directly —
# not a summarized/lossy pass (which, on the very first attempt, got
# field 6 of StreamingPullRequest wrong: "client_settings" instead of
# the real "client_id" — caught only by re-reading the raw text
# character for character, see docs/gcp-pubsub-design.md).
module gcp.pubsub.grpc_wire

import core.protobuf
import core.binary
import core.bytes
import core.datetime
import core.datatype.HashMap
import net.grpc_wire
import gcp.pubsub.topic as topic
import gcp.pubsub.subscription as subscription

# ── StreamingPullRequest ─────────────────────────────────────────────────
#
# subscription=1(string), ack_ids=2(repeated string),
# modify_deadline_seconds=3(repeated int32), modify_deadline_ack_ids=4
# (repeated string), stream_ack_deadline_seconds=5(int32, required on the
# FIRST request), client_id=6(string), max_outstanding_messages=7(int64),
# max_outstanding_bytes=8(int64). `protocol_version`=10 and the field-6
# gap at 9 exist in the real message but are never populated by this
# client (v1 scope).
#
# Repeated scalar fields (ack_ids, modify_deadline_seconds,
# modify_deadline_ack_ids) are encoded UNPACKED — one tag+value per
# occurrence, rather than proto3's packed-by-default form for repeated
# numeric fields. Deliberate, not an oversight: the protobuf wire format
# spec requires every compliant parser to accept EITHER representation
# for a repeated scalar field, so this is always wire-correct, and these
# fields are typically empty or hold only a handful of entries in
# practice — the extra few bytes of unpacked overhead isn't worth the
# added complexity of computing a packed sub-message's length upfront.
public type StreamingPullRequest(subscription: String, ack_ids: Array(String), modify_deadline_seconds: Array(Int), modify_deadline_ack_ids: Array(String), stream_ack_deadline_seconds: Int, client_id: String, max_outstanding_messages: Int, max_outstanding_bytes: Int)

# The first request on a stream: sets `subscription`/
# `stream_ack_deadline_seconds` (both required exactly once, per the
# real API's own documented contract — sending them again on a later
# request is a protocol error the SERVER rejects, not something this
# constructor needs to guard against itself).
public fn new_initial_request(subscription_full_name: String, stream_ack_deadline_seconds: Int) -> StreamingPullRequest
    Array(String): empty_strs = []
    Array(Int): empty_ints = []
    return StreamingPullRequest(subscription: subscription_full_name, ack_ids: empty_strs, modify_deadline_seconds: empty_ints, modify_deadline_ack_ids: empty_strs, stream_ack_deadline_seconds: stream_ack_deadline_seconds, client_id: "", max_outstanding_messages: 0, max_outstanding_bytes: 0)

# A follow-up request carrying only acknowledgments — `subscription`/
# `stream_ack_deadline_seconds` stay unset (0/"").
public fn new_ack_request(ack_ids: Array(String)) -> StreamingPullRequest
    Array(String): empty_strs = []
    Array(Int): empty_ints = []
    return StreamingPullRequest(subscription: "", ack_ids: ack_ids, modify_deadline_seconds: empty_ints, modify_deadline_ack_ids: empty_strs, stream_ack_deadline_seconds: 0, client_id: "", max_outstanding_messages: 0, max_outstanding_bytes: 0)

# A follow-up request modifying the ack deadline for a batch of IDs, all
# to the SAME new deadline (the common case) — `ack_ids`/
# `modify_deadline_ack_ids` are parallel arrays in the real message
# (allowing a different deadline per ID in one request), collapsed to
# one shared `seconds` value here for the same reason gcp.pubsub.pubsub's
# own REST `modify_ack_deadline` takes one seconds value for a whole
# batch.
public fn new_modify_deadline_request(ack_ids: Array(String), seconds: Int) -> StreamingPullRequest
    Array(Int): seconds_per_id = []
    Int: i = 0
    Int: n = ack_ids.len()
    loop
        match i >= n
            true => break
            false => ()
        seconds_per_id.append(seconds)
        i = i + 1
    Array(String): empty_strs = []
    Array(Int): empty_ints = []
    return StreamingPullRequest(subscription: "", ack_ids: empty_strs, modify_deadline_seconds: seconds_per_id, modify_deadline_ack_ids: ack_ids, stream_ack_deadline_seconds: 0, client_id: "", max_outstanding_messages: 0, max_outstanding_bytes: 0)

public fn encode_streaming_pull_request(req: StreamingPullRequest) -> Array(Byte)
    Array(Byte): out = []
    match req.subscription.len() > 0
        true =>
            out = out.concat(core.protobuf.encode_string_field(1, req.subscription))
        false => ()
    out = out.concat(encode_repeated_string(2, req.ack_ids))
    out = out.concat(encode_repeated_varint(3, req.modify_deadline_seconds))
    out = out.concat(encode_repeated_string(4, req.modify_deadline_ack_ids))
    match req.stream_ack_deadline_seconds > 0
        true =>
            out = out.concat(core.protobuf.encode_varint_field(5, req.stream_ack_deadline_seconds))
        false => ()
    match req.client_id.len() > 0
        true =>
            out = out.concat(core.protobuf.encode_string_field(6, req.client_id))
        false => ()
    match req.max_outstanding_messages > 0
        true =>
            out = out.concat(core.protobuf.encode_varint_field(7, req.max_outstanding_messages))
        false => ()
    match req.max_outstanding_bytes > 0
        true =>
            out = out.concat(core.protobuf.encode_varint_field(8, req.max_outstanding_bytes))
        false => ()
    return out

fn encode_repeated_string(field_number: Int, values: Array(String)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = values.len()
    loop
        match i >= n
            true => break
            false => ()
        out = out.concat(core.protobuf.encode_string_field(field_number, values.get(i)))
        i = i + 1
    return out

fn encode_repeated_varint(field_number: Int, values: Array(Int)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = values.len()
    loop
        match i >= n
            true => break
            false => ()
        out = out.concat(core.protobuf.encode_varint_field(field_number, values.get(i)))
        i = i + 1
    return out

# ── StreamingPullResponse / ReceivedMessage / PubsubMessage decode ───────
#
# StreamingPullResponse: received_messages=1(repeated ReceivedMessage) —
# the only field this v1 decodes; acknowledge_confirmation=5/
# modify_ack_deadline_confirmation=3/subscription_properties=4/
# flow_control_settings=... exist on the real message (exactly-once-
# delivery confirmations, flow control echo) but are skipped, same v1
# scope cut gcp.pubsub.pubsub's own REST client already documents for
# the analogous confirmation fields.
public fn decode_streaming_pull_response(data: Array(Byte)) -> Result(Array(ReceivedMessage))
    Array(ReceivedMessage): out = []
    Int: pos = 0
    Int: n = data.len()
    loop
        match pos >= n
            true => break
            false => ()
        DecodedTag: dt = core.protobuf.decode_tag(data, pos) bail fn(e: ProtoError) => GrpcWireError(message: "decode_streaming_pull_response: " + e.message)
        match dt.field_number
            1 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_streaming_pull_response: " + e.message)
                ReceivedMessage: rm = decode_received_message(db.value) bail fn(e: GrpcWireError) => e
                out.append(rm)
                pos = db.next_offset
            _ =>
                Int: next = core.protobuf.skip_field(data, dt.next_offset, dt.wire_type) bail fn(e: ProtoError) => GrpcWireError(message: "decode_streaming_pull_response: " + e.message)
                pos = next
    return Ok(out)

# ack_id=1(string), message=2(PubsubMessage), delivery_attempt=3(int32)
fn decode_received_message(data: Array(Byte)) -> Result(ReceivedMessage)
    String: ack_id = ""
    PubsubMessage: message = topic.new_message([])
    Int: delivery_attempt = 0
    Int: pos = 0
    Int: n = data.len()
    loop
        match pos >= n
            true => break
            false => ()
        DecodedTag: dt = core.protobuf.decode_tag(data, pos) bail fn(e: ProtoError) => GrpcWireError(message: "decode_received_message: " + e.message)
        match dt.field_number
            1 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_received_message: " + e.message)
                ack_id = core.bytes.to_string(db.value)
                pos = db.next_offset
            2 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_received_message: " + e.message)
                PubsubMessage: pm = decode_pubsub_message(db.value) bail fn(e: GrpcWireError) => e
                message = pm
                pos = db.next_offset
            3 =>
                DecodedVarint: dv = core.protobuf.decode_varint(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_received_message: " + e.message)
                delivery_attempt = dv.value
                pos = dv.next_offset
            _ =>
                Int: next = core.protobuf.skip_field(data, dt.next_offset, dt.wire_type) bail fn(e: ProtoError) => GrpcWireError(message: "decode_received_message: " + e.message)
                pos = next
    return Ok(ReceivedMessage(ack_id: ack_id, message: message, delivery_attempt: delivery_attempt))

# data=1(bytes), attributes=2(map<string,string>), message_id=3(string),
# publish_time=4(google.protobuf.Timestamp), ordering_key=5(string).
#
# A protobuf map field is wire-encoded as a REPEATED embedded message —
# one occurrence of field 2 per key/value pair, each with its own
# {key=1(string), value=2(string)} sub-message — never one combined map
# object. `publish_time`'s Timestamp {seconds=1(int64), nanos=2(int32)}
# is converted to the same RFC3339-ish String
# (core.datetime.format_iso8601, millisecond precision — nanos below 1ms
# are lost, consistent with every other String-typed timestamp already
# in this SDK, not a new precision cut) gcp.pubsub.topic.PubsubMessage's
# own `publish_time` field already uses for the REST client, so callers
# see the identical shape regardless of transport.
fn decode_pubsub_message(data: Array(Byte)) -> Result(PubsubMessage)
    Array(Byte): msg_data = []
    HashMap(String, String): attrs = topic.new_string_map()
    String: message_id = ""
    String: publish_time = ""
    String: ordering_key = ""
    Int: pos = 0
    Int: n = data.len()
    loop
        match pos >= n
            true => break
            false => ()
        DecodedTag: dt = core.protobuf.decode_tag(data, pos) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
        match dt.field_number
            1 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
                msg_data = db.value
                pos = db.next_offset
            2 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
                decode_map_entry(db.value, attrs) bail fn(e: GrpcWireError) => e
                pos = db.next_offset
            3 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
                message_id = core.bytes.to_string(db.value)
                pos = db.next_offset
            4 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
                String: ts = decode_timestamp(db.value) bail fn(e: GrpcWireError) => e
                publish_time = ts
                pos = db.next_offset
            5 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
                ordering_key = core.bytes.to_string(db.value)
                pos = db.next_offset
            _ =>
                Int: next = core.protobuf.skip_field(data, dt.next_offset, dt.wire_type) bail fn(e: ProtoError) => GrpcWireError(message: "decode_pubsub_message: " + e.message)
                pos = next
    return Ok(PubsubMessage(data: msg_data, attributes: attrs, message_id: message_id, publish_time: publish_time, ordering_key: ordering_key))

# key=1(string), value=2(string) — mutates `into` directly (a HashMap is
# a pointer-typed handle, so this is the same "mutate the caller's own
# collection" idiom HashMap.set() itself is built for) rather than
# returning a fresh map per entry, since a real attributes map is
# assembled from potentially many repeated field-2 occurrences.
fn decode_map_entry(data: Array(Byte), into: HashMap(String, String)) -> Result(Bool)
    String: key = ""
    String: value = ""
    Int: pos = 0
    Int: n = data.len()
    loop
        match pos >= n
            true => break
            false => ()
        DecodedTag: dt = core.protobuf.decode_tag(data, pos) bail fn(e: ProtoError) => GrpcWireError(message: "decode_map_entry: " + e.message)
        match dt.field_number
            1 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_map_entry: " + e.message)
                key = core.bytes.to_string(db.value)
                pos = db.next_offset
            2 =>
                DecodedBytes: db = core.protobuf.decode_length_delimited(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_map_entry: " + e.message)
                value = core.bytes.to_string(db.value)
                pos = db.next_offset
            _ =>
                Int: next = core.protobuf.skip_field(data, dt.next_offset, dt.wire_type) bail fn(e: ProtoError) => GrpcWireError(message: "decode_map_entry: " + e.message)
                pos = next
    into.set(key, value)
    return Ok(true)

# seconds=1(int64), nanos=2(int32)
fn decode_timestamp(data: Array(Byte)) -> Result(String)
    Int: seconds = 0
    Int: nanos = 0
    Int: pos = 0
    Int: n = data.len()
    loop
        match pos >= n
            true => break
            false => ()
        DecodedTag: dt = core.protobuf.decode_tag(data, pos) bail fn(e: ProtoError) => GrpcWireError(message: "decode_timestamp: " + e.message)
        match dt.field_number
            1 =>
                DecodedVarint: dv = core.protobuf.decode_varint(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_timestamp: " + e.message)
                seconds = dv.value
                pos = dv.next_offset
            2 =>
                DecodedVarint: dv = core.protobuf.decode_varint(data, dt.next_offset) bail fn(e: ProtoError) => GrpcWireError(message: "decode_timestamp: " + e.message)
                nanos = dv.value
                pos = dv.next_offset
            _ =>
                Int: next = core.protobuf.skip_field(data, dt.next_offset, dt.wire_type) bail fn(e: ProtoError) => GrpcWireError(message: "decode_timestamp: " + e.message)
                pos = next
    DateTime: dt = core.datetime.from_epoch_millis(seconds * 1000 + nanos / 1000000)
    return Ok(dt.format_iso8601())
