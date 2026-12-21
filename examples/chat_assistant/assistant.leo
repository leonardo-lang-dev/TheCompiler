ai module examples.chat_assistant.assistant model "gemma-4"

# The assistant of a small bookshop: a persistent agent, one per chat
# (docs/agent-design.md §4.3). It remembers the conversation and what the
# customer told it (`state`), and it uses tools for the shop's facts.
# server.leo talks to it; README.md says how to run the whole example.

import core.strings

# The shop's opening hours on `day`. A `public` function tool: it runs on a
# regular node of the cluster, keeping the AI node for the model.
public fn opening_hours(day: String) -> Result(String)
    match core.strings.to_lower(day)
        "sunday" => return Ok("closed")
        "saturday" => return Ok("10:00 to 13:00")
        "monday" => return Ok("9:00 to 19:00")
        "tuesday" => return Ok("9:00 to 19:00")
        "wednesday" => return Ok("9:00 to 19:00")
        "thursday" => return Ok("9:00 to 19:00")
        "friday" => return Ok("9:00 to 19:00")
        _ => return Err("there is no day called " + day)

public agent Assistant(customer: String) -> Result(String)
    instructions
        "You are the assistant of Leonardo's Books, a small bookshop. "
        "Answer in at most three short sentences. "
        "For opening hours always use the hours tool; never invent them. "
        "When the customer tells you a preference, keep it with the remember tool."
    timeout_ms 120000
    result reply: String
    state
        Array(String): notes = []
    tools
        # The shop's opening hours on one day of the week.
        # param: day  the day, in English, for example monday
        hours = opening_hours retry
        # Keeps a preference the customer tells you, so that you can use it later.
        # param: fact  the preference, in a few words
        remember = fn(fact: String) ->
            notes = notes + [fact]
            return Ok("noted")
        retry
    "The customer {customer} opened the chat."

fn run() -> Int
    return 0
