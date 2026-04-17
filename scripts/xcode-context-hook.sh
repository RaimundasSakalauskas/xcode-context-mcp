#!/bin/bash
# Claude Code UserPromptSubmit hook: injects Xcode's active file path and
# current selection into the prompt context.
#
# Wire up in .claude/settings.json:
#   {
#     "hooks": {
#       "UserPromptSubmit": [
#         {
#           "hooks": [
#             { "type": "command", "command": "/ABS/PATH/TO/scripts/xcode-context-hook.sh" }
#           ]
#         }
#       ]
#     }
#   }
#
# Multi-window behavior: when exactly one Xcode window is open the hook uses
# it. When several are open the hook picks the window whose document path
# lives under Claude's cwd, so context from unrelated Xcode projects doesn't
# leak into the session. If no open Xcode window matches cwd the hook adds
# nothing.
#
# Selection is only attached when the chosen window is the currently focused
# Xcode window, since the AX selection API reads whichever editor has focus.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="${XCODE_CONTEXT_MCP_BIN:-${SCRIPT_DIR}/../.build/XcodeContextMCP.app/Contents/MacOS/xcode-context-mcp}"

if [ ! -x "$BIN" ]; then
    exit 0
fi

if ! pgrep -x Xcode >/dev/null 2>&1; then
    exit 0
fi

cwd="$(pwd -P)"
windows_output=$("$BIN" --windows 2>/dev/null || true)

if [ -z "$windows_output" ]; then
    exit 0
fi

paths=()
focused_flags=()
while IFS=$'\t' read -r foc pth; do
    [ -z "${pth:-}" ] && continue
    focused_flags+=("$foc")
    paths+=("$pth")
done <<< "$windows_output"

count=${#paths[@]}
if [ "$count" -eq 0 ]; then
    exit 0
fi

chosen_path=""
chosen_focused="0"

if [ "$count" -eq 1 ]; then
    chosen_path="${paths[0]}"
    chosen_focused="${focused_flags[0]}"
else
    for i in "${!paths[@]}"; do
        case "${paths[$i]}" in
            "$cwd"/*)
                chosen_path="${paths[$i]}"
                chosen_focused="${focused_flags[$i]}"
                break
                ;;
        esac
    done
fi

if [ -z "$chosen_path" ]; then
    exit 0
fi

echo "<xcode-context>"
echo "active-file: $chosen_path"
if [ "$chosen_focused" = "1" ]; then
    selection=$("$BIN" --selected-text 2>/dev/null || true)
    if [ -n "${selection:-}" ]; then
        printf "selected-text:\n%s\n" "$selection"
    fi
fi
echo "</xcode-context>"
