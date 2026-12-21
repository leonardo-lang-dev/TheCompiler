# ai.core — the agent loop (docs/agent-design.md §2, §3.4 P4).
#
# An agent compiles to ordinary functions (AI-D0): the agent's own
# function fills in its prompt and calls `run` here with the agent's spec
# and its typed dispatcher. `run` knows the agent, never the model: it
# opens a session with the model's driver, hands each call the model makes
# to the dispatcher, feeds the outcome back, counts steps, and stops when
# the model assigns the result variable. Everything that depends on the
# model is the driver's (AI-D10).
#
# The driver is reached by name, like driver.network (runtime/scheduler.c,
# leo_ai_driver_*): `driver.ai.open/next/feed/close`, from whichever loaded
# package provides `driver.ai`. Every value crossing is JSON text: the
# SessionSpec, an Event, an AiError. App code never calls the driver.
module ai.core

import core.json
import core.bytes
import core.strings
import os.time
import cluster.state
import cluster.scheduler
import cluster.protocol
import runtime.core.ffi.Remote as Remote

extern sync
    fn leo_ai_driver_open(spec_json: String, status: *Int) -> String
    fn leo_ai_driver_next(session: Int, deadline_ms: Int, status: *Int) -> String
    fn leo_ai_driver_feed(session: Int, tool: String, result_json: String, failed: Bool, status: *Int) -> String
    fn leo_ai_driver_close(session: Int, status: *Int) -> Int
    fn leo_ai_reach(agent: String) -> Int
    # The clock of a call's deadline: no world effect, since a lost call
    # starts again from scratch, with a fresh deadline (AI-D12).
    fn leo_ai_clock_millis() -> Int
    # The wait between two asks for a free place on a model: no world
    # effect either (os.time.sleep_millis is classified as touching it).
    fn leo_ai_wait_millis(ms: Int) -> ()
    fn leo_ai_driver_say(session: Int, text: String, values_json: String, streaming: Bool, status: *Int) -> String
    fn leo_ai_driver_mark(session: Int, status: *Int) -> Int
    fn leo_ai_driver_rewind(session: Int, at: Int, status: *Int) -> String
    fn leo_ai_pin(node: String) -> ()
    # An agent's step journaled under the running task (F4, F5): state 1
    # before the tool runs, waited for; 2 after, with the tool's result.
    # False when the journal refused a started step: the task is sealed,
    # its caller decided, and the tool must not run.
    fn leo_ai_journal_step(step: Int, tool: String, state: Int, result: String) -> Bool

# The AI node's table of persistent agents (runtime/ai_agents.c, AI-D15,
# AI-D21), called by the code each agent compiles to:
#   keep:   hands a record, whose first turn ran, to the table; the handle
#           as JSON, or (status 2) an AgentError as JSON (node_full)
#   prompt: one turn on the record `id` holds, in order; the TurnReply
#   close:  evicts it; true if it was there
#   room:   whether the table has room for one more (checked before a
#           `keep alive` runs its first turn; `keep` checks again)
# A status other than 0 and 2 means this node is no AI node.
public extern sync
    fn leo_ai_agent_keep(agent: String, rec: *(), status: *Int) -> String
    fn leo_ai_agent_prompt(agent: String, id: Int, token: String, text: String, values_json: String, timeout_ms: Int, status: *Int) -> String
    fn leo_ai_agent_close(agent: String, id: Int, token: String, status: *Int) -> Bool
    fn leo_ai_agent_prompt_tokens(agent: String, id: Int, token: String, text: String, values_json: String, timeout_ms: Int, node: String, channel: Int, status: *Int) -> String
    fn leo_ai_agent_forget(agent: String, id: Int, token: String, timeout_ms: Int, status: *Int) -> String
    fn leo_ai_agent_room() -> Bool
    # The token bridge (runtime/ai_stream.c, AI-D14): a streaming call's
    # channel on the caller's node, and the guard telling the scheduler the
    # next routed call is that streaming call.
    fn leo_ai_channel_open() -> Int
    fn leo_ai_channel_put(id: Int, text: String) -> Bool
    fn leo_ai_channel_end(id: Int) -> ()
    fn leo_ai_channel_next(id: Int, ended: *Bool) -> String
    fn leo_ai_channel_received(id: Int) -> Int
    fn leo_ai_channel_close(id: Int) -> ()
    fn leo_ai_stream_guard(channel: Int) -> ()
    # The first subscriber of a returned token stream reads it from its
    # first element, however late it subscribes (memory_stream.c).
    fn leo_stream_prime_cursor(s: Stream(Result(String))) -> *()

