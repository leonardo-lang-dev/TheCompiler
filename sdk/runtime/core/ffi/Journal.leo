# FFI boundary for the journal's tables (runtime/journal.c;
# docs/checkpoint-epic-d.md D-D4 to D-D7). The storage is C because it
# lives as long as the process; everything that decides what goes where
# (placement, batching, the wire) is Leonardo, in driver.journal.
#
#   event queue (executor and caller; drained by driver.journal's flusher)
#     leo_journal_note_started / note_completed / note_done
#     leo_journal_send_later           a batch of ops for a node, sent by
#                                      the next flush
#     leo_journal_take_events          everything queued, emptied
#   shard and directory records (the nodes holding them)
#     leo_journal_apply                applies a batch of ops
#     leo_journal_get / dir_get        a task's entry / directory record
#     leo_journal_sweep                drops records older than a TTL
#   placement memo (executor): the replicas chosen when a task started
#     leo_journal_set_placement / placement / drop_placement
#   leo_journal_ttl_ms                 LEO_JOURNAL_TTL_MS (600000 by default)
#   leo_journal_flushed / flush_count  the flusher's passes (a test hook
#                                      waits on them)
#   leo_journal_touches                1 when a function touches the world
#                                      (or is unknown), else 0
module runtime.core.ffi.Journal

public extern sync
    fn leo_journal_note_started(task_id: String, parent_id: String, fn_name: String, occurrence: Int, touches: Bool) -> ()
    fn leo_journal_note_completed(task_id: String, code: Int, keep_result: Bool, result: Array(Byte)) -> ()
    fn leo_journal_note_done(task_id: String) -> ()
    fn leo_journal_send_later(dest_node: String, ops: Array(Byte)) -> ()
    fn leo_journal_take_events() -> Array(Byte)
    fn leo_journal_take_marks(executor: String) -> Array(Byte)
    fn leo_journal_dropped_events() -> Int
    fn leo_journal_result_max() -> Int
    fn leo_journal_ttl_ms() -> Int
    fn leo_journal_apply(ops: Array(Byte)) -> Int
    fn leo_journal_get(task_id: String) -> Array(Byte)
    fn leo_journal_dir_get(task_id: String) -> Array(Byte)
    fn leo_journal_sweep(ttl_ms: Int) -> Int
    fn leo_journal_record_count() -> Int
    fn leo_journal_set_placement(task_id: String, replicas: String) -> ()
    fn leo_journal_placement(task_id: String) -> String
    fn leo_journal_drop_placement(task_id: String) -> ()
    fn leo_journal_sweep_placements(ttl_ms: Int) -> Int
    fn leo_journal_touches(fn_name: String) -> Int
    fn leo_journal_flushed() -> ()
    fn leo_journal_flush_count() -> Int
