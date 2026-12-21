// Headless tokenization smoke test for syntaxes/leonardo.tmLanguage.json —
// runs the real TextMate engine (vscode-textmate + vscode-oniguruma, the
// same engine VS Code itself uses) against real .leo files already in the
// repo and asserts a handful of expected scopes land where they should.
// Run via `npm run test:grammar`.
import * as fs from "fs";
import * as path from "path";
import * as oniguruma from "vscode-oniguruma";
import * as vsctm from "vscode-textmate";

const REPO_ROOT = path.join(__dirname, "..", "..", "..");
const GRAMMAR_PATH = path.join(__dirname, "..", "syntaxes", "leonardo.tmLanguage.json");

interface Check {
  file: string;
  needle: string;
  expectedScope: string;
}

const checks: Check[] = [
  { file: "examples/webserver.leo", needle: "fn", expectedScope: "keyword.other.fn.leonardo" },
  { file: "examples/webserver.leo", needle: "match", expectedScope: "keyword.control.leonardo" },
  { file: "examples/webserver.leo", needle: "String", expectedScope: "support.type.builtin.leonardo" },
  { file: "examples/webserver.leo", needle: "return", expectedScope: "keyword.control.leonardo" },
];

async function loadRegistry(): Promise<vsctm.Registry> {
  const wasmBin = fs.readFileSync(
    path.join(__dirname, "..", "node_modules", "vscode-oniguruma", "release", "onig.wasm")
  ).buffer;
  await oniguruma.loadWASM(wasmBin);
  const grammar = JSON.parse(fs.readFileSync(GRAMMAR_PATH, "utf8"));
  return new vsctm.Registry({
    onigLib: Promise.resolve({
      createOnigScanner: (patterns: string[]) => new oniguruma.OnigScanner(patterns),
      createOnigString: (s: string) => new oniguruma.OnigString(s),
    }),
    loadGrammar: async (scopeName: string) =>
      scopeName === grammar.scopeName ? grammar : null,
  });
}

function scopesForToken(
  tokens: vsctm.IToken[],
  line: string,
  needle: string
): string[] | undefined {
  const idx = line.indexOf(needle);
  if (idx === -1) {
    return undefined;
  }
  const tok = tokens.find((t) => idx >= t.startIndex && idx < t.endIndex);
  return tok?.scopes;
}

async function main(): Promise<void> {
  const registry = await loadRegistry();
  const grammar = await registry.loadGrammar("source.leonardo");
  if (!grammar) {
    throw new Error("failed to load source.leonardo grammar");
  }

  let failures = 0;
  for (const check of checks) {
    const filePath = path.join(REPO_ROOT, check.file);
    if (!fs.existsSync(filePath)) {
      console.log(`SKIP  ${check.file} not found (repo layout changed?)`);
      continue;
    }
    const lines = fs.readFileSync(filePath, "utf8").split("\n");
    let ruleStack = vsctm.INITIAL;
    let found = false;
    for (const line of lines) {
      const result = grammar.tokenizeLine(line, ruleStack);
      ruleStack = result.ruleStack;
      const scopes = scopesForToken(result.tokens, line, check.needle);
      if (scopes && scopes.includes(check.expectedScope)) {
        found = true;
        break;
      }
    }
    if (found) {
      console.log(`PASS  ${check.file}: "${check.needle}" has scope ${check.expectedScope}`);
    } else {
      console.log(`FAIL  ${check.file}: "${check.needle}" missing scope ${check.expectedScope}`);
      failures++;
    }
  }

  if (failures > 0) {
    console.log(`\n${failures} check(s) failed`);
    process.exit(1);
  }
  console.log("\nAll grammar checks passed");
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