# Defaults of an agent's settings (§3.4 P1).
public const Int: DEFAULT_MAX_STEPS = 8
public const Int: DEFAULT_MAX_TOKENS = 4096
public const Int: DEFAULT_TIMEOUT_MS = 60000

# Prompts a persistent agent queues before `prompt_queue_overflow` (§4.3).
public const Int: PROMPT_QUEUE_DEPTH = 128

# Raised when no AI node can serve the agent (AI-D9). On one node: no
# package provides `driver.ai`, or the one that does answered with
# something that isn't the contract's JSON.
exception LLMNodeNotAvailable

# What went wrong, for code (`kind`, stable) and for people (`message`).
# Kinds: prompt_queue_overflow, evicted, not_announced, node_full,
# max_steps, budget, timeout, tool_failed, init_failed, node_lost (AI-D9);
# `internal` only for a result that passed the dispatcher and still didn't
# decode, which would be a bug in Leonardo.
public type AgentError(kind: String, message: String)

# A tool, or the result variable, as the model sees it: its name, its
# description, and a JSON Schema of the arguments the model supplies.
public type ToolSpec(name: String, description: String, params_schema: String)

# An agent, as the compiler describes it (`<Agent>.__spec`).
public type AgentSpec(name: String, model: String, instructions: String,
                      tools: Array(ToolSpec), result: ToolSpec,
                      max_steps: Int, max_tokens: Int, timeout_ms: Int,
                      parallel_calls: Bool)

# What the dispatcher did with one call (§3.4 P4):
#   "ok":     a tool's result, `json`, fed back to the model
#   "retry":  the error text, `json`, fed back as failed
#   "bail":   the agent stops with tool_failed; `json` is the message
#   "result": the result decoded; `json` is the result, the loop ends
#   "interrupted": the tool's call was lost after it may have touched the
#            world (its `Interrupted` outcome, F2); `json` is the outcome's
#            trail. The loop ends: no `bail`, `otherwise` or `retry`
#            applies, since the tool may have done its work.
public type ToolOutcome(kind: String, json: String)

# ── The driver contract (§2.1), as JSON text ─────────────────────────────────

# One conversation, in model-neutral terms. `context` is what the agent's
# `init` returned (§3.4 P9), empty without one; `task` is the agent's
# prompt with its template expressions filled in. `streaming`: the driver
# sends a String result's text as `token` events while the model writes
# it, before the result's call (AI-D14).
public type SessionSpec(agent: String, model: String, instructions: String,
                        context: String, task: String,
                        tools: Array(ToolSpec), result: ToolSpec,
                        parallel_calls: Bool, max_tokens: Int, streaming: Bool)

# What the model did next:
#   "call":  it finished a call: `tool`, and `args` as JSON text; when
#            `tool` is the result variable, `args` is the result
#   "token": `text` is the next piece of a String result (streaming, M6)
#   "stop":  the token or context budget ran out; `text` says which.
#            `tool`, when not "", is the AgentError kind instead of
#            "budget": "unavailable" when the model's servers are all
#            gone, "timeout" when the one it has is busy (the HTTP driver,
#            docs/ai-http-driver-design.md HD-5)
#   "timeout": the call's deadline (`next`'s deadline_ms) passed while
#            the model was writing; the driver stopped it there. A call
#            the model had finished is returned instead, however late
public type Event(kind: String, text: String, tool: String, args: String)

# The driver's own errors. `kind` is one of AgentError's kinds.
public type AiError(kind: String, message: String)

# `open`'s answer: the session, or why there is none.
public type OpenReply(session: Int, error: Option(AiError))

# Basic prompting's request and answer (AI-D11), JSON through the driver's
# wire operation (driver.ai.on_wire_message, DRIVER_MSG_ROUTE_AI).
# `streaming`: the AI node sends the text's tokens to `reply_node`'s
# `channel` as it writes them (`send_chunk`), then answers as usual.
public type PromptRequest(model: String, text: String, streaming: Bool, reply_node: String, channel: Int)
public type PromptReply(text: String, error: Option(AiError))

