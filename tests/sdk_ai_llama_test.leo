# sdk_ai_llama_test.leo — ai.llama, what the two llama.cpp drivers share
# (docs/ai-http-driver-design.md HD-7): the grammar, the preamble, how a call
# is recognized and streamed, and the settings helpers. These cover both
# drivers; the in-process one's own tests (tests/run_llama_driver_test.sh)
# check them end to end, and compared byte for byte the grammars and prompts
# before and after the code moved here.
module tests.sdk_ai_llama_test

import core.testing
import core.json
import core.strings
import ai.core
import ai.llama

const String: STATUS_SCHEMA = "{\"type\":\"object\",\"properties\":{\"order_id\":{\"type\":\"integer\"}},\"required\":[\"order_id\"]}"
const String: ANSWER_SCHEMA = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"escalate\":{\"type\":\"boolean\"}},\"required\":[\"text\",\"escalate\"]}"

fn spec_with(context: String) -> SessionSpec
    Array(ToolSpec): tools = [ToolSpec("status", "The status of an order.", STATUS_SCHEMA)]
    ToolSpec: result = ToolSpec("answer", "An answer.", ANSWER_SCHEMA)
    return SessionSpec("app.Support", "m", "Help with orders.", context, "Where is order 42?", tools, result, false, 4096, false)

