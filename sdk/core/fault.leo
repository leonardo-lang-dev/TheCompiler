# core.fault — the trail of an interrupted call (docs/checkpoint-design.md
# §8.7, docs/checkpoint-epic-b.md B-D5), written in Leonardo.
#
# When a call to a function that touches the world is interrupted (its
# node was lost and the runtime can't recover it), the call site receives
# `fn.Interrupted(trail)`. The trail says how far the lost call got: the
# tasks it started, each done, running or lost:
#
#     checkout                      lost
#         price                     done
#         reserve_stock             done
#         charge                    lost
#             gateway_authorize     done
#             gateway_capture       lost
#
# Use it to log and to diagnose, not to decide: whether a helper shows up
# as its own step depends on where the scheduler ran it (design §8.7).
#
# The runtime hands the trail over as text, one step per line:
#
#     <depth>\t<state>\t<occurrence>\t<name>\n
#
# (runtime/outcome.c; the journal of epic D produces the same form). This
# module parses it; the runtime never builds Leonardo values itself.
module core.fault

import core.strings

# One task of the trail. `depth` 0 is the interrupted call itself, its
# children are 1, and so on; `occurrence` numbers repeated calls of the
# same function under the same parent (1, 2, ...); `state` is "done",
# "running" or "lost".
public type TrailStep(name: String, occurrence: Int, state: String, depth: Int)

public interface Trail
    Array(TrailStep): all_steps

    # Every step, in order: each one followed by its own children.
    public sync fn steps() -> Array(TrailStep)
        return all_steps

    public sync fn len() -> Int
        return all_steps.len()

    # The interrupted call itself (the first step), if the trail has any.
    public sync fn root() -> Option(TrailStep)
        match all_steps.len() > 0
            true  => return Some(all_steps[0])
            false => return None

    # The steps whose state is "lost".
    public sync fn lost() -> Array(TrailStep)
        Array(TrailStep): out = []
        Int: i = 0
        loop
            match i >= all_steps.len()
                true => break
                false =>
                    TrailStep: s = all_steps[i]
                    match s.state == "lost"
                        true  => out.append(s)
                        false => ()
                    i = i + 1
        return out

    # The steps still running when the outcome was delivered: a long job
    # may finish after the arm runs (design §8.7).
    public sync fn running() -> Array(TrailStep)
        Array(TrailStep): out = []
        Int: i = 0
        loop
            match i >= all_steps.len()
                true => break
                false =>
                    TrailStep: s = all_steps[i]
                    match s.state == "running"
                        true  => out.append(s)
                        false => ()
                    i = i + 1
        return out

    # The tree as indented text, one step per line: the name (with its
    # occurrence when above 1), then the state. For logs and reports.
    public sync fn describe() -> String
        Array(String): out = []
        Int: i = 0
        loop
            match i >= all_steps.len()
                true => break
                false =>
                    TrailStep: s = all_steps[i]
                    String: label = core.strings.repeat("    ", s.depth) + s.name
                    match s.occurrence > 1
                        true =>
                            label = label + " #" + (s.occurrence as String)
                        false => ()
                    out.append(core.strings.pad_right(label, 32, " ") + " " + s.state)
                    i = i + 1
        return core.strings.join(out, "\n")

# Parses the runtime's text form (see the header). A malformed line is
# kept as a lost step at depth 0 named by its raw text, never dropped: a
# trail is diagnostic, and losing a line would hide something.
public sync fn decode(text: String) -> Trail
    Array(TrailStep): steps = []
    Array(String): rows = core.strings.lines(text)
    Int: i = 0
    loop
        match i >= rows.len()
            true => break
            false =>
                String: row = rows[i]
                match row.len() > 0
                    true  => steps.append(decode_step(row))
                    false => ()
                i = i + 1
    return Trail(all_steps: steps)

sync fn decode_step(row: String) -> TrailStep
    Array(String): cols = core.strings.split(row, "\t")
    match cols.len() == 4 and is_digits(cols[0]) and is_digits(cols[2])
        true =>
            # is_digits guarantees both parses succeed.
            Int: occurrence = (cols[2] as Int) otherwise 1
            Int: depth = (cols[0] as Int) otherwise 0
            return TrailStep(name: cols[3], occurrence: occurrence, state: cols[1], depth: depth)
        false => return TrailStep(name: row, occurrence: 1, state: "lost", depth: 0)

sync fn is_digits(s: String) -> Bool
    match s.len() == 0
        true => return false
        false => ()
    Int: i = 0
    loop
        match i >= s.len()
            true => break
            false =>
                Int: b = s.byte_at(i)
                match b < 48 or b > 57
                    true  => return false
                    false => ()
                i = i + 1
    return true
