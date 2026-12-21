import * as vscode from "vscode";
import { getSdkIndex } from "./sdkIndex";

const IMPORT_RE = /^\s*import\s+([A-Za-z_][A-Za-z0-9_.]*)?$/;
const MEMBER_RE = /([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)\.[A-Za-z_]*$/;

export class SdkCompletionProvider implements vscode.CompletionItemProvider {
  constructor(private readonly context: vscode.ExtensionContext) {}

  provideCompletionItems(
    document: vscode.TextDocument,
    position: vscode.Position
  ): vscode.CompletionItem[] {
    const linePrefix = document
      .lineAt(position.line)
      .text.slice(0, position.character);

    if (IMPORT_RE.test(linePrefix)) {
      const modules = getSdkIndex(this.context);
      return modules.map((m) => {
        const item = new vscode.CompletionItem(
          m.module,
          vscode.CompletionItemKind.Module
        );
        item.detail = `${m.functions.length} public function(s)`;
        return item;
      });
    }

    const memberMatch = MEMBER_RE.exec(linePrefix);
    if (memberMatch) {
      const modulePath = memberMatch[1];
      const modules = getSdkIndex(this.context);
      const mod = modules.find((m) => m.module === modulePath);
      if (mod) {
        return mod.functions.map((fn) => {
          const item = new vscode.CompletionItem(
            fn.name,
            vscode.CompletionItemKind.Function
          );
          const ret = fn.returnType ? ` -> ${fn.returnType}` : "";
          item.detail = `fn ${fn.name}(${fn.params})${ret}`;
          return item;
        });
      }
    }

    return [];
  }
}
