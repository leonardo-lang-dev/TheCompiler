# ai.llama — what two llama.cpp drivers share (docs/ai-http-driver-design.md
# HD-7): everything about a model's calls that does not depend on how the
# model is run. The in-process driver (runtime/ai-driver-src/ai.leo, over
# libllama) and the one over HTTP to a `llama-server` (0.6.1) build the same
# preamble, constrain a turn with the same grammar and recognize a call with
# the same code, so they cannot disagree and a fix lands in both.
#
#   - the grammar (§2.2): `grammar(tools, result)`, GBNF built from the
#     tools' JSON Schemas;
#   - the prompt (§2.3): `first_message(spec)`, the preamble and the task,
#     and `fed_message(...)`, a tool's result put back;
#   - recognizing a call (§2.4): `object_end`, `turn_event`, `stop`, and
#     `result_text` for a streaming String result.
#
# What stays in a driver: its settings, its sessions, and how a turn is
# decoded (the shim, or an HTTP request), and the chat template when the
# model needs one rendered here (`render_gemma4`).
module ai.llama

import ai.core
import core.json
import core.bytes
import core.strings

# ── Settings: a JSON object's keys, with a default ───────────────────────────
#
# Both drivers read their settings file the same way.

public sync fn text_of(v: JsonValue, key: String, default: String) -> String
    match v.get(key)
        None => return default
        Some(x: JsonValue) =>
            match x.as_string()
                Some(s: String) => return s
                None => return default

public sync fn int_of(v: JsonValue, key: String, default: Int) -> Int
    match v.get(key)
        None => return default
        Some(x: JsonValue) =>
            match x.is_number() and x.is_integral() and x.fits_int()
                true => return x.as_int()
                false => return default

public sync fn float_of(v: JsonValue, key: String, default: Float) -> Float
    match v.get(key)
        None => return default
        Some(x: JsonValue) =>
            match x.is_number()
                true => return x.as_number()
                false => return default

# ── The grammar (§2.2) ───────────────────────────────────────────────────────

# The rules every grammar shares: JSON's own, bounded whitespace (so a
# model can't fill its budget with blanks).
const String: BASE_RULES = "value ::= object | array | string | number | boolean | null\nobject ::= \"{\" ws ( string ws \":\" ws value ( ws \",\" ws string ws \":\" ws value )* )? ws \"}\"\narray ::= \"[\" ws ( value ( ws \",\" ws value )* )? ws \"]\"\nstring ::= \"\\\"\" ( [^\"\\\\\\x00-\\x1f] | \"\\\\\" ( [\"\\\\/bfnrt] | \"u\" [0-9a-fA-F]{4} ) )* \"\\\"\"\nnumber ::= integer ( \".\" [0-9]+ )? ( [eE] [-+]? [0-9]+ )?\ninteger ::= \"-\"? ( \"0\" | [1-9] [0-9]{0,17} )\nboolean ::= \"true\" | \"false\"\nnull ::= \"null\"\nws ::= [ \\t\\n]{0,4}\n"

# Rules being written: the text so far and how many there are, so each
# gets a fresh name.
interface Rules
    String: text
    Int: count

    sync fn add(body: String) -> String
        String: name = "r" + (count as String)
        count = count + 1
        text = text + name + " ::= " + body + "\n"
        return name

    sync fn all() -> String
        return text

# A JSON string literal as a GBNF literal: `"name"` becomes `"\"name\""`.
sync fn lit_key(name: String) -> String
    return "\"\\\"" + name + "\\\"\""

# The GBNF expression a JSON Schema allows, the compiler's mapping (§2.2):
# integer, number, boolean, string, array (items), object (properties, in
# their declared order, every one written: an optional one may be null),
# anyOf, and anything else (`{}`) as any JSON value.
sync fn schema_rule(s: JsonValue, rules: Rules) -> String
    match s.get("anyOf")
        Some(alts: JsonValue) =>
            String: out = ""
            String: sep = ""
            Int: i = 0
            loop
                match alts.at(i)
                    None => break
                    Some(a: JsonValue) =>
                        out = out + sep + schema_rule(a, rules)
                        sep = " | "
                i = i + 1
            match out == ""
                true => return "value"
                false => return "( " + out + " )"
        None => ()
    String: t = text_of(s, "type", "")
    match t
        "integer" => return "integer"
        "number" => return "number"
        "boolean" => return "boolean"
        "string" => return "string"
        "null" => return "null"
        "array" =>
            String: item = "value"
            match s.get("items")
                Some(it: JsonValue) =>
                    item = schema_rule(it, rules)
                None => ()
            return rules.add("\"[\" ws ( " + item + " ( ws \",\" ws " + item + " )* )? ws \"]\"")
        "object" =>
            match s.get("properties")
                None => return "object"
                Some(props: JsonValue) =>
                    Array(String): keys = props.keys()
                    match keys.len() == 0
                        true => return rules.add("\"{\" ws \"}\"")
                        false => ()
                    String: body = "\"{\" ws "
                    Int: i = 0
                    loop
                        match i >= keys.len()
                            true => break
                            false => ()
                        match i > 0
                            true =>
                                body = body + " ws \",\" ws "
                            false => ()
                        String: value = "value"
                        match props.get(keys[i])
                            Some(p: JsonValue) =>
                                value = schema_rule(p, rules)
                            None => ()
                        body = body + lit_key(keys[i]) + " ws \":\" ws " + value
                        i = i + 1
                    return rules.add(body + " ws \"}\"")
        _ => return "value"