sync fn heap_msg(s: String) -> String
    return s + ""

# A driver that isn't there, or answers outside the contract.
sync fn unavailable(agent: String, why: String) -> String
    return heap_msg("agent " + agent + ": no AI driver can serve it: " + why)

sync fn dispatch_failure(status: Int) -> String
    match status == 1
        true => return "no AI node runs it"
        false => ()
    match status == 2
        true => return "driver.ai has the wrong signature"
        false => return "driver.ai is not public"

sync fn close_session(session: Int) -> ()
    Int: status = 0
    Int: ignored = leo_ai_driver_close(session, &status)
    return ()

# The next event of `session`, or the reason there is none.
fn next_event(agent: String, session: Int, deadline: Int) -> Event
    Int: status = 0
    String: text = leo_ai_driver_next(session, deadline, &status)
    match status == 0
        false =>
            raise LLMNodeNotAvailable(unavailable(agent, dispatch_failure(status)))
        true => ()
    match Event.deserialize_json_string(text)
        Ok(ev: Event) => return ev
        Err(e: JsonError) =>
            raise LLMNodeNotAvailable(unavailable(agent, "driver.ai.next answered " + text))

# Hands an outcome back to the model. "" when it went in, else the
# driver's AiError as JSON.
fn feed_outcome(session: Int, tool: String, out: ToolOutcome) -> String
    Int: status = 0
    String: err = leo_ai_driver_feed(session, tool, out.json, out.kind == "retry", &status)
    match status == 0
        false => return AiError("budget", dispatch_failure(status)).serialize_json()
        true => return err

fn driver_error(agent: String, text: String) -> AgentError
    match AiError.deserialize_json_string(text)
        Ok(e: AiError) => return AgentError(e.kind, "agent " + agent + ": " + e.message)
        Err(e: JsonError) =>
            raise LLMNodeNotAvailable(unavailable(agent, "driver.ai.feed answered " + text))

# How often a call waiting for a free place on its model asks again.
const Int: FULL_RETRY_MS = 20

# A session for the call. A driver with no free place for one now (each of
# its model's sequences holding a conversation: kind node_full) is asked
# again until one frees, until the call's deadline, then kind timeout: an
# agent call waits on a busy AI node as any distributed call does
# (docs/agent-design.md §6 point 7), and node_full is `keep alive`'s alone
# (the AI node's table of persistent agents is full, AI-D16).
fn open_session(spec: AgentSpec, context: String, task: String, streaming: Bool, deadline: Int) -> Result(Int)
    SessionSpec: s = SessionSpec(spec.name, spec.model, spec.instructions, context, task, spec.tools, spec.result, spec.parallel_calls, spec.max_tokens, streaming)
    String: text = s.serialize_json()
    loop
        match open_once(spec, text)
            Ok(id: Int) => return Ok(id)
            Err(e: AgentError) =>
                match e.kind == "node_full"
                    false => return Err(e)
                    true => ()
                match leo_ai_clock_millis() > deadline
                    true => return Err(timed_out(spec, "no free place on model " + spec.model))
                    false => ()
        leo_ai_wait_millis(FULL_RETRY_MS)
    return Err(AgentError("internal", "agent " + spec.name + ": the open loop ended"))

# The deadline of a call of `spec` starting now (docs/agent-design.md §6
# point 7): one for the whole call, the wait for a free place on the
# model, each generation and each step included. A persistent agent's
# prompt counts from its queueing (runtime/ai_agents.c). A lost call
# started again elsewhere starts a fresh one (AI-D12).
public sync fn deadline_of(spec: AgentSpec) -> Int
    return leo_ai_clock_millis() + spec.timeout_ms

fn timed_out(spec: AgentSpec, why: String) -> AgentError
    return AgentError("timeout", "agent " + spec.name + ": no answer within " + (spec.timeout_ms as String) + " ms (" + why + ")")

fn open_once(spec: AgentSpec, text: String) -> Result(Int)
    Int: status = 0
    String: reply = leo_ai_driver_open(text, &status)
    match status == 0
        false =>
            raise LLMNodeNotAvailable(unavailable(spec.name, dispatch_failure(status)))
        true => ()
    match OpenReply.deserialize_json_string(reply)
        Err(e: JsonError) =>
            raise LLMNodeNotAvailable(unavailable(spec.name, "driver.ai.open answered " + reply))
        Ok(r: OpenReply) =>
            match r.error
                Some(err: AiError) => return Err(AgentError(err.kind, "agent " + spec.name + ": " + err.message))
                None => return Ok(r.session)

