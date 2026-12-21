import * as fs from "fs";
import * as path from "path";
import * as vscode from "vscode";

// Walk upward from `startDir` looking for a directory that has both
// compiler/Cargo.toml and runtime/Makefile — the two files that only
// exist together at the root of a Leonardo compiler checkout. Used only
// as a convenience fallback for dogfooding this extension on the
// Leonardo monorepo itself; a real end-user install has `leonardo-c`/
// `leonardo` on $PATH and never needs this.
function findMonorepoRoot(startDir: string): string | undefined {
  let dir = startDir;
  for (let i = 0; i < 12; i++) {
    if (
      fs.existsSync(path.join(dir, "compiler", "Cargo.toml")) &&
      fs.existsSync(path.join(dir, "runtime", "Makefile"))
    ) {
      return dir;
    }
    const parent = path.dirname(dir);
    if (parent === dir) {
      break;
    }
    dir = parent;
  }
  return undefined;
}

function workspaceDirFor(resource: vscode.Uri | undefined): string {
  const folder = resource
    ? vscode.workspace.getWorkspaceFolder(resource)
    : vscode.workspace.workspaceFolders?.[0];
  return folder?.uri.fsPath ?? process.cwd();
}

export function resolveCompilerPath(resource?: vscode.Uri): string {
  const configured = vscode.workspace
    .getConfiguration("leonardo", resource)
    .get<string>("compilerPath", "leonardo-c");
  if (configured !== "leonardo-c") {
    return configured;
  }
  const root = findMonorepoRoot(workspaceDirFor(resource));
  if (root) {
    const devBinary = path.join(root, "target", "debug", "leonardo-c");
    if (fs.existsSync(devBinary)) {
      return devBinary;
    }
  }
  return configured;
}

export function resolveRuntimePath(resource?: vscode.Uri): string {
  const configured = vscode.workspace
    .getConfiguration("leonardo", resource)
    .get<string>("runtimePath", "leonardo");
  if (configured !== "leonardo") {
    return configured;
  }
  const root = findMonorepoRoot(workspaceDirFor(resource));
  if (root) {
    const devBinary = path.join(root, "runtime", "leonardo");
    if (fs.existsSync(devBinary)) {
      return devBinary;
    }
  }
  return configured;
}

export function resolveLspPath(resource?: vscode.Uri): string {
  const configured = vscode.workspace
    .getConfiguration("leonardo", resource)
    .get<string>("lspPath", "leonardo-lsp");
  if (configured !== "leonardo-lsp") {
    return configured;
  }
  const root = findMonorepoRoot(workspaceDirFor(resource));
  if (root) {
    // Same package as leonardo-c (compiler/Cargo.toml's second [[bin]]),
    // so it lands in the identical target/debug directory.
    const devBinary = path.join(root, "target", "debug", "leonardo-lsp");
    if (fs.existsSync(devBinary)) {
      return devBinary;
    }
  }
  return configured;
}
