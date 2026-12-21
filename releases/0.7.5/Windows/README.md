# Leonardo 0.7.5 "A Deluge" for Windows x64

**Download:** [leonardo-0.7.5-windows-x64.zip](leonardo-0.7.5-windows-x64.zip),
in this folder (also as
[.tar.gz](leonardo-0.7.5-windows-x64.tar.gz), the same files). Both are
also attached to the GitHub Release:
[zip](https://github.com/leonardo-lang-dev/TheCompiler/releases/download/v0.7.5-a-deluge/leonardo-0.7.5-windows-x64.zip),
[tar.gz](https://github.com/leonardo-lang-dev/TheCompiler/releases/download/v0.7.5-a-deluge/leonardo-0.7.5-windows-x64.tar.gz).

Needs Windows 10 or later on an x86-64 CPU with AVX2 (x86-64-v3).

## Check it

With this folder's `SHA256SUMS`, `SHA256SUMS.minisig` and the release key
[`../../minisign.pub`](../../minisign.pub). In PowerShell:

```powershell
minisign -Vm SHA256SUMS -p minisign.pub
Get-FileHash leonardo-0.7.5-windows-x64.zip
```

The hash `Get-FileHash` prints must match the line for the file in
`SHA256SUMS` (it prints it in capitals; the comparison ignores case).

## Install

Extract the zip, open a terminal in `leonardo-windows-x64`, and run:

```powershell
.\leonardo-c.exe --version
```

Then follow the [quickstart](../../../docs/quickstart.md); the package's own `README.md`
has the Windows details. What changed in this version:
[release notes](../RELEASE-NOTES.md).

The executables are not code-signed yet: Windows SmartScreen may ask for
confirmation, and a machine with Windows App Control (WDAC) may block them.
