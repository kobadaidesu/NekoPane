const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const vscode = require("vscode");

const source = fs.readFileSync(path.join(__dirname, "main.go"), "utf8");

async function waitFor(reason, ready, timeoutMs = 30000) {
    const deadline = Date.now() + timeoutMs;
    while (!ready()) {
        if (Date.now() >= deadline) throw new Error(reason);
        await delay(20);
    }
}

exports.run = async function () {
    const root = process.env.NEKOPANE_EDITOR_DIR;
    const stage = text => fs.writeFileSync(path.join(root, "stage"), text);
    stage("checking workspace");
    const sample = path.join(root, "sample");
    const folders = vscode.workspace.workspaceFolders;
    if (folders?.length !== 1 || fs.realpathSync(folders[0].uri.fsPath) !== sample || vscode.workspace.isTrusted) {
        stage("unexpected workspace, trusted=" + vscode.workspace.isTrusted + " folders=" + folders?.length);
        throw new Error("Expected one isolated workspace in Restricted Mode");
    }

    const file = path.join(sample, "main.go");
    stage("waiting for Go editor");
    await waitFor("VS Code did not launch with main.go", () => {
        const uri = vscode.window.activeTextEditor?.document.uri;
        return uri?.scheme === "file" && fs.realpathSync(uri.fsPath) === file;
    });
    const editor = vscode.window.activeTextEditor;
    const doc = editor.document;
    const range = new vscode.Selection(5, 4, 5, 9);
    editor.selection = range;

    async function snapshot(stageName) {
        stage("checking focus " + stageName);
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
        const target = path.join(root, stageName + ".json");
        fs.writeFileSync(target + ".tmp", JSON.stringify(report), { flag: "wx" });
        fs.renameSync(target + ".tmp", target);
    }

    stage("waiting for selection");
    await waitFor("Selection was not applied", () =>
        editor.selection.anchor.isEqual(range.start) && editor.selection.active.isEqual(range.end));
    await snapshot("before");
    stage("waiting for editor probe");
    await waitFor("Editor probe did not start", () => fs.existsSync(path.join(root, "probe-ready")), 45000);
    stage("waiting for Escape");
    await waitFor("Escape did not hide the panel", () => fs.existsSync(path.join(root, "hidden")));
    await snapshot("after");
    stage("waiting for reopen");
    await waitFor("Chat did not reopen", () => fs.existsSync(path.join(root, "panel.json")));
    await snapshot("reopened");
    const panel = JSON.parse(fs.readFileSync(path.join(root, "panel.json"), "utf8"));
    if (panel.hotKeyEvents === 2 || panel.hotKeyEvents === 50) {
        stage("checking keyboard delivery to editor");
        await waitFor("Left Arrow did not collapse the selection", () =>
            vscode.window.state.focused && vscode.window.activeTextEditor === editor &&
            editor.selections.length === 1 && editor.selection.isEmpty &&
            editor.selection.active.isEqual(range.start) && !doc.isDirty && doc.getText() === source);
        fs.writeFileSync(path.join(root, "caret"), "ok", { flag: "wx" });
        stage("confirmed keyboard delivery");
    }
};
