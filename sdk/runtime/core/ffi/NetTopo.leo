module runtime.core.ffi.NetTopo

public extern sync
    fn leo_nettopo_upsert_entry(hash: String, parent_hash: String, kind: Int, data: String,
                                 origin_node_id: String, handler_qualified_name: String) -> Bool
    fn leo_nettopo_exists(hash: String) -> Bool
    fn leo_nettopo_get_kind(hash: String) -> Int
    fn leo_nettopo_get_parent_hash(hash: String) -> String
    fn leo_nettopo_get_data(hash: String) -> String
    fn leo_nettopo_get_origin_node_id(hash: String) -> String
    fn leo_nettopo_get_handler_qualified_name(hash: String) -> String
    fn leo_nettopo_list_children_count(parent_hash: String) -> Int
    fn leo_nettopo_list_children_hash_at(parent_hash: String, index: Int) -> String
    fn leo_nettopo_list_all_count() -> Int
    fn leo_nettopo_list_all_hash_at(index: Int) -> String
    fn leo_nettopo_remove_subtree(origin_node_id: String) -> Int
    # Same-machine failover (docs/status.md): LOCAL-ONLY runtime state —
    # never part of ConfigEntry's wire shape, never touched by apply_
    # snapshot/apply_entry's own replication. Records whether THIS node
    # has actually bound a Port row's port, as opposed to merely knowing
    # about it (two nodes on the same host can never both bind the same
    # literal port — at most one of them has this true at a time).
    fn leo_nettopo_get_locally_bound(hash: String) -> Bool
    fn leo_nettopo_set_locally_bound(hash: String, bound: Bool) -> Bool
