# Leonardo 0.7.5 "A Deluge" for Linux x86-64

**Download:** [leonardo-0.7.5-linux-x64.tar.gz](leonardo-0.7.5-linux-x64.tar.gz),
in this folder. The same file is attached to the
[GitHub Release](https://github.com/leonardo-lang-dev/TheCompiler/releases/download/v0.7.5-a-deluge/leonardo-0.7.5-linux-x64.tar.gz).

Needs an x86-64 CPU with AVX2 (x86-64-v3) and glibc 2.34 or later
(Ubuntu 22.04+, Debian 12+, RHEL 9+), with `libxml2`, `zlib` and `zstd`
installed (on Ubuntu and Debian: `sudo apt install libxml2 zlib1g libzstd1`).

## Check it

In the folder where you downloaded it, with this folder's `SHA256SUMS`,
`SHA256SUMS.minisig`, and the release key
[`../../minisign.pub`](../../minisign.pub):

```bash
minisign -Vm SHA256SUMS -p minisign.pub
sha256sum --check SHA256SUMS
```

## Install

```bash
tar -xzf leonardo-0.7.5-linux-x64.tar.gz
cd leonardo-linux-x64
./leonardo-c --version
```

Then follow the [quickstart](../../../docs/quickstart.md). What changed in this version:
[release notes](../RELEASE-NOTES.md).
