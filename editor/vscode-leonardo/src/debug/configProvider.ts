import { execFile } from "child_process";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as vscode from "vscode";
import { resolveCompilerPath, resolveRuntimePath } from "../paths";

const MODULE_RE = /^module\s+([A-Za-z_][A-Za-z0-9_.]*)\s*$/m;

function runBuild(
  compilerPath: string,
  file: string,
  outZip: string,
  cwd: string
): Promise<{ ok: boolean; output: string }> {
  return new Promise((resolve) => {
    execFile(
      compilerPath,
      ["build", "--debug", file, "-o", outZip],
      { cwd },
      (err, stdout, stderr) => {
        resolve({ ok: !err, output: stdout + stderr });
      }
    );
  });
}

// Delegates the actual debugging to ms-vscode.cpptools's `cppdbg` (gdb/
// lldb under the hood) rather than a custom DAP adapter: Leonardo
// compiles to real DWARF (via --debug/-g, see codegen.rs's hand-written
// !DI* metadata), and the exact gdb recipe this resolves to
// (`gdb --args leonardo <zip> <module> --debug`, `set breakpoint
// pending on`) was already validated end-to-end in a prior debugging
// session (docs/status.md) — reusing cppdbg means zero protocol
// translation code to maintain here.
export class LeonardoDebugConfigurationProvider
  implements vscode.DebugConfigurationProvider
{
  constructor(private readonly outputChannel: vscode.OutputChannel) {}

  async resolveDebugConfiguration(
    folder: vscode.WorkspaceFolder | undefined,
    config: vscode.DebugConfiguration
  ): Promise<vscode.DebugConfiguration | null> {
    if (!config.type && !config.request && !config.name) {
      // Launched with an empty/missing config (e.g. F5 with no
      // launch.json) — nothing to resolve.
      return null;
    }

    const activeFile = vscode.window.activeTextEditor?.document.fileName;
    const program: string | undefined = config.program ?? activeFile;
    if (!program) {
      vscode.window.showErrorMessage(
        "Leonardo debug: no file to debug — open a .leo file or set 'program' in launch.json."
      );
      return null;
    }
    const resolvedProgram = program.replace("${file}", activeFile ?? program);

    if (!fs.existsSync(resolvedProgram)) {
      vscode.window.showErrorMessage(
        `Leonardo debug: file not found: ${resolvedProgram}`
      );
      return null;
    }

    const source = fs.readFileSync(resolvedProgram, "utf8");
    const moduleMatch = MODULE_RE.exec(source);
    if (!moduleMatch) {
      vscode.window.showErrorMessage(
        `Leonardo debug: could not find a 'module x.y' declaration in ${resolvedProgram}.`
      );
      return null;
    }
    const moduleName = moduleMatch[1];

    const resourceUri = vscode.Uri.file(resolvedProgram);
    const compilerPath = resolveCompilerPath(resourceUri);
    const runtimePath = resolveRuntimePath(resourceUri);
    const cwd = folder?.uri.fsPath ?? path.dirname(resolvedProgram);

    const outZip = path.join(
      fs.mkdtempSync(path.join(os.tmpdir(), "leonardo-debug-")),
      "debug.zip"
    );

    this.outputChannel.appendLine(
      `$ ${compilerPath} build --debug ${resolvedProgram} -o ${outZip}`
    );
    const built = await runBuild(compilerPath, resolvedProgram, outZip, cwd);
    this.outputChannel.append(built.output);
    if (!built.ok) {
      this.outputChannel.show(true);
      vscode.window.showErrorMessage(
        `Leonardo debug: build failed — see the "Leonardo" output channel for details.`
      );
      return null;
    }

    const engine = vscode.workspace
      .getConfiguration("leonardo")
      .get<string>("debug.engine", "gdb");

    const setupCommands: Array<{
      description: string;
      text: string;
      ignoreFailures: boolean;
    }> = [
      {
        description: "Allow breakpoints in modules loaded after launch",
        text: "set breakpoint pending on",
        ignoreFailures: true,
      },
      {
        description: "Enable pretty-printing for gdb",
        text: "-enable-pretty-printing",
        ignoreFailures: true,
      },
    ];
    // Leonardo's pretty-printers (Array(T) elements, Option/Result, String
    // text, records' fields): runtime/debug/ in a checkout, debug/ beside
    // the runtime in an install.
    const printers = [
      path.join(path.dirname(runtimePath), "debug", "leonardo_gdb.py"),
    ].find((p) => fs.existsSync(p));
    if (printers && engine === "gdb") {
      setupCommands.push({
        description: "Load Leonardo's pretty-printers",
        text: `source ${printers}`,
        ignoreFailures: true,
      });
    }
    if (config.stopAtEntry) {
      // Leonardo has no single conventional "main" gdb can stop the
      // debugger's own native stopAtEntry at (that would stop inside
      // the `leonardo` loader's own C main(), before any user module is
      // even dlopen'd) — approximate it with a breakpoint on the entry
      // module's own `run` function instead, the convention every
      // runnable Leonardo module observed in this repo follows
      // (tools.pkgmgr.cli.run, tests.pg_client_test.run, ...).
      setupCommands.push({
        description: "Stop at entry module's run()",
        text: `break ${moduleName}.run`,
        ignoreFailures: true,
      });
    }

    const resolved: vscode.DebugConfiguration = {
      type: "cppdbg",
      name: config.name ?? "Leonardo: Debug current file",
      request: "launch",
      program: runtimePath,
      args: [outZip, moduleName, "--debug"],
      cwd,
      stopAtEntry: false,
      externalConsole: false,
      MIMode: engine,
      setupCommands,
    };
    return resolved;
  }
}
