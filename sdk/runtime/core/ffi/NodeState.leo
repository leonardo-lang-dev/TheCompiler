module runtime.core.ffi.NodeState

public extern sync
    fn leo_node_set_self_id(node_id: String) -> Bool

    fn leo_topo_upsert(node_id: String, host: String, port: Int, rtt_ms: Int, capacity: Int) -> Bool
    fn leo_topo_merge(node_id: String, host: String, port: Int, capacity: Int) -> Bool
    # AI node announcements (docs/agent-design.md AI-D6): a peer's, and this
    # node's own ("" on a regular node).
    fn leo_topo_set_ai(node_id: String, ai: String) -> Bool
    fn leo_topo_ai(node_id: String) -> String
    # Gossip's failure detector: a round that timed out against a peer
    # (the count in a row), and a round it answered (the count reset).
    fn leo_topo_slow_round(node_id: String) -> Int
    fn leo_topo_answered(node_id: String) -> Bool
    fn leo_ai_self_announcement() -> String
    fn leo_topo_remove(node_id: String) -> Bool
    fn leo_topo_exists(node_id: String) -> Bool
    fn leo_topo_host(node_id: String) -> String
    fn leo_topo_port(node_id: String) -> Int
    fn leo_topo_rtt(node_id: String) -> Int
    fn leo_topo_capacity(node_id: String) -> Int
    fn leo_topo_last_seen(node_id: String) -> Int
    fn leo_topo_count() -> Int
    fn leo_topo_node_id_at(index: Int) -> String

    # §14.4 (docs/distributed-scheduler-architecture.md) — the token
    # custodian's cached reservation per peer. leo_topo_take_cached_token
    # is deliberately NOT exposed here: it's a pure C-internal atomic
    # consume for runtime/scheduler.c's own future §14.6 gateway
    # (multi-out-param via pointers, which this file's own convention
    # reserves for pure-C callers — see node_state.c's doc comment).
    fn leo_topo_cache_token(node_id: String, token_id: String, slots: Int, expires_at_ms: Int) -> Bool
    fn leo_topo_cached_token_id(node_id: String) -> String
    fn leo_topo_cached_token_slots(node_id: String) -> Int
    fn leo_topo_cached_token_expires_at(node_id: String) -> Int
    fn leo_topo_clear_cached_token(node_id: String) -> Bool
    fn leo_topo_count_cached_tokens(now_ms: Int) -> Int
    # The custodian's wait: until a peer has joined since `seen` was read
    # (leo_topo_joins), or timeout_ms passed. Blocks the thread.
    fn leo_topo_joins() -> Int
    fn leo_topo_wait_join(seen: Int, timeout_ms: Int) -> ()

    fn leo_queue_push(peer_id: String, data: Array(Byte)) -> Bool
    fn leo_queue_pop(peer_id: String) -> Array(Byte)
    fn leo_queue_len(peer_id: String) -> Int
    fn leo_queue_capacity() -> Int

    fn leo_token_issue(token_id: String, peer_id: String, slots: Int, ttl_ms: Int, outbound: Bool) -> Bool
    fn leo_token_revoke(token_id: String) -> Bool
    fn leo_token_valid(token_id: String) -> Bool
    fn leo_token_peer_id(token_id: String) -> String
    fn leo_token_slots(token_id: String) -> Int
    fn leo_token_consume_slot(token_id: String) -> Int
    fn leo_token_outbound(token_id: String) -> Int
    fn leo_token_count() -> Int

    fn leo_task_register(task_id: String, peer_id: String) -> Bool
    fn leo_task_heartbeat(task_id: String) -> Bool
    fn leo_task_remove(task_id: String) -> Bool
    fn leo_task_exists(task_id: String) -> Bool
    fn leo_task_peer_id(task_id: String) -> String
    fn leo_task_last_heartbeat(task_id: String) -> Int
    fn leo_task_count() -> Int
    fn leo_task_next_slot(prev_slot: Int) -> Int
    fn leo_task_id_at_slot(slot: Int) -> String
