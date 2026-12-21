# core.datatype.Trie — prefix tree over String, written in Leonardo.
#
# Not generic — Leonardo has no char/rune type, only String.byte_at(i),
# so this is a byte-trie over UTF-8 bytes (correct for ASCII text;
# multi-byte UTF-8 sequences are indexed byte-by-byte like any other
# string operation in this SDK, per core.strings' own ASCII-only note).
#
# Nodes live in parallel arrays rather than a pointer-linked structure
# (pointers are FFI/internal-only in Leonardo — see CLAUDE.md — not a
# general SDK-authoring tool): `child_bytes.get(n)`/`child_next.get(n)`
# are two parallel lists giving node `n`'s (byte, child-node-index)
# pairs, searched linearly — fine for realistic branching factors (a
# node rarely has more than a few dozen distinct next-bytes) and avoids
# the 256-entry-per-node overhead a fixed byte-indexed array would cost.
# `is_end.get(n)` marks whether a word ends at node n. Node 0 is always
# the root.
#
# remove() unmarks a word's end-of-word flag but does not reclaim or
# compact now-unreachable nodes — the same "simple now, document the
# gap" trade-off `HashMap`'s deferred `remove()`/`Set`'s tombstones make
# elsewhere in this SDK.
#
# Build one via Trie(child_bytes: [[]], child_next: [[]], is_end:
# [false], word_count: 0) — a single empty root node.
module core.datatype.Trie

public interface Trie
    Array(Array(Int)): child_bytes
    Array(Array(Int)): child_next
    Array(Bool):        is_end
    Int:                word_count

    public sync fn count() -> Int
        return word_count

    public sync fn is_empty() -> Bool
        return word_count == 0

    # Returns true if `word` was newly inserted, false if already present.
    public sync fn insert(word: String) -> Bool
        Int: node = 0
        Int: i = 0
        Int: n = word.len()
        loop
            match i >= n
                true => break
                false =>
                    Int: b = word.byte_at(i)
                    Int: next = find_child(node, b)
                    match next < 0
                        true =>
                            next = new_node()
                            add_child(node, b, next)
                        false => ()
                    node = next
                    i = i + 1
        match is_end.get(node)
            true => return false
            false =>
                is_end.set(node, true)
                word_count = word_count + 1
                return true

    public sync fn contains(word: String) -> Bool
        Int: node = find_node(word)
        match node < 0
            true  => return false
            false => return is_end.get(node)

    public sync fn starts_with(prefix: String) -> Bool
        return find_node(prefix) >= 0

    # Returns true if `word` was present and its end-of-word mark removed.
    public sync fn remove(word: String) -> Bool
        Int: node = find_node(word)
        match node < 0
            true => return false
            false =>
                match is_end.get(node)
                    true =>
                        is_end.set(node, false)
                        word_count = word_count - 1
                        return true
                    false => return false

    public sync fn clear() -> ()
        child_bytes = [[]]
        child_next = [[]]
        is_end = [false]
        word_count = 0
        return ()

    # ── internals ────────────────────────────────────────────────────────

    # Node reached by walking `s` from the root, or -1 if the path
    # doesn't exist (not necessarily a word — see contains() vs
    # starts_with()'s different use of this).
    sync fn find_node(s: String) -> Int
        Int: node = 0
        Int: i = 0
        Int: n = s.len()
        loop
            match i >= n
                true => return node
                false => ()
            Int: b = s.byte_at(i)
            Int: next = find_child(node, b)
            match next < 0
                true => return 0 - 1
                false => ()
            node = next
            i = i + 1
        return node

    sync fn find_child(node: Int, b: Int) -> Int
        Array(Int): bytes_here = child_bytes.get(node)
        Int: i = 0
        Int: n = bytes_here.len()
        loop
            match i >= n
                true => return 0 - 1
                false => ()
            match bytes_here.get(i) == b
                true  => return child_next.get(node).get(i)
                false => ()
            i = i + 1
        return 0 - 1

    sync fn add_child(node: Int, b: Int, child: Int) -> ()
        Array(Int): bytes_here = child_bytes.get(node)
        bytes_here.append(b)
        child_bytes.set(node, bytes_here)
        Array(Int): next_here = child_next.get(node)
        next_here.append(child)
        child_next.set(node, next_here)
        return ()

    sync fn new_node() -> Int
        child_bytes.append([])
        child_next.append([])
        is_end.append(false)
        return child_bytes.len() - 1
