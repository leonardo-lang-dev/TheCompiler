# cluster.protocol — binary wire framing for the P2P distributed
# scheduler's operational protocol. See
# docs/distributed-scheduler-architecture.md §4.1 for the field layout
# and §7 for how these Op Codes map onto cluster.rpc functions (a later
# phase — this module only defines the framing, not the RPC calls
# themselves).
#
# Leonardo has no `enum` keyword (confirmed against the grammar) — Op
# Codes and Status Codes follow the project's existing const-Int
# convention (core.json's JSON_NULL/JSON_BOOL/... constants).
module cluster.protocol

import core.binary

# ── Op Codes (request) ──────────────────────────────────────────────────
public const Int: OP_JOIN          = 1
public const Int: OP_PEER_EXCHANGE = 2
public const Int: OP_REQ_SLOT      = 3
public const Int: OP_TOKEN_ISSUE   = 4
public const Int: OP_DISPATCH      = 5
public const Int: OP_HEARTBEAT     = 6
public const Int: OP_TOKEN_REVOKE  = 7
public const Int: OP_GOSSIP_LEAVE  = 8
# §17 v2 async transport: fire-and-forget dispatch (answered immediately
# with an Ack, before execution starts) + the later completion push
# (delivered as an ordinary inbound request on the ORIGINAL caller's own
# accept loop, not a response on the dispatch connection — that
# connection already closed after the Ack). See cluster.rpc's own header
# comment and docs/sdk-runtime.md §17.
public const Int: OP_DISPATCH_ASYNC = 9
public const Int: OP_TASK_RESULT    = 10

# What happened to a remote call (docs/checkpoint-epic-c.md C-D1), carried
# in TaskResult.code and TaskResultNotice.code. Same values as the
# runtime's LEO_TASK_CODE_* (include/leo_array.h).
public const Int: TASK_CODE_OK         = 0
public const Int: TASK_CODE_FAILED     = 1  # a failure with no finer code
public const Int: TASK_CODE_NOT_SENT   = 2  # never reached the peer, or rejected by it
public const Int: TASK_CODE_NEVER_RAN  = 3  # reached the peer; the body never ran
public const Int: TASK_CODE_RAN_FAILED = 4  # the body ran and failed
public const Int: TASK_CODE_LOST       = 5  # no answer: may or may not have run

# CLI-driven admin surface (`leonardo-c cluster list|shutdown|inspect`) —
# rides the SAME mTLS accept loop/port as every other op above, so admin
# actions are authenticated by the same cert the node already trusts,
# rather than the unauthenticated plain-HTTP `cluster.observability`
# channel (read-only metrics only, deliberately left alone — see
# docs/distributed-scheduler-architecture.md §7.4).
public const Int: OP_ADMIN_LIST     = 11
public const Int: OP_ADMIN_SHUTDOWN = 12
public const Int: OP_ADMIN_INSPECT  = 13

# Driver Model (docs/driver-model.md §3.4/§4.1): opaque byte-blob transport
# for the currently-loaded `global`-variable driver's own private wire
# protocol (GET/SET routed to whichever node a rendezvous hash selects as
# a key's owner). The payload is never decoded at this layer — routed
# via qualified-name Symbol Table dispatch straight to
# `driver.globalmemory.on_wire_message`, same mechanism §3.2 uses for
# ordinary get/set/add.
public const Int: OP_DRIVER_MSG = 14

# docs/hot-deployment-design.md §8.1: rides the same admin surface as
# OP_ADMIN_LIST/_SHUTDOWN/_INSPECT above.
public const Int: OP_ADMIN_HOTDEPLOY = 15

# OP_DRIVER_MSG's own 1-byte route tag (cluster.rpc.driver_msg prepends it,
# cluster.scheduler.on_driver_msg peels it) — this channel is shared by
# every driver-style consumer of point-to-point messaging, not owned by
# driver.globalmemory alone.
public const Int: DRIVER_MSG_ROUTE_GLOBALMEMORY = 0
public const Int: DRIVER_MSG_ROUTE_NETWORK      = 1
# cluster.gossip.on_peer_announce: cluster-wide peer-topology propagation
# (a node's ticker pushes its current cluster.state.list_peers() to every
# peer it knows whenever that list changes) — same "fixed SDK module,
# always present" shape as DRIVER_MSG_ROUTE_NETWORK, called directly
# rather than via qualified-name Symbol Table reflection.
public const Int: DRIVER_MSG_ROUTE_PEER_GOSSIP  = 2
# driver.journal.on_wire_message (docs/checkpoint-epic-d.md D-D4): the
# journal's batches and lookups. Reached by qualified name like
# DRIVER_MSG_ROUTE_GLOBALMEMORY, since the journal is a driver another
# package can replace.
public const Int: DRIVER_MSG_ROUTE_JOURNAL      = 3
# Basic prompting's serving half, driver.ai.on_wire_message (docs/agent-design.md AI-D11).
public const Int: DRIVER_MSG_ROUTE_AI           = 4
# A streaming agent call's tokens, from the AI node back to the caller's
# node, into the call's channel: ai.core.on_chunk (AI-D14).
public const Int: DRIVER_MSG_ROUTE_AI_CHUNK     = 5

# ── Status Codes (response) ─────────────────────────────────────────────
public const Int: STATUS_SUCCESS   = 1
public const Int: STATUS_ERROR     = 2
public const Int: STATUS_SATURATED = 3

# Request header: Caller ID (16-byte UUID) + Op Code (2 bytes) +
# Body Length (4 bytes) = 22 bytes, followed by the variable-length body.
public type RequestHeader(caller_id: Array(Byte), op_code: Int, body_length: Int)

# Response header: Task/Msg ID (16-byte UUID) + Status Code (2 bytes) +
# Comp. Length (4 bytes) = 22 bytes, followed by the compressed body.
public type ResponseHeader(task_id: Array(Byte), status_code: Int, comp_length: Int)

public fn pack_request_header(h: RequestHeader) -> Array(Byte)
    return h.caller_id + core.binary.pack_u16(h.op_code) + core.binary.pack_u32(h.body_length)

public fn unpack_request_header(b: Array(Byte)) -> RequestHeader
    Array(Byte): caller_id = b.copy(0, 16)
    Int: op_code = core.binary.unpack_u16(b, 16)
    Int: body_length = core.binary.unpack_u32(b, 18)
    return RequestHeader(caller_id: caller_id, op_code: op_code, body_length: body_length)

public fn pack_response_header(h: ResponseHeader) -> Array(Byte)
    return h.task_id + core.binary.pack_u16(h.status_code) + core.binary.pack_u32(h.comp_length)

public fn unpack_response_header(b: Array(Byte)) -> ResponseHeader
    Array(Byte): task_id = b.copy(0, 16)
    Int: status_code = core.binary.unpack_u16(b, 16)
    Int: comp_length = core.binary.unpack_u32(b, 18)
    return ResponseHeader(task_id: task_id, status_code: status_code, comp_length: comp_length)
