import { spawn } from "child_process";
import * as vscode from "vscode";
import { parseCompilerOutput, ParsedDiagnostic } from "./diagnosticsParser";
import { resolveCompilerPath } from "./paths";

function toVscodeDiagnostic(
  d: ParsedDiagnostic,
  document: vscode.TextDocument
): vscode.Diagnostic {
  const lineIdx = Math.max(0, d.line - 1);
  const lineText =
    lineIdx < document.lineCount ? document.lineAt(lineIdx).text : "";
  const startCol = d.col !== null ? Math.max(0, d.col - 1) : 0;
  const endCol = d.col !== null ? startCol + 1 : Math.max(1, lineText.length);
  const range = new vscode.Range(lineIdx, startCol, lineIdx, endCol);

  let message = d.code ? `[${d.code}] ${d.message}` : d.message;
  if (d.suggestion) {
    message += `\n${d.suggestion}`;
  }

  const diagnostic = new vscode.Diagnostic(
    range,
    message,
    d.severity === "error"
      ? vscode.DiagnosticSeverity.Error
      : vscode.DiagnosticSeverity.Warning
  );
  diagnostic.source = "leonardo-c";
  if (d.code) {
    diagnostic.code = d.code;
  }
  return diagnostic;
}

function runCheck(
  compilerPath: string,
  filePath: string,
  cwd: string
): Promise<string> {
  return new Promise((resolve) => {
    const proc = spawn(compilerPath, ["check", filePath], { cwd });
    let out = "";
    proc.stdout.on("data", (chunk) => (out += chunk.toString()));
    proc.stderr.on("data", (chunk) => (out += chunk.toString()));
    proc.on("error", (err) => {
      // Compiler binary not found/not executable — surfaced separately,
      // don't spam a diagnostic for it.
      resolve(`__spawn_error__:${err.message}`);
    });
    proc.on("close", () => resolve(out));
  });
}

export function registerDiagnostics(
  context: vscode.ExtensionContext,
  outputChannel: vscode.OutputChannel
): void {
  const collection = vscode.languages.createDiagnosticCollection("leonardo");
  context.subscriptions.push(collection);

  let warnedMissingCompiler = false;

  async function check(document: vscode.TextDocument): Promise<void> {
    if (document.languageId !== "leonardo") {
      return;
    }
    const compilerPath = resolveCompilerPath(document.uri);
    const folder = vscode.workspace.getWorkspaceFolder(document.uri);
    const cwd = folder?.uri.fsPath ?? require("path").dirname(document.fileName);

    const output = await runCheck(compilerPath, document.fileName, cwd);
    if (output.startsWith("__spawn_error__:")) {
      collection.delete(document.uri);
      if (!warnedMissingCompiler) {
        warnedMissingCompiler = true;
        vscode.window.showWarningMessage(
          `Leonardo: could not run '${compilerPath}' (${output.slice(
            "__spawn_error__:".length
          )}). Set "leonardo.compilerPath" if it isn't on $PATH.`
        );
      }
      return;
    }

    outputChannel.appendLine(`$ ${compilerPath} check ${document.fileName}`);
    outputChannel.append(output);

    const parsed = parseCompilerOutput(output);
    const diagnostics = parsed.map((d) => toVscodeDiagnostic(d, document));
    collection.set(document.uri, diagnostics);
  }

  context.subscriptions.push(
    vscode.workspace.onDidSaveTextDocument(check),
    vscode.workspace.onDidOpenTextDocument(check),
    vscode.workspace.onDidCloseTextDocument((doc) => collection.delete(doc.uri))
  );

  vscode.workspace.textDocuments.forEach((doc) => void check(doc));
}
