# cluster.placement — where the journal keeps a task's entries
# (docs/checkpoint-epic-d.md D-D5; design docs/checkpoint-design.md §8.3).
# Pure functions of a peer list, so they are tested on fixed lists
# (tests/sdk_journal_placement_test.leo) and any journal driver can use
# them; driver.journal (the default) does.
#
#   replicas   the `n` peers with the lowest rtt_ms that are not this node,
#              not on this node's host and not on each other's; when no
#              other host has one left, peers on a host already used fill
#              in (shares_host tells the caller, which warns).
#   hrw_top    rendezvous (HRW) ranking of a key over this node and its
#              peers, the scoring driver.globalmemory uses: every node
#              that knows the same members computes the same ranking.
module cluster.placement

import cluster.state
import crypto.hashing

# True when `xs` holds `s`.
public sync fn contains(xs: Array(String), s: String) -> Bool
    return has_str(xs, s)

sync fn has_str(xs: Array(String), s: String) -> Bool
    Int: i = 0
    Int: n = xs.len()
    loop
        match i >= n
            true => break
            false => ()
        match xs.get(i) == s
            true => return true
            false => ()
        i = i + 1
    return false

# The index in `peers` of the lowest-rtt peer that is not `self_id`, not
# in `taken` and, when `spread`, on none of `hosts`; -1 if there is none.
sync fn best_peer(self_id: String, peers: Array(PeerInfo), taken: Array(String), hosts: Array(String), spread: Bool) -> Int
    Int: best = 0 - 1
    Int: best_rtt = 0
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        Bool: ok = p.node_id != self_id and has_str(taken, p.node_id) == false
        match ok and spread
            true =>
                ok = has_str(hosts, p.host) == false
            false => ()
        match ok and (best < 0 or p.rtt_ms < best_rtt)
            true =>
                best = i
                best_rtt = p.rtt_ms
            false => ()
        i = i + 1
    return best

# Up to `n` replica node ids, best first; empty when there is no peer.
public sync fn replicas(self_id: String, self_host: String, peers: Array(PeerInfo), n: Int) -> Array(String)
    Array(String): taken = []
    Array(String): hosts = [self_host]
    loop
        match taken.len() >= n
            true => break
            false => ()
        Int: i = best_peer(self_id, peers, taken, hosts, true)
        match i < 0
            true =>
                i = best_peer(self_id, peers, taken, hosts, false)
                match i < 0
                    true => break
                    false => ()
            false => ()
        PeerInfo: p = peers.get(i)
        taken.append(p.node_id)
        hosts.append(p.host)
    return taken

# True when two of this node and `chosen` (node ids from `peers`) share a
# host.
public sync fn shares_host(self_host: String, peers: Array(PeerInfo), chosen: Array(String)) -> Bool
    Array(String): hosts = [self_host]
    Int: i = 0
    loop
        match i >= peers.len()
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        match has_str(chosen, p.node_id)
            true =>
                match has_str(hosts, p.host)
                    true => return true
                    false => hosts.append(p.host)
            false => ()
        i = i + 1
    return false

# The `k` best nodes by HRW score for `key` over `self_id` and `peers`,
# best first, leaving out `skip` ("" for none).
public sync fn hrw_top(key: String, self_id: String, peers: Array(PeerInfo), k: Int, skip: String) -> Array(String)
    Array(String): ids = [self_id]
    Int: i = 0
    loop
        match i >= peers.len()
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        match has_str(ids, p.node_id)
            true => ()
            false => ids.append(p.node_id)
        i = i + 1
    Array(String): out = []
    loop
        match out.len() >= k
            true => break
            false => ()
        String: best = ""
        Int: best_score = 0
        Int: j = 0
        loop
            match j >= ids.len()
                true => break
                false => ()
            String: id = ids.get(j)
            match id != skip and has_str(out, id) == false
                true =>
                    Int: score = crypto.hashing.hash_str(key + ":" + id)
                    match best == "" or score > best_score
                        true =>
                            best = id
                            best_score = score
                        false => ()
                false => ()
            j = j + 1
        match best == ""
            true => break
            false => out.append(best)
    return out
