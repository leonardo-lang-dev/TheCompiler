// Parses leonardo-c's human-readable diagnostic output (there is no
// --json/machine-readable mode — confirmed by grepping compiler/src for
// "lsp"/"json" diagnostics support, zero hits) into a flat list of
// structured diagnostics. Three real shapes were found by actually
// running `leonardo-c check` against fixtures under tests/negative/:
//
//   Errore lessicale: <msg> (<line>:<col>)                    (lexer.rs:277)
//   Errore di parsing: <msg> (<line>:<col>)                   (parser.rs:32)
//   Errore [E0xx] — <msg>            (also "Attenzione [W0xx]" for warnings)
//     → <file>, riga <line>          (semantic.rs:40-45 — has a filename)
//     → riga <line>                  (any_lint.rs/codegen.rs/typeck.rs — no filename)
//     → fn '<name>', riga <line>     (hazards.rs — function name instead)
//   Error [E0xx] — <msg>             (build-only English outlier, main.rs)
//     → <file>, line <line>
//
// `leonardo-c check` output itself carries no ANSI color codes (verified
// directly), but strip them defensively anyway in case a caller pipes in
// `build` output instead.

export type DiagnosticSeverity = "error" | "warning";

export interface ParsedDiagnostic {
  severity: DiagnosticSeverity;
  code: string | null;
  message: string;
  line: number; // 1-based, as printed by the compiler
  col: number | null; // 1-based when known (lex/parse errors only)
  suggestion: string | null;
}

const ANSI_RE = /\x1b\[[0-9;]*m/g;

const LEX_PARSE_RE =
  /^(Errore lessicale|Errore di parsing): (.+) \((\d+):(\d+)\)$/;

const HEADER_RE =
  /^(Errore|Attenzione|Error|Warning) \[(\w\d+)\] — (.*)$/;

// Italian: "→ file, riga N" | "→ riga N" | "→ fn 'name', riga N"
const LOC_IT_RE = /^\s*→ (?:fn '[^']+', )?(?:(.+), )?riga (\d+)\s*$/;
// English: "→ file, line N"
const LOC_EN_RE = /^\s*→ (.+), line (\d+)\s*$/;

const SUGGESTION_RE = /^\s*(?:Suggerimento|Tip): (.*)$/;

export function parseCompilerOutput(raw: string): ParsedDiagnostic[] {
  const text = raw.replace(ANSI_RE, "");
  const lines = text.split(/\r?\n/);
  const diagnostics: ParsedDiagnostic[] = [];

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];

    const lexParse = LEX_PARSE_RE.exec(line);
    if (lexParse) {
      diagnostics.push({
        severity: "error",
        code: null,
        message: lexParse[2],
        line: parseInt(lexParse[3], 10),
        col: parseInt(lexParse[4], 10),
        suggestion: null,
      });
      continue;
    }

    const header = HEADER_RE.exec(line);
    if (!header) {
      continue;
    }
    const severity: DiagnosticSeverity =
      header[1] === "Errore" || header[1] === "Error" ? "error" : "warning";
    const code = header[2];
    const message = header[3];

    let foundLine: number | null = null;
    let suggestion: string | null = null;
    // The location line is always immediately next in every observed
    // sample, but scan a few lines ahead defensively.
    for (let j = i + 1; j < Math.min(i + 6, lines.length); j++) {
      const loc = LOC_IT_RE.exec(lines[j]) ?? LOC_EN_RE.exec(lines[j]);
      if (loc) {
        foundLine = parseInt(loc[2], 10);
        continue;
      }
      const sug = SUGGESTION_RE.exec(lines[j]);
      if (sug) {
        suggestion = sug[1];
        break;
      }
      // A blank header for the next diagnostic means this one's context
      // block is over.
      if (HEADER_RE.test(lines[j]) || LEX_PARSE_RE.test(lines[j])) {
        break;
      }
    }

    if (foundLine === null) {
      // No location found at all — still worth surfacing on line 1
      // rather than silently dropping a real diagnostic.
      foundLine = 1;
    }

    diagnostics.push({
      severity,
      code,
      message,
      line: foundLine,
      col: null,
      suggestion,
    });
  }

  return diagnostics;
}
