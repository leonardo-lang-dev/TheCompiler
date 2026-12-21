import * as vscode from "vscode";
import { KeywordCompletionProvider } from "./keywordProvider";
import { SdkCompletionProvider } from "./sdkProvider";
import { invalidateSdkIndex } from "./sdkIndex";

export function registerCompletionProviders(
  context: vscode.ExtensionContext
): void {
  const selector: vscode.DocumentSelector = { language: "leonardo" };

  context.subscriptions.push(
    vscode.languages.registerCompletionItemProvider(
      selector,
      new KeywordCompletionProvider()
    ),
    vscode.languages.registerCompletionItemProvider(
      selector,
      new SdkCompletionProvider(context),
      "."
    )
  );

  // A workspace's own sdk/**/*.leo can change (dogfooding this
  // extension on the Leonardo monorepo itself, or a project vendoring
  // its own sdk/) — drop the cache so the next completion request
  // re-scans instead of serving a stale signature list.
  const watcher = vscode.workspace.createFileSystemWatcher("**/sdk/**/*.leo");
  watcher.onDidChange(invalidateSdkIndex);
  watcher.onDidCreate(invalidateSdkIndex);
  watcher.onDidDelete(invalidateSdkIndex);
  context.subscriptions.push(watcher);
}
