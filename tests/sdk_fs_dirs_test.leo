# sdk_fs_dirs_test.leo — os.fs's portable directory helpers: temp_dir,
# mkdir_all (as `mkdir -p`) and remove_all (as `rm -rf`), written in
# Leonardo over the os.fs primitives so a program needs no shell for them
# on Linux or Windows (0.7 plan W5). Runs the same on both systems
# (tests/windows/run_programs.sh).
module tests.sdk_fs_dirs_test

import core.testing
import core.bytes
import os.fs
import os.process

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    String: tmp = os.fs.temp_dir()
    t.assert_true("temp_dir is not empty", tmp.len() > 0)
    t.assert_true("temp_dir is a directory", os.fs.is_dir(tmp))

    String: root = tmp + "/leo_fs_dirs_test_" + (os.process.pid() as String)
    os.fs.remove_all(root)
    t.assert_false("root absent before the test", os.fs.exists(root))

    # mkdir_all: several missing levels at once, a trailing separator, and
    # an existing directory (a no-op that still reports success).
    t.assert_true("mkdir_all three levels", os.fs.mkdir_all(root + "/a/b/c"))
    t.assert_true("a/b/c is a directory", os.fs.is_dir(root + "/a/b/c"))
    t.assert_true("mkdir_all with a trailing separator", os.fs.mkdir_all(root + "/x/y/"))
    t.assert_true("x/y is a directory", os.fs.is_dir(root + "/x/y"))
    t.assert_true("mkdir_all on an existing directory", os.fs.mkdir_all(root + "/a/b"))

    # A file where a directory would go: mkdir_all reports failure.
    match os.fs.open_write(root + "/a/file.txt")
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string("hello"))
            f.close()
        Err(e: IOError) =>
            t.assert_true("write a/file.txt", false)
    t.assert_false("mkdir_all through a file fails", os.fs.mkdir_all(root + "/a/file.txt/sub"))

    # remove_all: a single file, then the whole tree, then nothing at all.
    t.assert_true("remove_all a file", os.fs.remove_all(root + "/a/file.txt"))
    t.assert_false("the file is gone", os.fs.exists(root + "/a/file.txt"))
    match os.fs.open_write(root + "/a/b/c/deep.txt")
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string("deep"))
            f.close()
        Err(e: IOError) =>
            t.assert_true("write a/b/c/deep.txt", false)
    t.assert_true("remove_all the tree", os.fs.remove_all(root))
    t.assert_false("the tree is gone", os.fs.exists(root))
    t.assert_true("remove_all of nothing succeeds", os.fs.remove_all(root))

    t.print_summary("os.fs directories (temp_dir, mkdir_all, remove_all)")
    return t.failed