# A field of a JSON text, or "" when it doesn't parse.
fn field(text: String, key: String) -> String
    match core.json.parse(text)
        Ok(v: JsonValue) => return ai.llama.text_of(v, key, "")
        Err(e) => return ""

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── The grammar ──────────────────────────────────────────────────────
    String: g = ai.llama.grammar([ToolSpec("status", "The status of an order.", STATUS_SCHEMA)], ToolSpec("answer", "An answer.", ANSWER_SCHEMA))
    t.assert_true("grammar: the root names both tools' rules", core.strings.contains(g, "root ::= \"{\" ws \"\\\"tool\\\"\" ws \":\" ws ( r1 | r3 ) ws \"}\"\n"))
    t.assert_true("grammar: an Int argument is an integer", core.strings.contains(g, "r0 ::= \"{\" ws \"\\\"order_id\\\"\" ws \":\" ws integer ws \"}\"\n"))
    t.assert_true("grammar: a tool's name and its arguments are one rule", core.strings.contains(g, "r1 ::= \"\\\"status\\\"\" ws \",\" ws \"\\\"args\\\"\" ws \":\" ws r0\n"))
    t.assert_true("grammar: the result's fields in declared order", core.strings.contains(g, "\\\"text\\\"\" ws \":\" ws string ws \",\" ws \"\\\"escalate\\\"\" ws \":\" ws boolean ws \"}\"\n"))
    t.assert_true("grammar: JSON's own rules come with it", core.strings.contains(g, "ws ::= [ \\t\\n]{0,4}\n"))
    t.assert_eq_string("grammar: the same input, the same text", ai.llama.grammar([ToolSpec("status", "The status of an order.", STATUS_SCHEMA)], ToolSpec("answer", "An answer.", ANSWER_SCHEMA)), g)

    # ── An agent with no tools: the result's object itself ──────────────────
    Array(ToolSpec): no_tools = []
    ToolSpec: answer = ToolSpec("answer", "An answer.", ANSWER_SCHEMA)
    String: dg = ai.llama.grammar(no_tools, answer)
    t.assert_true("direct grammar: the root is the result's rule", core.strings.starts_with(dg, "root ::= r0\nr0 ::= \"{\" ws \"\\\"text\\\"\" ws"))
    t.assert_false("direct grammar: no wrapper", core.strings.contains(dg, "\\\"tool\\\""))
    String: dm = ai.llama.first_message(SessionSpec("app.Tag", "m", "Tag it.", "", "The task.", no_tools, answer, false, 4096, false))
    t.assert_true("direct first_message: the result and its schema", core.strings.contains(dm, "The result, \"answer\": An answer.\n  JSON Schema: " + ANSWER_SCHEMA + "\n"))
    t.assert_false("direct first_message: no tools, no call", core.strings.contains(dm, "tool"))
    t.assert_true("direct first_message: the task ends it", core.strings.ends_with(dm, "The task."))
    String: de = ai.llama.turn_event("{\"tool\":\"x\",\"args\":1}", "answer", true)
    t.assert_eq_string("turn_event, direct: a call of the result, whatever its fields are called", field(de, "tool"), "answer")
    t.assert_eq_string("turn_event, direct: the object is its arguments", field(de, "args"), "{\"tool\":\"x\",\"args\":1}")
    t.assert_eq_string("turn_event, direct: not JSON is a stop", field(ai.llama.turn_event("hello", "answer", true), "kind"), "stop")
    t.assert_eq_string("turn_event, with tools: the call it names", field(ai.llama.turn_event("{\"tool\":\"status\",\"args\":{}}", "answer", false), "tool"), "status")
    match ai.llama.result_text("{\"reply\": \"Boats fl", "reply", true)
        Some(txt: String) => t.assert_eq_string("result_text, direct: the text so far", txt, "Boats fl")
        None => t.assert_true("result_text, direct: the text so far", false)
    match ai.llama.result_text("{\"reply\": ", "reply", true)
        Some(txt: String) => t.assert_true("result_text, direct: before the opening quote, nothing", false)
        None => t.assert_true("result_text, direct: before the opening quote, nothing", true)

    # ── The preamble and a fed result ────────────────────────────────────
    String: first = ai.llama.first_message(spec_with(""))
    t.assert_true("first_message: the instructions open it", core.strings.starts_with(first, "Help with orders.\n\nTools:\n- status: The status of an order.\n  arguments (JSON Schema): " + STATUS_SCHEMA + "\n"))
    t.assert_true("first_message: the result is described like a tool", core.strings.contains(first, "- answer: An answer.\n  arguments (JSON Schema): " + ANSWER_SCHEMA + "\n"))
    t.assert_true("first_message: the output contract names the result", core.strings.contains(first, "to call a tool. When you are done, call \"answer\""))
    t.assert_true("first_message: the task ends it", core.strings.ends_with(first, "Where is order 42?"))
    t.assert_false("first_message: no context, no Context line", core.strings.contains(first, "Context:"))
    t.assert_true("first_message: a context goes before the task", core.strings.contains(ai.llama.first_message(spec_with("Customer 7")), "Context: Customer 7\n\nWhere is order 42?"))
    t.assert_eq_string("fed_message: a result", ai.llama.fed_message("status", "\"shipped\"", false), "status returned: \"shipped\"")
    t.assert_eq_string("fed_message: a failure", ai.llama.fed_message("status", "no order 7", true), "status failed: no order 7")

    # ── Where a call ends ────────────────────────────────────────────────
    t.assert_eq_int("object_end: nothing yet", ai.llama.object_end(""), -1)
    t.assert_eq_int("object_end: a complete object", ai.llama.object_end("{\"a\":1}"), 7)
    t.assert_eq_int("object_end: an incomplete one", ai.llama.object_end("{\"a\":"), -1)
    t.assert_eq_int("object_end: nested, with text after it", ai.llama.object_end("  {\"a\":{\"b\":2}} and more"), 15)
    t.assert_eq_int("object_end: a brace inside a string is not one", ai.llama.object_end("{\"a\":\"}\"}"), 9)
    t.assert_eq_int("object_end: an escaped quote does not end a string", ai.llama.object_end("{\"a\":\"\\\"\"}"), 10)
    t.assert_eq_int("object_end: text before the object is skipped", ai.llama.object_end("Sure! {\"tool\":\"x\"}"), 18)

    # ── The event a call becomes ─────────────────────────────────────────
    String: ev = ai.llama.call_event("{\"tool\":\"status\",\"args\":{\"order_id\":42}}")
    t.assert_eq_string("call_event: kind", field(ev, "kind"), "call")
    t.assert_eq_string("call_event: the tool", field(ev, "tool"), "status")
    t.assert_eq_string("call_event: the arguments, as JSON text", field(ev, "args"), "{\"order_id\":42}")
    t.assert_eq_string("call_event: no arguments is {}", field(ai.llama.call_event("{\"tool\":\"ping\"}"), "args"), "{}")
    t.assert_eq_string("call_event: not JSON is a stop", field(ai.llama.call_event("hello"), "kind"), "stop")
    t.assert_eq_string("call_event: no tool is a stop", field(ai.llama.call_event("{\"args\":{}}"), "kind"), "stop")
    t.assert_eq_string("stop: kind", field(ai.llama.stop("why"), "kind"), "stop")
    t.assert_eq_string("stop: the reason", field(ai.llama.stop("why"), "text"), "why")

    # ── A String result's text as it is written ──────────────────────────
    String: head = "{\"tool\": \"reply\", \"args\": {\"reply\": "
    match ai.llama.result_text(head, "reply", false)
        Some(s: String) => t.assert_true("result_text: before the opening quote, nothing", false)
        None => t.assert_true("result_text: before the opening quote, nothing", true)
    match ai.llama.result_text(head + "\"Boats", "reply", false)
        Some(s: String) => t.assert_eq_string("result_text: the text so far", s, "Boats")
        None => t.assert_true("result_text: the text so far", false)
    match ai.llama.result_text(head + "\"Boats \\\"float\\\".\"}}", "reply", false)
        Some(s: String) => t.assert_eq_string("result_text: a complete string, escapes decoded", s, "Boats \"float\".")
        None => t.assert_true("result_text: a complete string, escapes decoded", false)
    match ai.llama.result_text(head + "\"ab\\", "reply", false)
        Some(s: String) => t.assert_eq_string("result_text: a half-written escape waits", s, "ab")
        None => t.assert_true("result_text: a half-written escape waits", false)
    match ai.llama.result_text("{\"tool\": \"other\", \"args\": {\"reply\": \"x", "reply", false)
        Some(s: String) => t.assert_true("result_text: another tool's call is not the result", false)
        None => t.assert_true("result_text: another tool's call is not the result", true)

    # ── Settings helpers ─────────────────────────────────────────────────
    match core.json.parse("{\"a\":\"x\",\"n\":7,\"f\":1.5,\"big\":1e30}")
        Ok(v: JsonValue) =>
            t.assert_eq_string("text_of: a string", ai.llama.text_of(v, "a", "d"), "x")
            t.assert_eq_string("text_of: missing is the default", ai.llama.text_of(v, "zz", "d"), "d")
            t.assert_eq_string("text_of: a number is the default", ai.llama.text_of(v, "n", "d"), "d")
            t.assert_eq_int("int_of: an integer", ai.llama.int_of(v, "n", -1), 7)
            t.assert_eq_int("int_of: 1.5 is the default", ai.llama.int_of(v, "f", -1), -1)
            t.assert_eq_int("int_of: one that doesn't fit is the default", ai.llama.int_of(v, "big", -1), -1)
            t.assert_eq_float("float_of: a number", ai.llama.float_of(v, "f", 0.0), 1.5, 0.000001)
            t.assert_eq_float("float_of: a string is the default", ai.llama.float_of(v, "a", 9.0), 9.0, 0.000001)
        Err(e) => t.assert_true("the settings JSON parses", false)

    t.print_summary("ai.llama")
    return t.failed
