module tests.sdk_protocol_test

import cluster.protocol
import core.uuid
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Array(Byte): caller_id = core.uuid.generate_bytes()
    t.assert_eq_int("generate_bytes length", caller_id.len(), 16)

    # ── RequestHeader round-trip ─────────────────────────────────────────
    RequestHeader: req = RequestHeader(caller_id: caller_id, op_code: cluster.protocol.OP_REQ_SLOT, body_length: 4096)
    Array(Byte): req_packed = cluster.protocol.pack_request_header(req)
    t.assert_eq_int("request header packed length", req_packed.len(), 22)

    RequestHeader: req_unpacked = cluster.protocol.unpack_request_header(req_packed)
    t.assert_eq_int("request header op_code round-trip", req_unpacked.op_code, cluster.protocol.OP_REQ_SLOT)
    t.assert_eq_int("request header body_length round-trip", req_unpacked.body_length, 4096)
    t.assert_eq_int("request header caller_id length round-trip", req_unpacked.caller_id.len(), 16)

    Int: i = 0
    Bool: caller_id_matches = true
    loop
        match i >= 16
            true => break
            false => ()
        match req_unpacked.caller_id.get(i) == caller_id.get(i)
            true => ()
            false =>
                caller_id_matches = false
        i = i + 1
    t.assert_true("request header caller_id bytes round-trip", caller_id_matches)

    # ── ResponseHeader round-trip ────────────────────────────────────────
    Array(Byte): task_id = core.uuid.generate_bytes()
    ResponseHeader: resp = ResponseHeader(task_id: task_id, status_code: cluster.protocol.STATUS_SATURATED, comp_length: 128)
    Array(Byte): resp_packed = cluster.protocol.pack_response_header(resp)
    t.assert_eq_int("response header packed length", resp_packed.len(), 22)

    ResponseHeader: resp_unpacked = cluster.protocol.unpack_response_header(resp_packed)
    t.assert_eq_int("response header status_code round-trip", resp_unpacked.status_code, cluster.protocol.STATUS_SATURATED)
    t.assert_eq_int("response header comp_length round-trip", resp_unpacked.comp_length, 128)

    t.print_summary("cluster.protocol")
    return t.failed
