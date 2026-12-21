// Runs the REAL leonardo-c compiler against known-bad fixtures and
// asserts diagnosticsParser.ts correctly extracts code/line/severity —
// not a test against canned sample text, since the compiler's exact
// output shape is the whole point of this parser. Run via
// `npm run test:diagnostics` (requires `cargo build` already run at the
// repo root, same as every other .leo-invoking script in this repo).
import { execFileSync } from "child_process";
import * as fs from "fs";
import * as path from "path";
import { parseCompilerOutput } from "../src/diagnosticsParser";

const REPO_ROOT = path.join(__dirname, "..", "..", "..");
const COMPILER = path.join(REPO_ROOT, "target", "debug", "leonardo-c");

interface Case {
  file: string;
  expectCode: string;
  expectLine: number;
  expectSeverity: "error" | "warning";
}

const cases: Case[] = [
  {
    file: "tests/negative/do_block_e037_e038_borrow_window.leo",
    expectCode: "E037",
    expectLine: 18,
    expectSeverity: "error",
  },
  {
    file: "tests/negative/do_block_e039_nesting.leo",
    expectCode: "E039",
    expectLine: 15,
    expectSeverity: "error",
  },
];

function runCheck(file: string): string {
  try {
    return execFileSync(COMPILER, ["check", file], {
      cwd: REPO_ROOT,
      encoding: "utf8",
    });
  } catch (err: any) {
    // `check` exits non-zero on any diagnostic — stdout/stderr still
    // has the text we need.
    return (err.stdout ?? "") + (err.stderr ?? "");
  }
}

if (!fs.existsSync(COMPILER)) {
  console.log(`SKIP  ${COMPILER} not built — run 'cargo build' at the repo root first`);
  process.exit(0);
}

let failures = 0;
for (const c of cases) {
  const filePath = path.join(REPO_ROOT, c.file);
  if (!fs.existsSync(filePath)) {
    console.log(`SKIP  ${c.file} not found`);
    continue;
  }
  const output = runCheck(c.file);
  const parsed = parseCompilerOutput(output);
  const match = parsed.find((d) => d.code === c.expectCode);
  if (!match) {
    console.log(`FAIL  ${c.file}: expected code ${c.expectCode}, got [${parsed.map((d) => d.code).join(", ")}]`);
    failures++;
    continue;
  }
  if (c.expectLine !== 0 && match.line !== c.expectLine) {
    console.log(`FAIL  ${c.file}: ${c.expectCode} expected at line ${c.expectLine}, got line ${match.line}`);
    failures++;
    continue;
  }
  if (match.severity !== c.expectSeverity) {
    console.log(`FAIL  ${c.file}: ${c.expectCode} expected severity ${c.expectSeverity}, got ${match.severity}`);
    failures++;
    continue;
  }
  console.log(`PASS  ${c.file}: ${c.expectCode} at line ${match.line} (${match.severity})`);
}

// Also exercise the lex/parse-error shape with an inline throwaway fixture
// (not a case object above since it needs a temp file, not a repo path).
{
  const tmp = path.join(REPO_ROOT, "editor", "vscode-leonardo", ".tmp-lex-probe.leo");
  fs.writeFileSync(tmp, 'module tests.diag_probe\n\nfn run() -> Int\n    Int: x = @\n    return x\n');
  try {
    const output = runCheck(path.relative(REPO_ROOT, tmp));
    const parsed = parseCompilerOutput(output);
    const lexErr = parsed.find((d) => d.message.includes("non riconosciuto"));
    if (lexErr && lexErr.line === 4 && lexErr.col === 14) {
      console.log(`PASS  lex error: line ${lexErr.line}, col ${lexErr.col}`);
    } else {
      console.log(`FAIL  lex error: got ${JSON.stringify(lexErr)}`);
      failures++;
    }
  } finally {
    fs.unlinkSync(tmp);
  }
}

if (failures > 0) {
  console.log(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log("\nAll diagnostics checks passed");