# Whether some node can run `agent` (its qualified name): "" when this
# node or an AI peer announced it, else the not_announced message (AI
# nodes exist, none runs it). Raises LLMNodeNotAvailable when no AI node is
# known at all (AI-D9). Each agent's own function checks this first, on
# the caller's node, before its call is routed (compiler/src/agent_lower.rs).
public sync fn reach(agent: String) -> String
    Int: r = leo_ai_reach(agent)
    match r == 1
        true =>
            raise LLMNodeNotAvailable(heap_msg("agent " + agent + ": no AI node has joined the cluster"))
        false => ()
    match r == 2
        true => return "no AI node runs agent " + agent
        false => return ""

# One generation, with no agent and no tools (AI-D11): the text `model_name`
# writes for `text`, on an AI node that announced that model (this one, if
# it runs it). Raises LLMNodeNotAvailable when no AI node is known, or when
# every one running the model failed; Err of kind not_announced when AI
# nodes exist but none runs the model. Generating changes nothing outside
# the node, so a call that fails on one AI node starts again on the next
# (AI-D12).
public local fn prompt(text: String, model_name: String) -> Result(String)
    match prompt_waiting(model_name, PromptRequest(model_name, text, false, "", 0), 0)
        Ok(t: String) => return Ok(t)
        Err(e: AgentError) =>
            match e.kind == "unavailable"
                true =>
                    raise LLMNodeNotAvailable(heap_msg(e.message))
                false => return Err(AgentError(e.kind, e.message))

# `prompt_route`, asked again while the AI node has no free place for the
# prompt (kind node_full, every sequence of the model holding a
# conversation), for at most DEFAULT_TIMEOUT_MS, then kind timeout: as an
# agent call does (open_session). No token was sent before node_full, so
# asking again is safe for a streaming prompt too.
fn prompt_waiting(model_name: String, request: PromptRequest, channel: Int) -> Result(String)
    Int: started = leo_ai_clock_millis()
    loop
        match prompt_route(model_name, request, channel)
            Ok(t: String) => return Ok(t)
            Err(e: AgentError) =>
                match e.kind == "node_full"
                    false => return Err(e)
                    true => ()
                match leo_ai_clock_millis() - started > DEFAULT_TIMEOUT_MS
                    true =>
                        return Err(AgentError("timeout", "model " + model_name + ": no free place within "
                                              + (DEFAULT_TIMEOUT_MS as String) + " ms (" + e.message + ")"))
                    false => ()
        leo_ai_wait_millis(FULL_RETRY_MS)
    return Err(AgentError("internal", "model " + model_name + ": the prompt loop ended"))

# Basic prompting's routing, never raising: Err of kind "unavailable" where
# `prompt` raises LLMNodeNotAvailable. With a `channel` (a streaming
# prompt), a failure after the first token isn't tried again on the next
# node: node_lost (§6 point 4).
fn prompt_route(model_name: String, request: PromptRequest, channel: Int) -> Result(String)
    Array(Byte): req = core.bytes.from_string(request.serialize_json())
    match cluster.state.self_runs_model(model_name)
        true =>
            Int: status = 0
            Array(Byte): local_out = Remote.leo_task_invoke("driver.ai.on_wire_message", req, &status)
            return prompt_reply(model_name, local_out)
        false => ()
    Array(String): peers = cluster.state.peers_running_model(model_name)
    match peers.len() == 0
        true =>
            match cluster.state.any_ai_peer()
                true => return Err(AgentError("not_announced", "no AI node runs model " + model_name))
                false => return Err(AgentError("unavailable", "model " + model_name + ": no AI node has joined the cluster"))
        false => ()
    # Round robin among the nodes running it.
    Int: first = leo_ai_clock_millis() % peers.len()
    Int: i = 0
    loop
        match i >= peers.len()
            true => break
            false => ()
        String: peer = peers[(first + i) % peers.len()]
        match cluster.scheduler.driver_call(peer, cluster.protocol.DRIVER_MSG_ROUTE_AI, req)
            Ok(out: Array(Byte)) => return prompt_reply(model_name, out)
            Err(_) => ()
        match channel != 0
            true =>
                match leo_ai_channel_received(channel) > 0
                    true => return Err(lost_error("model " + model_name, channel))
                    false => ()
            false => ()
        i = i + 1
    return Err(AgentError("unavailable", "model " + model_name + ": every AI node running it failed"))

