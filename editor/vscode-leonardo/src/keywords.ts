// Single source of truth for Leonardo's reserved words, mirrored from
// compiler/src/lexer.rs's `keyword_or_ident` table (lexer.rs:786-853).
// Both the TextMate grammar (scripts/build-grammar.ts) and the keyword
// completion provider (src/completion/keywords.ts) are generated from
// this list so the two never drift apart.

export const moduleKeywords = ["module", "import"] as const;

export const declKeywords = [
  "type",
  "interface",
  "stream",
  "exception",
  "extern",
  "fn",
] as const;

export const modifierKeywords = [
  "public",
  "protected",
  "local",
  "sync",
  "future",
  "static",
  "global",
  "const",
  "private",
] as const;

export const controlKeywords = [
  "return",
  "match",
  "loop",
  "break",
  "try",
  "catch",
  "raise",
  "when",
  "is",
  "otherwise",
  "bail",
  "do",
] as const;

export const streamOpKeywords = ["push", "pause", "close", "start"] as const;

export const logicalKeywords = ["and", "or", "not"] as const;

export const boolLiterals = ["true", "false"] as const;

export const constructorKeywords = ["None", "Some", "Ok", "Err"] as const;

export const castKeyword = ["as"] as const;

export const scalarTypes = [
  "Int",
  "Float",
  "Decimal",
  "Bool",
  "String",
  "Byte",
  "Any",
] as const;

export const cAbiTypes = [
  "CChar",
  "CShort",
  "CInt",
  "CLong",
  "CSizeT",
  "CFloat",
  "CDouble",
] as const;

export const genericTypes = [
  "Array",
  "Option",
  "Result",
  "Stream",
  "Cursor",
  "Promise",
] as const;

export const allTypeNames: readonly string[] = [
  ...scalarTypes,
  ...cAbiTypes,
  ...genericTypes,
];

export const allControlWords: readonly string[] = [
  ...moduleKeywords,
  ...declKeywords,
  ...modifierKeywords,
  ...controlKeywords,
  ...streamOpKeywords,
  ...logicalKeywords,
  ...castKeyword,
];

export const allConstantWords: readonly string[] = [
  ...boolLiterals,
  ...constructorKeywords,
];

// Block-header keywords after which a following indented block is
// expected (used for the language-configuration.json indent heuristic —
// Leonardo has no trailing ':' like Python, so this list stands in for it).
export const blockHeaderKeywords = [
  "fn",
  "match",
  "loop",
  "try",
  "catch",
  "interface",
  "type",
  "stream",
  "when",
  "otherwise",
  "do",
] as const;