# An agent with no tools can write one thing only, its result. Its turn is
# the result's object itself, `{"text": ...}`: no `{"tool": ..., "args":
# ...}` around it, which would say nothing and cost some 15 tokens each
# time (§2.2). Its session remembers it: the text alone can't tell, a
# result may have a field called `tool`.
public sync fn is_direct(tools: Array(ToolSpec)) -> Bool
    return tools.len() == 0

# The grammar of one turn: exactly one call, `{"tool": <name>, "args":
# <its arguments>}`, a tool's name and its arguments one rule (§2.2); with
# no tools, the result's object (`is_direct`).
public sync fn grammar(tools: Array(ToolSpec), result: ToolSpec) -> String
    Rules: rules = Rules("", 0)
    match is_direct(tools)
        true =>
            String: root = "object"
            match core.json.parse(result.params_schema)
                Ok(schema: JsonValue) =>
                    root = schema_rule(schema, rules)
                Err(e) => ()
            return "root ::= " + root + "\n" + rules.all() + BASE_RULES
        false => ()
    Array(ToolSpec): all = []
    Int: i = 0
    loop
        match i >= tools.len()
            true => break
            false => ()
        all.append(tools[i])
        i = i + 1
    all.append(result)
    String: calls = ""
    String: sep = ""
    Int: j = 0
    loop
        match j >= all.len()
            true => break
            false => ()
        String: args = "object"
        match core.json.parse(all[j].params_schema)
            Ok(schema: JsonValue) =>
                args = schema_rule(schema, rules)
            Err(e) => ()
        String: call = rules.add(lit_key(all[j].name) + " ws \",\" ws " + lit_key("args") + " ws \":\" ws " + args)
        calls = calls + sep + call
        sep = " | "
        j = j + 1
    return "root ::= \"{\" ws " + lit_key("tool") + " ws \":\" ws ( " + calls + " ) ws \"}\"\n" + rules.all() + BASE_RULES

# ── The prompt (§2.3) ────────────────────────────────────────────────────────

public type Msg(role: String, content: String)

sync fn tool_line(t: ToolSpec, what: String) -> String
    String: d = t.description
    match d == ""
        true =>
            d = what
        false => ()
    return "- " + t.name + ": " + d + "\n  arguments (JSON Schema): " + t.params_schema + "\n"

# The first user message: the preamble, the init context, the task.
public sync fn first_message(spec: SessionSpec) -> String
    String: out = ""
    match spec.instructions == ""
        false =>
            out = spec.instructions + "\n\n"
        true => ()
    match is_direct(spec.tools)
        true =>
            out = out + "The result, \"" + spec.result.name + "\""
            match spec.result.description == ""
                false =>
                    out = out + ": " + spec.result.description
                true => ()
            out = out + "\n  JSON Schema: " + spec.result.params_schema + "\n\n"
            out = out + "Reply with exactly one JSON object that matches this schema: the result.\n\n"
            match spec.context == ""
                false =>
                    out = out + "Context: " + spec.context + "\n\n"
                true => ()
            return out + spec.task
        false => ()
    out = out + "Tools:\n"
    Int: i = 0
    loop
        match i >= spec.tools.len()
            true => break
            false => ()
        out = out + tool_line(spec.tools[i], "(no description)")
        i = i + 1
    out = out + tool_line(spec.result, "the result") + "\n"
    out = out + "Reply with exactly one JSON object, {\"tool\": <name>, \"args\": <arguments>}, to call a tool. When you are done, call \"" + spec.result.name + "\" with the result.\n\n"
    match spec.context == ""
        false =>
            out = out + "Context: " + spec.context + "\n\n"
        true => ()
    return out + spec.task

# A tool's outcome, as the model sees it: a user turn.
public sync fn fed_message(tool: String, result_json: String, failed: Bool) -> String
    match failed
        true => return tool + " failed: " + result_json
        false => return tool + " returned: " + result_json

# ── Recognizing a call (§2.4) ────────────────────────────────────────────────

