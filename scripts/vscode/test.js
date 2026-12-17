const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const vscode = require("vscode");

const source = [
    'package main', '', 'import "fmt"', '', 'func main() {',
    '    defer fmt.Println("A")',
    '    defer fmt.Println("B")',
    '    fmt.Println("C")', '}', ''
].join("\n");

async function waitFor(reason, ready) {
    const deadline = Date.now() + 30000;
    while (!ready()) {
        if (Date.now() >= deadline) throw new Error(reason);
        await delay(20);
    }
}

exports.run = async function () {
    const root = process.env.NEKOPANE_EDITOR_DIR;
    const sample = path.join(root, "sample");
    const folders = vscode.workspace.workspaceFolders;
    if (folders?.length !== 1 || fs.realpathSync(folders[0].uri.fsPath) !== sample || vscode.workspace.isTrusted) {
        throw new Error("Expected one isolated workspace in Restricted Mode");
    }

    const file = path.join(sample, "main.go");
    fs.writeFileSync(file, source, { flag: "wx" });
    const doc = await vscode.workspace.openTextDocument(vscode.Uri.file(file));
    const range = new vscode.Range(5, 4, 5, 9);
    const editor = await vscode.window.showTextDocument(doc, { selection: range, preview: false });

    async function snapshot(stage) {
        await waitFor("VS Code did not regain focus", () => vscode.window.state.focused);
        if (vscode.window.activeTextEditor !== editor || editor.document !== doc ||
            editor.selections.length !== 1 || doc.isDirty || doc.getText() !== source) {
            throw new Error("The original Go editor or its contents changed");
        }
        const { anchor, active } = editor.selection;
        if (!anchor.isEqual(range.start) || !active.isEqual(range.end) || doc.getText(editor.selection) !== "defer") {
            throw new Error("The original selection moved");
        }
        const report = {
            focused: vscode.window.state.focused, version: vscode.version,
            trusted: vscode.workspace.isTrusted, modified: doc.isDirty,
            anchor: [anchor.line, anchor.character], active: [active.line, active.character]
        };
        const target = path.join(root, stage + ".json");
        fs.writeFileSync(target + ".tmp", JSON.stringify(report), { flag: "wx" });
        fs.renameSync(target + ".tmp", target);
    }

    await waitFor("Selection was not applied", () => editor.selection.isEqual(range));
    await snapshot("before");
    await waitFor("Escape did not hide the panel", () => fs.existsSync(path.join(root, "hidden")));
    await snapshot("after");
    await waitFor("Chat did not reopen", () => fs.existsSync(path.join(root, "panel.json")));
    await snapshot("reopened");
};