fn prompt_reply(model_name: String, out: Array(Byte)) -> Result(String)
    match PromptReply.deserialize_json_string(core.bytes.to_string(out))
        Err(e: JsonError) =>
            return Err(AgentError("unavailable", "model " + model_name + ": the AI node answered outside the contract"))
        Ok(r: PromptReply) =>
            match r.error
                Some(err: AiError) => return Err(AgentError(err.kind, "model " + model_name + ": " + err.message))
                None => return Ok(r.text)

# Basic prompting's streaming form (AI-D14): the generation's text as a
# stream of `Ok(token)`, then an `Err(AgentError)` if it failed, then the
# stream's close. Raises LLMNodeNotAvailable when no AI node is known.
public fn prompt_tokens(text: String, model_name: String) -> Stream(Result(String))
    match cluster.state.self_runs_model(model_name) or cluster.state.any_ai_peer()
        false =>
            raise LLMNodeNotAvailable(heap_msg("model " + model_name + ": no AI node has joined the cluster"))
        true => ()
    Int: ch = leo_ai_channel_open()
    String: me = self_node()
    stream s(Result(String))
        Promise(Result(String)): p = prompt_streaming(text, model_name, me, ch)
        loop
            match next_token(ch)
                None => break
                Some(t: String) =>
                    push Ok(t)
        match p.await()
            Ok(r: Result(String)) =>
                match r
                    Ok(all: String) => ()
                    Err(e: AgentError) =>
                        match e.kind == "unavailable"
                            true =>
                                push Err(lost_error("model " + model_name, ch))
                            false =>
                                push Err(AgentError(e.kind, e.message))
            Err(f) =>
                push Err(lost_error("model " + model_name, ch))
        leo_ai_channel_close(ch)
        close
    *(): primed = leo_stream_prime_cursor(s)
    s.start
    return s

# The streaming prompt itself, beside the stream that reads its tokens; it
# never raises, so it always ends the channel.
future fn prompt_streaming(text: String, model_name: String, me: String, ch: Int) -> Result(String)
    Result(String): r = prompt_waiting(model_name, PromptRequest(model_name, text, true, me, ch), ch)
    leo_ai_channel_end(ch)
    return r

# Waits until some node runs `agent`, for at most `timeout_ms`: true when
# one does. A node's run() starts before it has joined the cluster, so a
# program that calls an agent first thing waits for an AI node this way.
public sync fn wait_for(agent: String, timeout_ms: Int) -> Bool
    Int: started = os.time.monotonic_millis()
    loop
        match leo_ai_reach(agent) == 0
            true => return true
            false => ()
        match os.time.monotonic_millis() - started > timeout_ms
            true => return false
            false => ()
        os.time.sleep_millis(50)
    return false

# The loop of §2.4. `dispatch(tool, args_json)` is the agent's typed
# dispatcher, with the agent's parameters captured. Returns the result's
# JSON, which the agent's function decodes into its result type.
public local fn run(spec: AgentSpec, context: String, task: String, dispatch: fn(String, String) -> ToolOutcome) -> Result(String)
    Int: deadline = deadline_of(spec)
    Int: session = 0
    match open(spec, context, task, false, deadline)
        Ok(s: Int) =>
            session = s
        Err(e: AgentError) => return Err(e)
    match drive(spec, session, deadline, dispatch)
        Ok(json: String) =>
            finish(session)
            return Ok(json)
        Err(e: AgentError) =>
            finish(session)
            return Err(e)

# Opens a session: the preamble, `init`'s context, and the first task;
# `streaming` asks for `token` events (`drive_tokens`); `deadline` is the
# call's (`deadline_of`).
public local fn open(spec: AgentSpec, context: String, task: String, streaming: Bool, deadline: Int) -> Result(Int)
    return open_session(spec, context, task, streaming, deadline)

# Frees a session's place in the driver (its KV sequence).
public sync fn finish(session: Int) -> ()
    close_session(session)
    return ()

