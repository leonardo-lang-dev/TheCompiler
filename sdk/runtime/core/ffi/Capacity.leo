module runtime.core.ffi.Capacity

public extern sync
    fn leo_capacity_free_ram_mb() -> Int
    fn leo_capacity_free_cores() -> Int
    fn leo_capacity_available_slots(core_weight: Int, mem_weight_mb: Int) -> Int
