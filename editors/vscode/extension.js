const fs = require('fs');
const path = require('path');
const vscode = require('vscode');
const { LanguageClient, TransportKind } = require('vscode-languageclient/node');

let client;

function resolveServerPath(config) {
  const configured = (config.get('serverPath') || '').trim();
  if (configured) return configured;

  const exeName = process.platform === 'win32' ? 'fhsls.exe' : 'fhsls';
  const folders = vscode.workspace.workspaceFolders || [];
  for (const folder of folders) {
    const candidate = path.join(folder.uri.fsPath, 'bin', exeName);
    if (fs.existsSync(candidate)) return candidate;
  }
  return exeName;
}

function activate(context) {
  const config = vscode.workspace.getConfiguration('fasths');
  const command = resolveServerPath(config);
  const env = Object.assign({}, process.env);
  const fastHsDir = (config.get('fastHsDir') || '').trim();
  if (fastHsDir) env.FASTHS_DIR = fastHsDir;

  const serverOptions = {
    command,
    args: ['--stdio'],
    options: { env },
    transport: TransportKind.stdio,
  };

  const clientOptions = {
    documentSelector: [
      { scheme: 'file', language: 'fasths' },
      { scheme: 'file', language: 'haskell' },
    ],
    synchronize: {
      fileEvents: vscode.workspace.createFileSystemWatcher('**/*.hs'),
    },
    outputChannelName: 'FastHs Language Server (fhsls)',
  };

  client = new LanguageClient(
    'fasths',
    'FastHs Language Server',
    serverOptions,
    clientOptions
  );

  client.start();
  context.subscriptions.push({ dispose: () => client && client.stop() });
}

function deactivate() {
  if (!client) return undefined;
  return client.stop();
}

module.exports = { activate, deactivate };
