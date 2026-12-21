# core.datatype.ArrayList(T) — an unrolled linked list.
#
# A plain Array(T) forces O(n) element shifting for any insert/remove that
# isn't at the very end. A classic linked list avoids that, but pays a
# pointer (or two) and a heap allocation per element, and has terrible
# cache locality. This splits the difference: a sequence of bounded
# Array(T) "chunks" (each up to CHUNK_CAP elements) — insert/remove only
# ever shift within ONE chunk, and elements within a chunk are contiguous.
# The cost: positional access (get/set) walks chunk-by-chunk — O(chunks),
# not O(1) — the trade this structure makes against Vector(T) for cheaper
# middle insert/remove on large sequences.
#
# Leonardo has no general-purpose pointers for interface fields (*T is
# FFI/internal-only, non-serializable — see CLAUDE.md), so "linked" here
# means an Array(Array(T)) of chunks rather than literal pointer-linked
# nodes — the same self-reference-via-Array(Self) convention used
# elsewhere in this SDK.
#
# Build one via ArrayList([], 0) and repeated append()/insert_at().
module core.datatype.ArrayList

exception IndexOutOfBounds

public interface ArrayList(T)
    Array(Array(T)): chunks
    Int:              count

    # A module-level const isn't resolvable from inside a monomorphized
    # generic interface method (a compiler gap — see docs/status.md);
    # exposed as an accessor instead, same workaround core.math uses for
    # PI/E.
    sync fn chunk_cap() -> Int
        return 32

    public sync fn len() -> Int
        return count

    public sync fn is_empty() -> Bool
        return count == 0

    public sync fn get(i: Int) -> T
        match i < 0 or i >= count
            true =>
                raise IndexOutOfBounds()
            false => ()
        Int: ci = 0
        Int: remaining = i
        loop
            Array(T): chunk = chunks.get(ci)
            Int: clen = chunk.len()
            match remaining < clen
                true  => return chunk.get(remaining)
                false =>
                    remaining = remaining - clen
                    ci = ci + 1

    public sync fn set(i: Int, v: T) -> ()
        match i < 0 or i >= count
            true =>
                raise IndexOutOfBounds()
            false => ()
        Int: ci = 0
        Int: remaining = i
        loop
            Array(T): chunk = chunks.get(ci)
            Int: clen = chunk.len()
            match remaining < clen
                true =>
                    chunk.set(remaining, v)
                    chunks.set(ci, chunk)
                    return ()
                false =>
                    remaining = remaining - clen
                    ci = ci + 1

    public sync fn append(v: T) -> ()
        Int: nchunks = chunks.len()
        match nchunks == 0
            true =>
                chunks.append([v])
                count = count + 1
                return ()
            false =>
                Array(T): last = chunks.get(nchunks - 1)
                match last.len() >= chunk_cap()
                    true =>
                        chunks.append([v])
                    false =>
                        last.append(v)
                        chunks.set(nchunks - 1, last)
                count = count + 1
                return ()

    # Splits the owning chunk in half if inserting would overflow
    # CHUNK_CAP, growing the chunk list itself (via insert_chunk_after,
    # never .slice()+.concat() — see the module-level note in
    # docs/status.md on why that trips the runtime's shared-buffer guard).
    public sync fn insert_at(i: Int, v: T) -> ()
        match i < 0 or i > count
            true =>
                raise IndexOutOfBounds()
            false => ()
        match i == count
            true =>
                append(v)
                return ()
            false => ()
        Int: ci = 0
        Int: remaining = i
        loop
            Array(T): chunk = chunks.get(ci)
            Int: clen = chunk.len()
            match remaining > clen
                true =>
                    remaining = remaining - clen
                    ci = ci + 1
                false =>
                    Array(T): grown = Array.with_capacity(clen + 1)
                    Int: k = 0
                    loop
                        match k >= remaining
                            true => break
                            false => ()
                        grown.append(chunk.get(k))
                        k = k + 1
                    grown.append(v)
                    loop
                        match k >= clen
                            true => break
                            false => ()
                        grown.append(chunk.get(k))
                        k = k + 1
                    match grown.len() > chunk_cap()
                        true =>
                            Int: half = grown.len() / 2
                            Array(T): left = Array.with_capacity(half)
                            Array(T): right = Array.with_capacity(grown.len() - half)
                            Int: j = 0
                            loop
                                match j >= half
                                    true => break
                                    false => ()
                                left.append(grown.get(j))
                                j = j + 1
                            loop
                                match j >= grown.len()
                                    true => break
                                    false => ()
                                right.append(grown.get(j))
                                j = j + 1
                            chunks.set(ci, left)
                            insert_chunk_after(ci, right)
                        false =>
                            chunks.set(ci, grown)
                    count = count + 1
                    return ()

    # Rebuilt manually (get/append), never .slice()+.concat() on `chunks` —
    # see the module header.
    sync fn insert_chunk_after(ci: Int, new_chunk: Array(T)) -> ()
        Int: nchunks = chunks.len()
        Array(Array(T)): result = Array.with_capacity(nchunks + 1)
        Int: k = 0
        loop
            match k > ci
                true => break
                false => ()
            result.append(chunks.get(k))
            k = k + 1
        result.append(new_chunk)
        loop
            match k >= nchunks
                true => break
                false => ()
            result.append(chunks.get(k))
            k = k + 1
        chunks = result
        return ()

    public sync fn remove_at(i: Int) -> T
        match i < 0 or i >= count
            true =>
                raise IndexOutOfBounds()
            false => ()
        Int: ci = 0
        Int: remaining = i
        loop
            Array(T): chunk = chunks.get(ci)
            Int: clen = chunk.len()
            match remaining < clen
                true =>
                    T: removed = chunk.get(remaining)
                    Array(T): shrunk = Array.with_capacity(clen - 1)
                    Int: k = 0
                    loop
                        match k >= clen
                            true => break
                            false => ()
                        match k == remaining
                            true  => ()
                            false => shrunk.append(chunk.get(k))
                        k = k + 1
                    chunks.set(ci, shrunk)
                    count = count - 1
                    return removed
                false =>
                    remaining = remaining - clen
                    ci = ci + 1

    public sync fn to_array() -> Array(T)
        Array(T): result = Array.with_capacity(count)
        Int: ci = 0
        Int: nchunks = chunks.len()
        loop
            match ci >= nchunks
                true => break
                false => ()
            Array(T): chunk = chunks.get(ci)
            Int: k = 0
            Int: clen = chunk.len()
            loop
                match k >= clen
                    true => break
                    false => ()
                result.append(chunk.get(k))
                k = k + 1
            ci = ci + 1
        return result

    public sync fn clear() -> ()
        chunks = []
        count = 0
        return ()
