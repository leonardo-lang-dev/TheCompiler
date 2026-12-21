# packages/pubsub/grpc_wire_test.leo — gcp.pubsub.grpc_wire correctness.
# Hermetic — no network, hand-built synthetic wire bytes (built with
# core.protobuf's own encode primitives directly, the same way a real
# StreamingPullResponse arrives on the wire, not just self-consistent
# round-tripping through this module's own encoder alone).
module tests.pubsub_grpc_wire_test

import core.testing
import core.protobuf
import core.bytes
import core.datatype.HashMap
import gcp.pubsub.topic as topic
import gcp.pubsub.subscription as subscription
import net.grpc_wire
import gcp.pubsub.grpc_wire as grpc_wire

fn get_or_empty(m: HashMap(String, String), k: String) -> String
    match m.get(k)
        Some(v: String) => return v
        None => return ""

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── gRPC framing round trip ───────────────────────────────────────────
    Array(Byte): payload = core.bytes.from_string("hello grpc")
    Array(Byte): framed = net.grpc_wire.encode_grpc_message(payload)
    t.assert_eq_int("encode_grpc_message length (1 flag + 4 length + payload)", framed.len(), 1 + 4 + payload.len())
    match net.grpc_wire.decode_grpc_frame(framed, 0)
        Err(e: GrpcWireError) => t.assert_true("decode_grpc_frame succeeds (" + e.message + ")", false)
        Ok(opt: Option(DecodedGrpcFrame)) =>
            match opt
                Some(f: DecodedGrpcFrame) =>
                    t.assert_eq_string("decode_grpc_frame payload round trip", core.bytes.to_string(f.payload), "hello grpc")
                    t.assert_eq_int("decode_grpc_frame next_offset", f.next_offset, framed.len())
                None => t.assert_true("decode_grpc_frame finds a complete frame", false)

    # A partially-buffered frame (header present but body not fully
    # arrived yet) must return Ok(None) — buffer more, not an error.
    Array(Byte): partial = framed.copy(0, framed.len() - 1)
    match net.grpc_wire.decode_grpc_frame(partial, 0)
        Err(e: GrpcWireError) => t.assert_true("decode_grpc_frame on a partial frame succeeds (" + e.message + ")", false)
        Ok(opt2: Option(DecodedGrpcFrame)) =>
            match opt2
                None => t.assert_true("decode_grpc_frame on a partial frame returns None (buffer more)", true)
                Some(f: DecodedGrpcFrame) => t.assert_true("decode_grpc_frame on a partial frame returns None (buffer more)", false)

    # Fewer than 5 bytes total (not even a full header yet) — same "buffer
    # more" signal, not an error.
    Array(Byte): tiny = [0 as Byte, 0 as Byte]
    match net.grpc_wire.decode_grpc_frame(tiny, 0)
        Err(e: GrpcWireError) => t.assert_true("decode_grpc_frame on a sub-header buffer succeeds (" + e.message + ")", false)
        Ok(opt3: Option(DecodedGrpcFrame)) =>
            match opt3
                None => t.assert_true("decode_grpc_frame on a sub-header buffer returns None", true)
                Some(f: DecodedGrpcFrame) => t.assert_true("decode_grpc_frame on a sub-header buffer returns None", false)

    # A set compression flag is a genuine protocol error (unsupported),
    # not a "buffer more" case.
    Array(Byte): compressed_frame = [1 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte]
    match net.grpc_wire.decode_grpc_frame(compressed_frame, 0)
        Err(e: GrpcWireError) => t.assert_true("decode_grpc_frame rejects a compressed message", true)
        Ok(opt4: Option(DecodedGrpcFrame)) => t.assert_true("decode_grpc_frame rejects a compressed message", false)

    # ── StreamingPullRequest encode: structural checks ────────────────────
    StreamingPullRequest: initial = grpc_wire.new_initial_request("projects/p/subscriptions/s", 20)
    Array(Byte): initial_bytes = grpc_wire.encode_streaming_pull_request(initial)
    # field 1 (subscription, length-delimited): tag = (1<<3)|2 = 10
    t.assert_eq_int("initial request starts with the subscription field's tag byte", initial_bytes.get(0) as Int, 10)
    match core.protobuf.decode_tag(initial_bytes, 0)
        Err(e: ProtoError) => t.assert_true("decode subscription field tag (" + e.message + ")", false)
        Ok(dt: DecodedTag) =>
            match core.protobuf.decode_length_delimited(initial_bytes, dt.next_offset)
                Err(e: ProtoError) => t.assert_true("decode subscription field value (" + e.message + ")", false)
                Ok(db: DecodedBytes) => t.assert_eq_string("initial request subscription field value", core.bytes.to_string(db.value), "projects/p/subscriptions/s")

    Array(String): ack_ids_in = ["ack-1", "ack-2"]
    StreamingPullRequest: ack_req = grpc_wire.new_ack_request(ack_ids_in)
    Array(Byte): ack_bytes = grpc_wire.encode_streaming_pull_request(ack_req)
    # No subscription field (empty) means the FIRST tag is field 2 (ack_ids): (2<<3)|2 = 18
    t.assert_eq_int("ack-only request starts with the ack_ids field's tag byte", ack_bytes.get(0) as Int, 18)

    Array(String): mod_ids = ["ack-3"]
    StreamingPullRequest: mod_req = grpc_wire.new_modify_deadline_request(mod_ids, 30)
    Array(Byte): mod_bytes = grpc_wire.encode_streaming_pull_request(mod_req)
    t.assert_true("modify-deadline request encodes non-empty bytes", mod_bytes.len() > 0)

    # ── StreamingPullResponse decode: a hand-built synthetic wire message,
    # exercising the full nested decode chain (ReceivedMessage ->
    # PubsubMessage -> attributes map entries + Timestamp). ───────────────
    Array(Byte): ts_bytes = core.protobuf.encode_varint_field(1, 1700000000).concat(core.protobuf.encode_varint_field(2, 500000000))
    Array(Byte): attr_entry = core.protobuf.encode_string_field(1, "kind").concat(core.protobuf.encode_string_field(2, "greeting"))
    Array(Byte): msg_data = core.bytes.from_string("hello pubsub")
    Array(Byte): pubsub_msg_bytes = core.protobuf.encode_bytes_field(1, msg_data).concat(core.protobuf.encode_message_field(2, attr_entry)).concat(core.protobuf.encode_string_field(3, "server-msg-id-1")).concat(core.protobuf.encode_message_field(4, ts_bytes)).concat(core.protobuf.encode_string_field(5, "order-key-1"))
    Array(Byte): received_msg_bytes = core.protobuf.encode_string_field(1, "ack-xyz").concat(core.protobuf.encode_message_field(2, pubsub_msg_bytes)).concat(core.protobuf.encode_varint_field(3, 2))
    Array(Byte): response_bytes = core.protobuf.encode_message_field(1, received_msg_bytes)

    match grpc_wire.decode_streaming_pull_response(response_bytes)
        Err(e: GrpcWireError) => t.assert_true("decode_streaming_pull_response succeeds (" + e.message + ")", false)
        Ok(msgs: Array(ReceivedMessage)) =>
            t.assert_eq_int("decode_streaming_pull_response returns 1 message", msgs.len(), 1)
            ReceivedMessage: rm = msgs.get(0)
            t.assert_eq_string("decoded ReceivedMessage.ack_id", rm.ack_id, "ack-xyz")
            t.assert_eq_int("decoded ReceivedMessage.delivery_attempt", rm.delivery_attempt, 2)
            PubsubMessage: pm = rm.message
            Array(Byte): pm_data = pm.data
            t.assert_eq_string("decoded PubsubMessage.data", core.bytes.to_string(pm_data), "hello pubsub")
            HashMap(String, String): pm_attrs = pm.attributes
            t.assert_eq_string("decoded PubsubMessage.attributes['kind']", get_or_empty(pm_attrs, "kind"), "greeting")
            t.assert_eq_string("decoded PubsubMessage.message_id", pm.message_id, "server-msg-id-1")
            t.assert_eq_string("decoded PubsubMessage.publish_time (Timestamp -> ISO8601)", pm.publish_time, "2023-11-14T22:13:20.500Z")
            t.assert_eq_string("decoded PubsubMessage.ordering_key", pm.ordering_key, "order-key-1")

    # Two received_messages in one response.
    Array(Byte): received_msg_2_bytes = core.protobuf.encode_string_field(1, "ack-second").concat(core.protobuf.encode_message_field(2, pubsub_msg_bytes))
    Array(Byte): response_2_bytes = core.protobuf.encode_message_field(1, received_msg_bytes).concat(core.protobuf.encode_message_field(1, received_msg_2_bytes))
    match grpc_wire.decode_streaming_pull_response(response_2_bytes)
        Err(e: GrpcWireError) => t.assert_true("decode_streaming_pull_response (2 messages) succeeds (" + e.message + ")", false)
        Ok(msgs2: Array(ReceivedMessage)) =>
            t.assert_eq_int("decode_streaming_pull_response returns 2 messages", msgs2.len(), 2)
            t.assert_eq_string("second decoded message's ack_id", msgs2.get(1).ack_id, "ack-second")

    # An unknown top-level field (e.g. field 5, subscription_properties)
    # must be skipped, not break decoding of the rest.
    Array(Byte): unknown_field = core.protobuf.encode_bool_field(5, true)
    Array(Byte): response_with_unknown = unknown_field.concat(core.protobuf.encode_message_field(1, received_msg_bytes))
    match grpc_wire.decode_streaming_pull_response(response_with_unknown)
        Err(e: GrpcWireError) => t.assert_true("decode_streaming_pull_response skips an unknown field (" + e.message + ")", false)
        Ok(msgs3: Array(ReceivedMessage)) => t.assert_eq_int("decode_streaming_pull_response skips an unknown field and still finds the message", msgs3.len(), 1)

    t.print_summary("gcp.pubsub.grpc_wire")
    return t.failed