# Where the first complete top-level JSON object of `text` ends (the index
# after its `}`), -1 while it isn't complete.
public sync fn object_end(text: String) -> Int
    Int: depth = 0
    Bool: in_str = false
    Bool: esc = false
    Bool: started = false
    Int: i = 0
    loop
        match i >= text.len()
            true => break
            false => ()
        Int: c = text.byte_at(i) as Int
        match in_str
            true =>
                match esc
                    true =>
                        esc = false
                    false =>
                        match c == 92
                            true =>
                                esc = true
                            false =>
                                match c == 34
                                    true =>
                                        in_str = false
                                    false => ()
            false =>
                match c == 34
                    true =>
                        in_str = true
                    false => ()
                match c == 123 or c == 91
                    true =>
                        depth = depth + 1
                        started = true
                    false => ()
                match c == 125 or c == 93
                    true =>
                        depth = depth - 1
                        match started and depth == 0
                            true => return i + 1
                            false => ()
                    false => ()
        i = i + 1
    return -1

public sync fn stop(text: String) -> String
    return Event("stop", text, "", "").serialize_json()

# The call a turn wrote, as the event `next` answers. A direct turn
# (`is_direct`) is the result's arguments: the event is a call of `result`.
public sync fn turn_event(text: String, result: String, direct: Bool) -> String
    match direct
        false => return call_event(text)
        true => ()
    match core.json.parse(text)
        Err(e) => return stop("the model wrote a result that isn't JSON: " + text)
        Ok(v: JsonValue) => return Event("call", "", result, core.json.stringify(v)).serialize_json()

# A call, `{"tool": ..., "args": ...}`, as an event.
public sync fn call_event(text: String) -> String
    match core.json.parse(text)
        Err(e) => return stop("the model wrote a call that isn't JSON: " + text)
        Ok(v: JsonValue) =>
            String: tool = text_of(v, "tool", "")
            match tool == ""
                true => return stop("the model wrote a call with no \"tool\": " + text)
                false => ()
            match v.get("args")
                None => return Event("call", "", tool, "{}").serialize_json()
                Some(a: JsonValue) => return Event("call", "", tool, core.json.stringify(a)).serialize_json()

# Skips JSON whitespace from `i`.
sync fn skip_ws(text: String, i: Int) -> Int
    Int: j = i
    loop
        match j >= text.len()
            true => break
            false => ()
        Int: c = text.byte_at(j) as Int
        match c == 32 or c == 9 or c == 10 or c == 13
            true =>
                j = j + 1
            false => break
    return j

# `text` from `i` starts with `want` after whitespace: the index after it,
# -1 if it doesn't (yet).
sync fn expect(text: String, i: Int, want: String) -> Int
    Int: j = skip_ws(text, i)
    match j + want.len() <= text.len() and text.substring(j, j + want.len()) == want
        true => return j + want.len()
        false => return -1

# The index after the `{"tool": "<result>", "args": ` a call of the result
# opens with, -1 while it isn't written (or is another tool's).
sync fn after_call_head(gen: String, result: String) -> Int
    Int: i = expect(gen, 0, "{")
    match i >= 0
        true =>
            i = expect(gen, i, "\"tool\"")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, ":")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, "\"" + result + "\"")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, ",")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, "\"args\"")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, ":")
        false => ()
    return i

# While the model writes the String result `{"tool": "<result>", "args":
# {"<result>": "...` (only `{"<result>": "...` in a direct session), the
# string's text so far, its escapes decoded (a streaming session's tokens,
# AI-D14); None before the string starts.
public sync fn result_text(gen: String, result: String, direct: Bool) -> Option(String)
    Int: i = 0
    match direct
        false =>
            i = after_call_head(gen, result)
        true => ()
    match i >= 0
        true =>
            i = expect(gen, i, "{")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, "\"" + result + "\"")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, ":")
        false => ()
    match i >= 0
        true =>
            i = expect(gen, i, "\"")
        false => ()
    match i < 0
        true => return None
        false => ()
    # The raw text up to the closing quote, or what there is; a trailing
    # escape still being written waits for its next token.
    Int: j = i
    Bool: esc = false
    Int: safe = i
    loop
        match j >= gen.len()
            true => break
            false => ()
        Int: c = gen.byte_at(j) as Int
        match esc
            true =>
                esc = false
                match c == 117
                    true =>
                        match j + 5 <= gen.len()
                            true =>
                                j = j + 4
                                safe = j + 1
                            false => break
                    false =>
                        safe = j + 1
            false =>
                match c == 92
                    true =>
                        esc = true
                    false =>
                        match c == 34
                            true => break
                            false =>
                                safe = j + 1
        j = j + 1
    match core.json.parse("\"" + gen.substring(i, safe) + "\"")
        Ok(v: JsonValue) => return v.as_string()
        Err(e) => return None
