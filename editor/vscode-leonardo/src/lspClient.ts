import * as path from "path";
import * as vscode from "vscode";
import {
  LanguageClient,
  LanguageClientOptions,
  ServerOptions,
} from "vscode-languageclient/node";
import { resolveLspPath } from "./paths";

/**
 * Starts `leonardo-lsp` as a real LSP client: live diagnostics (replacing
 * `diagnostics.ts`'s `leonardo-c check`-based path — see `extension.ts`'s
 * activation logic, which only registers that fallback when this fails
 * to start) plus go-to-definition and hover, neither of which existed in
 * this extension before `leonardo-lsp` did. Completion is untouched —
 * `leonardo-lsp` v1 declares no completion capability, so
 * `completion/`'s static/SDK-aware providers keep doing that job.
 *
 * Returns `undefined` (after a one-time warning, mirroring
 * `diagnostics.ts`'s own "compiler binary not found" pattern) if the
 * server process can't be spawned at all, so the caller can fall back to
 * the older diagnostics path instead of leaving the user with neither.
 */
export async function startLanguageClient(
  context: vscode.ExtensionContext,
  outputChannel: vscode.OutputChannel
): Promise<LanguageClient | undefined> {
  const resource = vscode.window.activeTextEditor?.document.uri;
  const lspPath = resolveLspPath(resource);
  const cwd =
    vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ??
    (resource ? path.dirname(resource.fsPath) : process.cwd());

  const serverOptions: ServerOptions = {
    command: lspPath,
    args: [],
    options: { cwd },
  };

  const clientOptions: LanguageClientOptions = {
    documentSelector: [{ scheme: "file", language: "leonardo" }],
    outputChannel,
  };

  const client = new LanguageClient(
    "leonardo",
    "Leonardo Language Server",
    serverOptions,
    clientOptions
  );

  try {
    await client.start();
  } catch (err) {
    vscode.window.showWarningMessage(
      `Leonardo: could not start '${lspPath}' (${
        err instanceof Error ? err.message : String(err)
      }). Falling back to leonardo-c check for diagnostics; go-to-definition/hover are unavailable. Set "leonardo.lspPath" if leonardo-lsp isn't on $PATH.`
    );
    return undefined;
  }

  context.subscriptions.push({
    dispose: () => {
      // stop() returns a Promise; dispose() itself is synchronous, so this
      // is fire-and-forget like every other subscription's dispose — the
      // extension host is tearing down regardless, nothing awaits this.
      void client.stop();
    },
  });

  return client;
}
