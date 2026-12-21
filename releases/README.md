# Releases

Each release has a folder here, `releases/<version>/`:

```
releases/
  minisign.pub              the release public key
  0.7.5/
    RELEASE-NOTES.md        what changed
    Linux/
      leonardo-0.7.5-linux-x64.tar.gz     the package
      README.md             requirements, how to check and install
      SHA256SUMS            the SHA-256 of the package
      SHA256SUMS.minisig    its signature, made with the release key
    Windows/
      leonardo-0.7.5-windows-x64.zip      the package
      leonardo-0.7.5-windows-x64.tar.gz   the same files, as tar.gz
      README.md
      SHA256SUMS
      SHA256SUMS.minisig
```

The same packages are also attached to the GitHub Release of the same
version (`v0.7.5-a-deluge`): tags are `v<version>-<code name>`.

## Checking a package

You need [minisign](https://jedisct1.github.io/minisign/) and the release
public key, [`minisign.pub`](minisign.pub). In the folder with the
package you downloaded and its system's `SHA256SUMS` and
`SHA256SUMS.minisig`:

1. Check that the checksums come from the Leonardo release key:

   ```bash
   minisign -Vm SHA256SUMS -p minisign.pub
   ```

2. Check the package against them:

   ```bash
   sha256sum --check --ignore-missing SHA256SUMS
   ```

   On Windows, in PowerShell, compare the output of
   `Get-FileHash leonardo-<version>-windows-x64.zip` with the line in `SHA256SUMS`.

If either step fails, don't use the package, and please report it (see
[SECURITY.md](../SECURITY.md)).

| Version | Name | Notes | Linux | Windows |
|---|---|---|---|---|
| 0.7.5 | "A Deluge" | [notes](0.7.5/RELEASE-NOTES.md) | [Linux](0.7.5/Linux/) | [Windows](0.7.5/Windows/) |
