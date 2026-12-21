module runtime.core.ffi.memory

# Core allocator — arena-based, page-backed.
# All allocations are registered in the current frame's alloc_list
# and freed automatically at frame teardown.
protected extern sync
    fn leo_malloc(size: Int) -> *()
    fn leo_malloc_typed(size: Int, free_fn: fn(*()) -> ()) -> *()
    fn leo_realloc(p: *(), new_size: Int) -> *()
    fn leo_free(p: *()) -> ()

# Frame lifecycle.
# leo_frame_alloc allocates a new call frame (stack of owned pointers).
# leo_frame_free_full frees all owned pointers then the frame itself.
protected extern sync
    fn leo_frame_alloc(layout_size: Int) -> *()
    fn leo_frame_free_full(frame: *()) -> ()
    fn leo_frame_free_no_reset(frame: *()) -> ()
    fn leo_frame_ptr(frame: *(), offset: Int) -> *()

# Ownership transfer across function boundaries.
# leo_ptr_escape: remove ptr from current frame's alloc_list without freeing.
# leo_ptr_adopt:  register ptr into the current frame's alloc_list.
# leo_ptr_release: remove and immediately free ptr.
protected extern sync
    fn leo_ptr_escape(p: *()) -> ()
    fn leo_ptr_adopt(p: *()) -> ()
    fn leo_ptr_release(p: *()) -> ()
