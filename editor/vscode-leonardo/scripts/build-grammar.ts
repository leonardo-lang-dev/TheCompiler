// Generates syntaxes/leonardo.tmLanguage.json from src/keywords.ts, the
// single source of truth for Leonardo's reserved words (mirrored from
// compiler/src/lexer.rs's keyword table) — so the grammar and the
// keyword-completion provider can never drift apart. Run via
// `npm run build-grammar` (also invoked by `npm run package`).
import * as fs from "fs";
import * as path from "path";
import {
  moduleKeywords,
  declKeywords,
  modifierKeywords,
  controlKeywords,
  streamOpKeywords,
  logicalKeywords,
  castKeyword,
  boolLiterals,
  constructorKeywords,
  allTypeNames,
} from "../src/keywords";

function wordAlt(words: readonly string[]): string {
  return `\\b(?:${words.join("|")})\\b`;
}

const grammar = {
  $schema: "https://raw.githubusercontent.com/martinring/tmlanguage/master/tmlanguage.json",
  name: "Leonardo",
  scopeName: "source.leonardo",
  fileTypes: ["leo"],
  patterns: [
    { include: "#comments" },
    { include: "#strings" },
    { include: "#numbers" },
    { include: "#fn-decl" },
    { include: "#type-decl" },
    { include: "#module-decl" },
    { include: "#keywords" },
    { include: "#types" },
    { include: "#constants" },
    { include: "#function-call" },
    { include: "#operators" },
    { include: "#punctuation" },
  ],
  repository: {
    comments: {
      patterns: [
        {
          name: "comment.line.number-sign.leonardo",
          match: "#.*$",
        },
      ],
    },
    strings: {
      name: "string.quoted.double.leonardo",
      begin: '"',
      end: '"',
      patterns: [
        {
          name: "constant.character.escape.leonardo",
          match: '\\\\[ntr0\\\\"]',
        },
      ],
    },
    numbers: {
      patterns: [
        {
          name: "constant.numeric.decimal.leonardo",
          match: "\\b\\d+\\.\\d+d\\b",
        },
        {
          name: "constant.numeric.float.leonardo",
          match: "\\b\\d+\\.\\d+\\b",
        },
        {
          name: "constant.numeric.integer.leonardo",
          match: "\\b\\d+\\b",
        },
      ],
    },
    "fn-decl": {
      match: "\\b(fn)\\s+([A-Za-z_][A-Za-z0-9_]*)",
      captures: {
        "1": { name: "keyword.other.fn.leonardo" },
        "2": { name: "entity.name.function.leonardo" },
      },
    },
    "type-decl": {
      match: `\\b(${declKeywords
        .filter((k) => k !== "fn")
        .join("|")})\\s+([A-Za-z_][A-Za-z0-9_]*)`,
      captures: {
        "1": { name: "keyword.other.leonardo" },
        "2": { name: "entity.name.type.leonardo" },
      },
    },
    "module-decl": {
      match: `\\b(${moduleKeywords.join("|")})\\s+([A-Za-z_][A-Za-z0-9_.]*)`,
      captures: {
        "1": { name: "keyword.control.import.leonardo" },
        "2": { name: "entity.name.namespace.leonardo" },
      },
    },
    keywords: {
      patterns: [
        {
          // Fallback for decl keywords in positions the "type-decl"/
          // "fn-decl" patterns don't cover — a lambda's `fn(x) -> ...`
          // (no name after `fn`), a bare `extern` block header, etc.
          name: "keyword.other.leonardo",
          match: wordAlt(declKeywords),
        },
        {
          name: "keyword.control.leonardo",
          match: wordAlt(controlKeywords),
        },
        {
          name: "storage.modifier.leonardo",
          match: wordAlt(modifierKeywords),
        },
        {
          name: "support.function.builtin.leonardo",
          match: wordAlt(streamOpKeywords),
        },
        {
          name: "keyword.operator.logical.leonardo",
          match: wordAlt(logicalKeywords),
        },
        {
          name: "keyword.operator.cast.leonardo",
          match: wordAlt(castKeyword),
        },
      ],
    },
    types: {
      name: "support.type.builtin.leonardo",
      match: wordAlt(allTypeNames),
    },
    constants: {
      patterns: [
        {
          name: "constant.language.boolean.leonardo",
          match: wordAlt(boolLiterals),
        },
        {
          name: "support.function.builtin.leonardo",
          match: wordAlt(constructorKeywords),
        },
      ],
    },
    "function-call": {
      match: "\\b([A-Za-z_][A-Za-z0-9_]*)\\s*(?=\\()",
      name: "entity.name.function.leonardo",
    },
    operators: {
      name: "keyword.operator.leonardo",
      match: "->|=>|==|!=|<=|>=|[+\\-*/=<>]",
    },
    punctuation: {
      patterns: [
        {
          name: "punctuation.separator.comma.leonardo",
          match: ",",
        },
        {
          name: "punctuation.separator.colon.leonardo",
          match: ":",
        },
        {
          name: "punctuation.accessor.leonardo",
          match: "\\.",
        },
      ],
    },
  },
};

const outPath = path.join(__dirname, "..", "syntaxes", "leonardo.tmLanguage.json");
fs.mkdirSync(path.dirname(outPath), { recursive: true });
fs.writeFileSync(outPath, JSON.stringify(grammar, null, 2) + "\n");
console.log(`Wrote ${outPath}`);
