module runtime.core.ffi.FileSystem

# Raw C bindings for runtime/file_ops.c.
# Use os.fs.File for the safe, ergonomic API.
public extern sync
    fn leo_file_open(path: String, mode: Int, out_handle: *Int) -> Bool
    fn leo_file_close(handle: Int) -> Int
    fn leo_file_read_bytes(handle: Int, n: Int) -> Array(Byte)
    fn leo_file_write_bytes(handle: Int, data: Array(Byte)) -> Int
    fn leo_fs_exists(path: String) -> Bool
    fn leo_fs_is_dir(path: String) -> Bool
    fn leo_fs_file_size(path: String, out_size: *Int) -> Bool
    fn leo_fs_delete(path: String) -> Int
    fn leo_fs_mkdir(path: String) -> Int
    fn leo_fs_rename(from: String, to: String) -> Int
    fn leo_fs_list_dir(path: String) -> Array(String)
