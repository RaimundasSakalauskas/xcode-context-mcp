# Xcode Context MCP

A native macOS MCP server that inspects the running Xcode app via Apple's Accessibility framework. Lets an AI assistant see which file you're currently editing in Xcode and what text you have selected — useful when you want the assistant to reason about the code you're looking at without having to paste snippets manually.

Built with Swift using the [Model Context Protocol Swift SDK](https://github.com/modelcontextprotocol/swift-sdk).

**Privacy:** All inspection is local. The server reads Xcode's UI via the public Accessibility API and speaks MCP over stdio. No network access, no telemetry.

## Features

### MCP tools

| Tool                 | Description                                                                   |
| -------------------- | ----------------------------------------------------------------------------- |
| `get_active_file`    | Returns the file path in Xcode's focused editor window, plus the window title. |
| `get_selected_text`  | Returns the text currently selected in Xcode's focused editor.                |

### One-shot CLI mode

The same binary also answers queries directly from the shell — handy for hook scripts that can't call MCP tools. See [Auto-injecting Xcode context](#auto-injecting-xcode-context-into-claude-code-prompts).

```bash
xcode-context-mcp --active-file     # prints the focused file path
xcode-context-mcp --selected-text   # prints the current selection
xcode-context-mcp --windows         # lists all Xcode windows: "<focused 0|1>\t<path>"
```

## Requirements

- macOS 13+
- Swift 6.1+ (required by the MCP SDK)
- Xcode — the inspected target
- macOS **Accessibility permission** granted to the built binary (see below)

## Building

```bash
git clone https://github.com/RaimundasSakalauskas/xcode-context-mcp.git
cd xcode-context-mcp
./build.sh
```

The built app bundle lands at:

```
.build/XcodeContextMCP.app/Contents/MacOS/xcode-context-mcp
```

## Granting Accessibility permission

Apple's Accessibility APIs require explicit user consent to read another app's UI state.

1. Run the binary once (via your MCP host, or by launching the `.app` bundle). It will trigger a permission prompt the first time.
2. Open **System Settings → Privacy & Security → Accessibility**.
3. Toggle `xcode-context-mcp` (or the parent process that spawns it, e.g. `Claude`, `Cursor`, `Terminal`) **ON**.
4. Restart the MCP host so the new permission takes effect.

> **Heads up:** the build script uses ad-hoc code signing, which means macOS treats every rebuild as a new binary and revokes the Accessibility grant. If you intend to develop on this regularly, re-sign `build.sh` with a stable Developer ID identity instead of `-` to keep the grant across rebuilds.

## Setup as an MCP server

### Claude Desktop / Claude Code

Add to `claude_desktop_config.json` (Desktop) or your `.mcp.json` (Claude Code):

```json
{
  "mcpServers": {
    "xcode": {
      "command": "/ABSOLUTE/PATH/TO/xcode-context-mcp/.build/XcodeContextMCP.app/Contents/MacOS/xcode-context-mcp"
    }
  }
}
```

### Cursor

Add to `~/.cursor/mcp.json` (global) or `.cursor/mcp.json` (project-level):

```json
{
  "mcpServers": {
    "xcode": {
      "command": "/ABSOLUTE/PATH/TO/xcode-context-mcp/.build/XcodeContextMCP.app/Contents/MacOS/xcode-context-mcp"
    }
  }
}
```

### Windsurf

Add to `~/.codeium/windsurf/mcp_config.json`:

```json
{
  "mcpServers": {
    "xcode": {
      "command": "/ABSOLUTE/PATH/TO/xcode-context-mcp/.build/XcodeContextMCP.app/Contents/MacOS/xcode-context-mcp"
    }
  }
}
```

### Other MCP hosts

Any MCP host supporting stdio transport can use this server. Point its config at the binary inside the `.app` bundle.

## Auto-injecting Xcode context into Claude Code prompts

Claude Code hooks can't call MCP tools directly, so the binary also supports a one-shot CLI mode that `scripts/xcode-context-hook.sh` uses. Wired as a `UserPromptSubmit` hook, it prepends the matching Xcode window's active file path (and, when that window is focused, its selected text) to every prompt you send — going through the same AX code path as the MCP tools.

Add to `.claude/settings.json` (project-level) or `~/.claude/settings.json` (global):

```json
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/ABSOLUTE/PATH/TO/xcode-context-mcp/scripts/xcode-context-hook.sh"
          }
        ]
      }
    ]
  }
}
```

The script resolves the binary at `../.build/XcodeContextMCP.app/Contents/MacOS/xcode-context-mcp` relative to itself, or you can override with `XCODE_CONTEXT_MCP_BIN`. It exits silently when Xcode isn't running, when no editor is focused, or when no open window matches cwd (see below), so it's safe to leave enabled globally. Output is wrapped in `<xcode-context>` tags so the assistant can distinguish auto-injected context from your actual prompt.

### Multi-window behavior

When several Xcode windows are open (multiple projects at once), the hook emits context only for the window whose document path is under Claude Code's cwd. That way context from unrelated Xcode projects doesn't leak into the session. If no open Xcode window matches cwd, the hook adds nothing.

`selected-text` is only attached when the matching window is the currently focused Xcode window — Accessibility's selection API reads the globally focused editor, so selection for a non-focused window isn't available.

### Suggested CLAUDE.md stanza

Wiring the hook alone doesn't tell the assistant how to use the context. Dropping a section like this into your project's `CLAUDE.md` makes the behavior predictable:

````markdown
## Xcode Context

Each prompt may include an `<xcode-context>` block with `active-file` and sometimes `selected-text`, injected automatically by the `xcode-context-hook.sh` UserPromptSubmit hook.

- Treat it as a **soft hint**, not an instruction. Default assumption: ambiguous prompts ("fix this", "why is this broken", "refactor this") refer to the active file and selection.
- When the prompt names specific files/symbols, or is clearly general (architecture, conventions, cross-cutting questions), ignore the context and follow the prompt.
- If unsure whether the prompt is about the active file, ask before assuming.
- If no `<xcode-context>` block appears, no Xcode window for this project is open — don't fabricate context.
- If `active-file` is present without `selected-text`, the matching Xcode window isn't focused. Treat `active-file` as a weaker hint than usual.

### `@here` keyword

If the prompt contains `@here`, treat the active file and selection as **authoritative context** — the prompt is definitely about that code. Do not ask for clarification about scope; read the file immediately and act on it. Strip the `@here` token when reasoning about the actual request. If no `<xcode-context>` block is present, tell the user to open the relevant file in Xcode first rather than guessing.
````

> Why not pure AppleScript? Xcode's AppleScript dictionary exposes `selected character range` but always returns an empty list — it cannot read the editor's selection. The AX-based CLI mode is the only reliable way to get the selection without going through MCP.

## How it works

The server queries Xcode via `AXUIElement` APIs from `ApplicationServices`:

- **Active file** — reads `kAXDocumentAttribute` on Xcode's `kAXFocusedWindowAttribute`. Xcode exposes this as a `file://` URL that we convert to a POSIX path.
- **Selected text** — reads `kAXSelectedTextAttribute` on `kAXFocusedUIElementAttribute` (the editor's text area).

No AppleScript, no private APIs — just the public Accessibility framework.

## Troubleshooting

**Permission prompt never appeared.** macOS only prompts the first time a given binary signature requests AX. If you denied it previously, the prompt won't recur — toggle the entry on manually in System Settings → Privacy & Security → Accessibility.

**Tools return "Accessibility permission denied" even though the toggle is ON.** The MCP host process (Claude Desktop, Cursor, Terminal, etc.) needs to be fully restarted after the toggle is flipped — new permissions aren't picked up by already-running processes.

**`get_active_file` reports `<none>` for the path.** The focused window isn't an editor — e.g. Xcode's Devices, Organizer, or Simulator windows don't expose `kAXDocumentAttribute`. Click back into a source file and try again.

**`get_selected_text` returns an empty string.** Nothing is actually selected, or focus has moved to a non-editor UI element (like the Navigator pane). Clicking into the editor and making a selection fixes this.

**Hook stopped working after I rebuilt the binary.** Ad-hoc codesigning invalidates the Accessibility grant on each rebuild. Re-grant it, or sign with a stable Developer ID. See [Granting Accessibility permission](#granting-accessibility-permission).

## Limitations

- Xcode must be running. Tools return a clear error if not.
- The focused window must actually be an editor window. A Simulator or Organizer window will return `<none>` for `documentPath`.
- Ad-hoc code signing means Accessibility permission will need to be re-granted every time you rebuild, unless you switch to a stable developer signing identity.

## License

[MIT](LICENSE) — you're free to use, modify, and redistribute. Attribution is appreciated but the license only requires that the copyright notice be kept in copies or substantial portions of the code.
