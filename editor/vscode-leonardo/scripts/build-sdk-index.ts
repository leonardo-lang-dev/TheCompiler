// Walks this repo's sdk/**/*.leo and extracts module declarations +
// public fn signatures into data/sdk-index.json, a bundled snapshot the
// extension falls back to when the open workspace isn't a Leonardo
// checkout (so completion is still useful for a lone .leo file). A
// workspace that DOES have its own sdk/ directory is indexed live at
// activation instead (src/completion/sdkIndex.ts) — this bundled copy
// only backstops that.
//
// Simple line-regex scan, not real parsing — consistent with this
// extension's v1 "static/heuristic" completion scope (see the plan:
// real semantic completion needs a compiler-backed LSP, future work).
// Run via `npm run build-sdk-index`.
import * as fs from "fs";
import * as path from "path";
import { extractSdkModule, SdkModule } from "../src/completion/sdkScan";

const REPO_ROOT = path.join(__dirname, "..", "..", "..");
const SDK_ROOT = path.join(REPO_ROOT, "sdk");
const OUT_PATH = path.join(__dirname, "..", "data", "sdk-index.json");

function walk(dir: string, out: string[]): void {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walk(full, out);
    } else if (entry.name.endsWith(".leo")) {
      out.push(full);
    }
  }
}

if (!fs.existsSync(SDK_ROOT)) {
  console.log(`SKIP  ${SDK_ROOT} not found — writing an empty index`);
  fs.mkdirSync(path.dirname(OUT_PATH), { recursive: true });
  fs.writeFileSync(OUT_PATH, JSON.stringify([], null, 2) + "\n");
  process.exit(0);
}

const files: string[] = [];
walk(SDK_ROOT, files);

const modules: SdkModule[] = [];
for (const file of files) {
  const contents = fs.readFileSync(file, "utf8");
  const mod = extractSdkModule(contents);
  if (mod && mod.functions.length > 0) {
    modules.push(mod);
  }
}

modules.sort((a, b) => a.module.localeCompare(b.module));

fs.mkdirSync(path.dirname(OUT_PATH), { recursive: true });
fs.writeFileSync(OUT_PATH, JSON.stringify(modules, null, 2) + "\n");
console.log(`Wrote ${OUT_PATH} (${modules.length} module(s) from ${files.length} file(s))`);
