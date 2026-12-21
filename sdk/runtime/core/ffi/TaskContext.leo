# FFI boundary for the running task's identity (runtime/task_context.c;
# docs/checkpoint-epic-d.md D-D2, D-D3).
#
# The executor of a remote task enters a context around the task's body
# (cluster.scheduler.__run_and_push); the scheduler carries it into the
# work the task offloads. Outside a task the getters return "" and 0.
#
#   leo_task_ctx_enter / leave       around a remote task's body
#   leo_task_ctx_current_id          the running task's id
#   leo_task_ctx_parent_id           the task that called it ("" for the
#                                    first remote hop of a request)
#   leo_task_ctx_fn / occurrence     its function, and which call of that
#                                    function under its parent it is
#   leo_task_ctx_next_occurrence     the occurrence to stamp on the next
#                                    call of `callee` from this task (1
#                                    outside a task)
#   leo_task_ctx_enter_session       a context holding only an HTTP
#                                    session id (the REST gateway, around
#                                    a callable's call); leave it with
#                                    leo_task_ctx_leave
#   leo_task_ctx_session / set_session  the request's HTTP session id ("" for
#                                    none): carried with the context,
#                                    stamped on remote calls
#                                    (docs/http-session-design.md S-D3)
module runtime.core.ffi.TaskContext

public extern sync
    fn leo_task_ctx_enter(task_id: String, parent_id: String, fn_name: String, occurrence: Int) -> ()
    fn leo_task_ctx_leave() -> ()
    fn leo_task_ctx_current_id() -> String
    fn leo_task_ctx_parent_id() -> String
    fn leo_task_ctx_fn() -> String
    fn leo_task_ctx_occurrence() -> Int
    fn leo_task_ctx_next_occurrence(callee: String) -> Int
    fn leo_task_ctx_enter_session(session: String) -> ()
    fn leo_task_ctx_session() -> String
    fn leo_task_ctx_set_session(session: String) -> ()
