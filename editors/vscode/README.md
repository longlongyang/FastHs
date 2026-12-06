# FastHs VS Code Extension (`fhsls`)

Provides native Language Server (LSP 3.17) code navigation and editing in VS Code powered by `bin/fhsls`:

- **Go to Definition** (`F12`) — local `where` helpers, top-level bindings, constructors, record fields, `import` modules, qualified `M.foo`, and built-in `lib/` standard library
- **Find All References** (`Shift+F12`) — scope-aware, token-accurate cross-file search
- **Hover** — type signatures, module provenance, and attached doc comments
- **Outline & Breadcrumbs** (`Ctrl+Shift+O`) — hierarchical `DocumentSymbol` tree
- **Workspace Symbols** (`Ctrl+T`) — fast fuzzy search across all `.hs` files
- **Autocomplete** — module imports, qualified `M.` members, in-scope symbols & keywords
- **Format Document** (`Shift+Alt+F`) — powered directly by built-in `fhsfmt`
- **Rename Symbol** (`F2`) — cross-file workspace rename
- **Live Diagnostics** — unclosed strings/comments and delimiter balance checks

## Quick Setup

1. Build `bin/fhsls` from the FastHs repository root:
   ```sh
   make bin/fhsls
   ```
2. Install VS Code client dependency inside `editors/vscode`:
   ```sh
   cd editors/vscode
   npm install
   ```
3. Either press **F5** in VS Code with `editors/vscode` open (Extension Development Host), or symlink into VS Code's extensions folder:
   ```sh
   ln -s "$PWD" ~/.vscode/extensions/fasths-vscode
   ```
4. Optionally configure `"fasths.serverPath"` in VS Code settings if `bin/fhsls` is not inside the opened workspace or on `PATH`.
