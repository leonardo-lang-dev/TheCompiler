# FFI boundary for leases and fencing (runtime/lease.c;
# docs/checkpoint-epic-e.md E-D1 to E-D5). The tables are C, read by the
# I/O gate without a lock; when to renew and with whom is Leonardo, in
# driver.journal.
#
#   executor
#     leo_lease_renew_targets   the replica nodes of the tasks running
#                               here, comma-separated
#     leo_lease_now             the lease clock (monotonic ms)
#     leo_lease_acked           a node acknowledged a renewal (or an
#                               APPEND) sent at a given leo_lease_now()
#     leo_lease_task_set_bits   a replica's answer: sealed / cancelled /
#                               parent_lost for a task running here
#     leo_lease_current_sealed  whether the current task is sealed
#     leo_lease_current_lapsed  whether it was fenced by its lease lapsing
#                               alone (not sealed, not cancelled)
#     leo_lease_current_live    whether its lease still holds (true outside
#                               a journaled task)
#     leo_lease_current_wait_placed  waits, at most one lease, until it has
#                               been placed; false when it wasn't, or it was
#                               fenced meanwhile (true outside a journaled
#                               task)
#   replica
#     leo_lease_replica_renewed a renewal from an executor arrived
#     leo_lease_replica_live    1 while that executor's lease is live by
#                               this node's clock (with the drift margin)
#   settings (E-D8)
#     leo_lease_renew_ms / leo_lease_ms / leo_lease_drift_pct /
#     leo_lease_cutoff_pct
module runtime.core.ffi.Lease

public extern sync
    fn leo_lease_renew_targets() -> String
    fn leo_lease_now() -> Int
    fn leo_lease_acked(node: String, sent_ms: Int) -> ()
    fn leo_lease_acked_at(node: String) -> Int
    fn leo_lease_task_set_bits(task_id: String, bits: Int) -> ()
    fn leo_lease_current_sealed() -> Bool
    fn leo_lease_current_lapsed() -> Bool
    fn leo_lease_current_live() -> Bool
    fn leo_lease_current_wait_placed() -> Bool
    fn leo_lease_replica_renewed(executor: String) -> ()
    fn leo_lease_replica_live(executor: String) -> Int
    fn leo_lease_renew_ms() -> Int
    fn leo_lease_ms() -> Int
    fn leo_lease_drift_pct() -> Int
    fn leo_lease_cutoff_pct() -> Int