sync fn ignore_token(text: String) -> ()
    return ()

# The loop, on an open session, until the result or an error; the session
# stays open either way (a persistent agent's next turn continues it).
# `deadline` (`deadline_of`) is checked between steps here, and by the
# driver while the model writes; no tool starts after it, and none
# running is stopped (decision 22): the agent stops itself.
public local fn drive(spec: AgentSpec, session: Int, deadline: Int, dispatch: fn(String, String) -> ToolOutcome) -> Result(String)
    return drive_tokens(spec, session, deadline, dispatch, ignore_token)

# `drive`, handing each `token` event's text to `on_token` as it comes
# (AI-D14): a streaming session's answer, piece by piece. A token is not a
# step.
public local fn drive_tokens(spec: AgentSpec, session: Int, deadline: Int, dispatch: fn(String, String) -> ToolOutcome, on_token: fn(String) -> ()) -> Result(String)
    Int: steps = 0
    # The tools that answered, in order, for the trail of an interrupted
    # step (F2).
    Array(String): done = []
    loop
        Event: ev = next_event(spec.name, session, deadline)
        match ev.kind == "stop"
            true =>
                String: kind = "budget"
                match ev.tool == ""
                    false =>
                        kind = ev.tool
                    true => ()
                return Err(AgentError(kind, "agent " + spec.name + ": " + ev.text))
            false => ()
        match ev.kind == "timeout"
            true => return Err(timed_out(spec, "the model was still writing"))
            false => ()
        match ev.kind == "token"
            true => on_token(ev.text)
            false => ()
        match ev.kind == "call"
            true =>
                steps = steps + 1
                match steps > spec.max_steps
                    true =>
                        return Err(AgentError("max_steps", "agent " + spec.name + ": "
                                              + (spec.max_steps as String) + " steps without an answer"))
                    false => ()
                # The result variable is no tool: no step to journal.
                Bool: is_tool = ev.tool != spec.result.name
                # No tool starts after the deadline; a finished answer is
                # taken however late.
                match is_tool and leo_ai_clock_millis() > deadline
                    true => return Err(timed_out(spec, "the deadline passed before tool " + ev.tool + " could start"))
                    false => ()
                # Written ahead, and waited for (F4 point 1): a refused
                # step is never run (F5). The agent stops as if the step
                # was interrupted: its caller has decided without it.
                match is_tool and leo_ai_journal_step(steps, ev.tool, 1, "") == false
                    true => return Err(AgentError("interrupted", step_trail(done, ev.tool, "")))
                    false => ()
                ToolOutcome: out = dispatch(ev.tool, ev.args)
                match out.kind == "result"
                    true => return Ok(out.json)
                    false => ()
                match out.kind == "interrupted"
                    true => return Err(AgentError("interrupted", step_trail(done, ev.tool, out.json)))
                    false => ()
                match is_tool
                    true =>
                        Bool: kept = leo_ai_journal_step(steps, ev.tool, 2, out.json)
                    false => ()
                done.append(ev.tool)
                match out.kind == "bail"
                    true => return Err(AgentError("tool_failed", out.json))
                    false => ()
                String: err = feed_outcome(session, ev.tool, out)
                match err == ""
                    false => return Err(driver_error(spec.name, err))
                    true => ()
            false => ()
        # Checked between steps too: the agent stops itself, the runtime
        # stops no running code (§2.4 point 5).
        match leo_ai_clock_millis() > deadline
            true =>
                match ev.kind == "token"
                    true => return Err(timed_out(spec, "the model was still writing"))
                    false => return Err(timed_out(spec, "after tool " + ev.tool))
            false => ()
    return Err(AgentError("internal", "agent " + spec.name + ": the loop ended"))

# ── Interrupted steps (docs/agent-design.md F2, F4 point 5) ─────────────────
#
# A trail is the runtime's text form (runtime/outcome.c, core.fault): one
# line per step, `<depth>\t<state>\t<occurrence>\t<name>`, parents first.
# An agent's trail has the agent at depth 0 and its steps at depth 1, each
# named by its tool:
#
#     Support                        lost
#     ├─ status                      done
#     └─ refund                      lost      ← where it stopped
#
# with what the lost tool's own outcome knew below it.

