import * as vscode from "vscode";
import { registerDiagnostics } from "./diagnostics";
import { registerCompletionProviders } from "./completion";
import { LeonardoDebugConfigurationProvider } from "./debug/configProvider";
import { resolveCompilerPath, resolveRuntimePath } from "./paths";
import { startLanguageClient } from "./lspClient";

let outputChannel: vscode.OutputChannel;

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  outputChannel = vscode.window.createOutputChannel("Leonardo");
  context.subscriptions.push(outputChannel);

  // leonardo-lsp is the primary diagnostics/go-to-def/hover engine when it
  // starts successfully — live (per-keystroke, unsaved-buffer-aware) and
  // does full import resolution, both improvements over the old
  // leonardo-c check-based path. registerDiagnostics only runs as a
  // fallback (same "warn once, don't just go silent" pattern the old path
  // already used for a missing leonardo-c) so a workspace without
  // leonardo-lsp built/installed still gets on-save/on-open diagnostics.
  // Completion is untouched either way: leonardo-lsp v1 declares no
  // completion capability.
  const client = await startLanguageClient(context, outputChannel);
  if (!client) {
    registerDiagnostics(context, outputChannel);
  }
  registerCompletionProviders(context);

  context.subscriptions.push(
    vscode.debug.registerDebugConfigurationProvider(
      "leonardo",
      new LeonardoDebugConfigurationProvider(outputChannel)
    )
  );

  context.subscriptions.push(
    vscode.commands.registerCommand("leonardo.checkFile", async () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor) {
        return;
      }
      await vscode.commands.executeCommand("workbench.action.files.save");
      outputChannel.appendLine(`Checking ${editor.document.fileName}...`);
      outputChannel.show(true);
    })
  );

  context.subscriptions.push(
    vscode.commands.registerCommand("leonardo.runFile", async () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor) {
        return;
      }
      const compiler = resolveCompilerPath(editor.document.uri);
      const runtime = resolveRuntimePath(editor.document.uri);
      const terminal = vscode.window.createTerminal("Leonardo Run");
      terminal.show();
      terminal.sendText(
        `"${compiler}" run "${editor.document.fileName}"`
      );
      // resolveRuntimePath is threaded through here only so a future
      // "run the already-built zip directly" path has it on hand without
      // re-deriving it — leonardo-c run already resolves the runtime loader
      // on its own for the common case.
      void runtime;
    })
  );

  context.subscriptions.push(
    vscode.commands.registerCommand("leonardo.debugFile", async () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor) {
        return;
      }
      await vscode.debug.startDebugging(
        vscode.workspace.getWorkspaceFolder(editor.document.uri),
        {
          type: "leonardo",
          request: "launch",
          name: "Leonardo: Debug current file",
          program: editor.document.fileName,
        }
      );
    })
  );
}

export function deactivate(): void {
  // Nothing to tear down explicitly — diagnostics/debug providers are
  // disposed automatically via context.subscriptions.
}
