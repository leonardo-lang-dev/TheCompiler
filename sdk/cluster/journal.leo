# cluster.journal — what application code can ask the runtime about the
# task it runs in (docs/checkpoint-epic-d.md; docs/fault-recovery-guide.md
# §9). Pure Leonardo over runtime.core.ffi.TaskContext.
#
# A call the scheduler sends to another node runs there as a task with a
# globally unique id, `<node_id>-<boot_ms>-<seq>`. The running function
# can read it and pass it to an external system that supports idempotency
# keys, so that system itself refuses a duplicate:
#
#     match cluster.journal.current_task_id()
#         Some(key: String) => payments.charge(card, amount, idempotency_key: key)
#         None => payments.charge(card, amount, idempotency_key: order.id)
#
# Outside such a task (on the node where a request started, before its
# first remote hop) there is no task id: None.
#
# lookup(task_id) asks the journal what it knows about a remote task
# (docs/checkpoint-epic-d.md D-D8): its function, whether it started or
# completed, the node that ran it, and whether its result is kept. The
# journal is best effort (a lost entry costs precision only), so None
# means "nothing recorded or reachable", never "it didn't run".
module cluster.journal

import core.binary
import core.bytes
import runtime.core.ffi.TaskContext as TaskContext
import runtime.core.ffi.Remote as Remote

# state: "started" or "completed". The marks of docs/checkpoint-epic-e.md:
# sealed (its caller decided it was lost), cancelled (an orphan that
# doesn't touch the world) and parent_lost (an orphan that does, left to
# finish).
public type TaskState(name: String, state: String, node: String, has_result: Bool, sealed: Bool, cancelled: Bool, parent_lost: Bool)

public sync fn current_task_id() -> Option(String)
    String: id = TaskContext.leo_task_ctx_current_id()
    match id == ""
        true => return None
        false => return Some(id)

# Through the journal driver (driver.journal.lookup, by qualified name: a
# package can replace the driver). None without a journal driver, when
# no directory node knows the task, or when its replicas don't answer.
public sync fn lookup(task_id: String) -> Option(TaskState)
    Int: status = 0
    Array(Byte): b = Remote.leo_task_invoke("driver.journal.lookup", core.bytes.from_string(task_id), &status)
    match status == 0 and b.len() > 3
        false => return None
        true => ()
    match (b.get(0) as Int) == 1
        false => return None
        true => ()
    # found, has_entry, state, fn, parent, occurrence, node, touches, code,
    # has_result, result, marks (runtime/journal.c, leo_journal_get).
    Int: state = b.get(2) as Int
    Int: pos = 3
    Int: n = core.binary.unpack_u32(b, pos)
    String: name = core.bytes.to_string(b.copy(pos + 4, pos + 4 + n))
    pos = pos + 4 + n
    n = core.binary.unpack_u32(b, pos)
    pos = pos + 4 + n + 8
    n = core.binary.unpack_u32(b, pos)
    String: node = core.bytes.to_string(b.copy(pos + 4, pos + 4 + n))
    pos = pos + 4 + n + 1 + 8
    match pos >= b.len()
        true => return None
        false => ()
    Bool: has_result = (b.get(pos) as Int) == 1
    pos = pos + 1
    # The result, then the marks (a driver from before epic E sends none).
    Int: marks = 0
    match pos + 4 <= b.len()
        true =>
            n = core.binary.unpack_u32(b, pos)
            pos = pos + 4 + n
            match pos < b.len()
                true =>
                    marks = b.get(pos) as Int
                false => ()
        false => ()
    String: state_name = "started"
    match state == 2
        true =>
            state_name = "completed"
        false => ()
    return Some(TaskState(name: name, state: state_name, node: node, has_result: has_result, sealed: (marks % 2) == 1, cancelled: ((marks / 2) % 2) == 1, parent_lost: ((marks / 4) % 2) == 1))