# How many times `tool` is in `tools`.
sync fn count_of(tools: Array(String), tool: String) -> Int
    Int: n = 0
    Int: i = 0
    loop
        match i >= tools.len()
            true => break
            false => ()
        match tools.get(i) == tool
            true =>
                n = n + 1
            false => ()
        i = i + 1
    return n

sync fn trail_line(depth: Int, state: String, occurrence: Int, name: String) -> String
    return (depth as String) + "\t" + state + "\t" + (occurrence as String) + "\t" + name + "\n"

# The steps of an agent whose step `tool` was interrupted after the tools
# in `done` answered: depth 1 and below, without the agent's own line.
# `lost` is the tool's outcome trail: its first line becomes the step (its
# state, the tool's name), the rest goes one level deeper.
sync fn step_trail(done: Array(String), tool: String, lost: String) -> String
    String: out = ""
    Array(String): seen = []
    Int: i = 0
    loop
        match i >= done.len()
            true => break
            false => ()
        String: t = done.get(i)
        out = out + trail_line(1, "done", count_of(seen, t) + 1, t)
        seen.append(t)
        i = i + 1
    Array(String): rows = core.strings.split(lost, "\n")
    Bool: first = true
    Int: j = 0
    loop
        match j >= rows.len()
            true => break
            false => ()
        Array(String): f = core.strings.split(rows.get(j), "\t")
        match f.len() == 4
            false => ()
            true =>
                match first
                    true =>
                        out = out + trail_line(1, f.get(1), count_of(seen, tool) + 1, tool)
                        first = false
                    false =>
                        Int: d = (f.get(0) as Int) otherwise 0
                        Int: occ = (f.get(2) as Int) otherwise 1
                        out = out + trail_line(d + 1, f.get(1), occ, f.get(3))
        j = j + 1
    match first
        true =>
            out = out + trail_line(1, "lost", count_of(seen, tool) + 1, tool)
        false => ()
    return out

# The trail of agent `agent` (its qualified name) whose steps are `steps`.
public sync fn agent_trail(agent: String, steps: String) -> String
    return trail_line(0, "lost", 1, agent) + steps

# `trail`, its root renamed `agent`: the outcome of the routed function an
# agent runs as (`A__run`), given back as the agent's own.
public sync fn reroot(agent: String, trail: String) -> String
    Array(String): rows = core.strings.split(trail, "\n")
    match rows.len() == 0
        true => return agent_trail(agent, "")
        false => ()
    Array(String): f = core.strings.split(rows.get(0), "\t")
    match f.len() == 4
        false => return agent_trail(agent, trail)
        true => ()
    String: out = trail_line(0, f.get(1), 1, agent)
    Int: j = 1
    loop
        match j >= rows.len()
            true => break
            false => ()
        match rows.get(j) == ""
            true => ()
            false =>
                out = out + rows.get(j) + "\n"
        j = j + 1
    return out

# ── Streaming (§4.2, AI-D14) ─────────────────────────────────────────────────

# One token of a streaming call, from the AI node to the call's channel.
public type Chunk(channel: Int, text: String)

# This node's id, where a streaming call's tokens come back to.
public sync fn self_node() -> String
    return cluster.scheduler.self_id()

# Serves DRIVER_MSG_ROUTE_AI_CHUNK: a token into its channel.
public sync fn on_chunk(payload: Array(Byte)) -> Array(Byte)
    match Chunk.deserialize_json_string(core.bytes.to_string(payload))
        Ok(c: Chunk) =>
            Bool: put = leo_ai_channel_put(c.channel, c.text)
        Err(e: JsonError) => ()
    return []

# Sends a token back to `node`, into its `channel`: here directly when it
# is this node. Each send waits for its answer, so tokens arrive in order.
public sync fn send_chunk(node: String, channel: Int, text: String) -> ()
    match node == cluster.scheduler.self_id()
        true =>
            Bool: put = leo_ai_channel_put(channel, text)
        false =>
            Array(Byte): msg = core.bytes.from_string(Chunk(channel, text).serialize_json())
            match cluster.scheduler.driver_call(node, cluster.protocol.DRIVER_MSG_ROUTE_AI_CHUNK, msg)
                Ok(out: Array(Byte)) => ()
                Err(_) => ()
    return ()

# The next token of `channel`, or None when the call has ended and every
# token was taken.
public sync fn next_token(channel: Int) -> Option(String)
    Bool: ended = false
    String: t = leo_ai_channel_next(channel, &ended)
    match ended
        true => return None
        false => return Some(t)

