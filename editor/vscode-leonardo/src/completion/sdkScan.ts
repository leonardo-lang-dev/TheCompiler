// Shared line-regex scanner for both the bundled-snapshot builder
// (scripts/build-sdk-index.ts) and the live workspace indexer
// (src/completion/sdkIndex.ts) — one implementation, two callers, so a
// workspace-live index and the bundled fallback never disagree on what
// counts as an indexable module.
//
// Deliberately not a real parse: every SDK module declares `module` on
// its own line near the top, and every indexable function is a
// single-line `public [sync|local|future] fn name(params) -> Ret`
// (verified: zero multi-line-wrapped public fn signatures anywhere
// under sdk/ today). Good enough for import/member completion; real
// type-aware completion needs an actual compiler-backed LSP (out of
// scope for this v1 — see the plan's "static/heuristic" scope note).

export interface SdkFunction {
  name: string;
  params: string;
  returnType: string | null;
}

export interface SdkModule {
  module: string;
  functions: SdkFunction[];
}

const MODULE_RE = /^module\s+([A-Za-z_][A-Za-z0-9_.]*)\s*$/m;
const PUBLIC_FN_RE =
  /^public\s+(?:sync\s+|local\s+|future\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(([^)]*)\)(?:\s*->\s*(.+?))?\s*$/;

export function extractSdkModule(contents: string): SdkModule | null {
  const moduleMatch = MODULE_RE.exec(contents);
  if (!moduleMatch) {
    return null;
  }
  const functions: SdkFunction[] = [];
  for (const line of contents.split(/\r?\n/)) {
    const fn = PUBLIC_FN_RE.exec(line.trimEnd());
    if (fn) {
      functions.push({
        name: fn[1],
        params: fn[2].trim(),
        returnType: fn[3] ? fn[3].trim() : null,
      });
    }
  }
  return { module: moduleMatch[1], functions };
}
