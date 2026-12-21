import * as fs from "fs";
import * as path from "path";
import * as vscode from "vscode";
import { extractSdkModule, SdkModule } from "./sdkScan";

let cachedIndex: SdkModule[] | undefined;

function walk(dir: string, out: string[]): void {
  let entries: fs.Dirent[];
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walk(full, out);
    } else if (entry.name.endsWith(".leo")) {
      out.push(full);
    }
  }
}

function scanWorkspaceSdk(): SdkModule[] | undefined {
  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    const sdkDir = path.join(folder.uri.fsPath, "sdk");
    if (fs.existsSync(sdkDir)) {
      const files: string[] = [];
      walk(sdkDir, files);
      const modules: SdkModule[] = [];
      for (const file of files) {
        const contents = fs.readFileSync(file, "utf8");
        const mod = extractSdkModule(contents);
        if (mod && mod.functions.length > 0) {
          modules.push(mod);
        }
      }
      if (modules.length > 0) {
        return modules;
      }
    }
  }
  return undefined;
}

function loadBundledIndex(context: vscode.ExtensionContext): SdkModule[] {
  const bundledPath = path.join(context.extensionPath, "data", "sdk-index.json");
  try {
    return JSON.parse(fs.readFileSync(bundledPath, "utf8"));
  } catch {
    return [];
  }
}

// Live workspace scan when this workspace has its own sdk/ (dogfooding
// on the Leonardo monorepo itself, or any project that vendors sdk/
// locally); otherwise the bundled snapshot from this extension's own
// package-time build (scripts/build-sdk-index.ts) keeps completion
// useful for a lone .leo file with no local SDK checkout.
export function getSdkIndex(context: vscode.ExtensionContext): SdkModule[] {
  if (!cachedIndex) {
    cachedIndex = scanWorkspaceSdk() ?? loadBundledIndex(context);
  }
  return cachedIndex;
}

export function invalidateSdkIndex(): void {
  cachedIndex = undefined;
}