# The last element of a stream whose call failed without an AgentError (it
# raised: its AI node was lost, or none was left): node_lost once a token
# had come, since no other node can write the same answer (§6 point 4).
public sync fn lost_error(agent: String, channel: Int) -> AgentError
    Int: n = leo_ai_channel_received(channel)
    match n > 0
        true => return AgentError("node_lost", heap_msg(agent + ": the AI node was lost after " + (n as String) + " tokens"))
        false => return AgentError("node_lost", heap_msg(agent + ": no AI node could finish the call"))

# ── Persistent agents (§4.3) ─────────────────────────────────────────────────

# A new user turn on an open session: a `prompt`'s text and its context
# values, as a JSON array (AI-D17), and whether the turn streams its String
# result's text as `token` events (`prompt_tokens`, AI-D14). Then `drive`
# runs the turn.
public local fn say(agent: String, session: Int, text: String, values_json: String, streaming: Bool) -> Result(Int)
    Int: status = 0
    String: err = leo_ai_driver_say(session, text, values_json, streaming, &status)
    match status == 0
        false =>
            raise LLMNodeNotAvailable(unavailable(agent, dispatch_failure(status)))
        true => ()
    match err == ""
        true => return Ok(session)
        false => return Err(driver_error(agent, err))

# Where the conversation of `session` is now, for `rewind`.
public sync fn mark(session: Int) -> Int
    Int: status = 0
    return leo_ai_driver_mark(session, &status)

# Cuts the conversation of `session` back to `at`, a `mark` (AI-D17).
public sync fn rewind(session: Int, at: Int) -> ()
    Int: status = 0
    String: ignored = leo_ai_driver_rewind(session, at, &status)
    return ()

# What a turn of a persistent agent's record answers the runtime's agent
# table: the result's JSON, or the agent's error.
public type TurnReply(ok: Bool, json: String, kind: String, message: String)

public sync fn reply_ok(json: String) -> String
    return TurnReply(true, json, "", "").serialize_json()

public sync fn reply_err(e: AgentError) -> String
    return TurnReply(false, "", e.kind, e.message).serialize_json()

# A record's state and conversation before a turn, for its rollback.
public type Saved(state: String, mark: Int)

# The runtime's answer to a persistent agent's call (`status` from
# leo_ai_agent_keep/prompt): 0 the reply, 2 an AgentError as JSON, else
# this node is no AI node, so the AI node the handle names was lost or
# never ran it: LLMNodeNotAvailable (AI-D18).
public sync fn agent_reply(agent: String, reply: String, status: Int) -> Result(String)
    match status == 0
        true => ()
        false =>
            match status == 2
                true =>
                    match AgentError.deserialize_json_string(reply)
                        Ok(e: AgentError) => return Err(AgentError(e.kind, e.message))
                        Err(j: JsonError) => return Err(AgentError("internal", "agent " + agent + ": " + reply))
                false =>
                    raise LLMNodeNotAvailable(heap_msg("agent " + agent + ": the AI node holding it is not available"))
    return Ok(reply)

# A turn's reply decoded: the result's JSON, or the agent's error.
public sync fn turn_result(agent: String, reply: String) -> Result(String)
    match TurnReply.deserialize_json_string(reply)
        Err(j: JsonError) => return Err(AgentError("internal", "agent " + agent + ": " + reply))
        Ok(t: TurnReply) =>
            match t.ok
                true => return Ok(t.json)
                false => return Err(AgentError(t.kind, t.message))

# The next call routed by the scheduler goes to `node` only: a persistent
# agent's prompt and close go to the AI node holding it (AI-D16).
public sync fn pin(node: String) -> ()
    leo_ai_pin(node)
    return ()

# What is wrong with a call's arguments before they are decoded, "" when
# nothing: a call's arguments are a JSON object (§3.4 P8.2). Used by the
# generated dispatcher, so that the model reads this rather than a codec
# message naming a type it never saw.
public sync fn args_problem(args_json: String) -> String
    match core.json.parse(args_json)
        Err(e) => return "the arguments are not JSON"
        Ok(v: JsonValue) =>
            match v.is_object()
                true => return ""
                false => return "the arguments are not a JSON object"
