import * as vscode from "vscode";
import {
  controlKeywords,
  modifierKeywords,
  moduleKeywords,
  declKeywords,
  streamOpKeywords,
  logicalKeywords,
  castKeyword,
  allTypeNames,
  boolLiterals,
  constructorKeywords,
} from "../keywords";

function items(
  words: readonly string[],
  kind: vscode.CompletionItemKind
): vscode.CompletionItem[] {
  return words.map((w) => {
    const item = new vscode.CompletionItem(w, kind);
    item.detail = "Leonardo keyword";
    return item;
  });
}

const KEYWORD_ITEMS: vscode.CompletionItem[] = [
  ...items(
    [
      ...controlKeywords,
      ...moduleKeywords,
      ...declKeywords,
      ...streamOpKeywords,
      ...logicalKeywords,
      ...castKeyword,
    ],
    vscode.CompletionItemKind.Keyword
  ),
  ...items(modifierKeywords, vscode.CompletionItemKind.Keyword).map((i) => {
    i.detail = "Leonardo function modifier";
    return i;
  }),
  ...items(allTypeNames, vscode.CompletionItemKind.Class).map((i) => {
    i.detail = "Leonardo built-in type";
    return i;
  }),
  ...items(boolLiterals, vscode.CompletionItemKind.Constant),
  ...items(constructorKeywords, vscode.CompletionItemKind.EnumMember).map((i) => {
    i.detail = "Leonardo Option/Result constructor";
    return i;
  }),
];

export class KeywordCompletionProvider implements vscode.CompletionItemProvider {
  provideCompletionItems(): vscode.CompletionItem[] {
    return KEYWORD_ITEMS;
  }
}
