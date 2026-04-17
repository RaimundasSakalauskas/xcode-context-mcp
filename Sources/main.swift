import Cocoa
import ApplicationServices
import MCP

let xcodeBundleID = "com.apple.dt.Xcode"

// MARK: - Accessibility helpers

// Check (and optionally prompt for) Accessibility permission.
// We pass the option key as a literal string instead of dereferencing
// `kAXTrustedCheckOptionPrompt`, which Swift 6 strict-concurrency flags as
// non-Sendable shared state.
func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
    let options: CFDictionary = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
}

// Find the running Xcode app (if any).
func findXcode() -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == xcodeBundleID }
}

// Read a single attribute as CFTypeRef.
func axCopyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    guard err == .success else { return nil }
    return value
}

// Convert Xcode's kAXDocument value (a file URL string) to a filesystem path.
func pathFromAXDocument(_ raw: Any?) -> String? {
    guard let raw else { return nil }
    if let s = raw as? String {
        if let url = URL(string: s), url.isFileURL {
            return url.path
        }
        return s
    }
    return nil
}

// Describe a single Xcode window: title + document path (if any).
struct XcodeWindowInfo {
    let title: String?
    let documentPath: String?
}

func info(for window: AXUIElement) -> XcodeWindowInfo {
    let title = axCopyAttribute(window, kAXTitleAttribute as String) as? String
    let doc = pathFromAXDocument(axCopyAttribute(window, kAXDocumentAttribute as String))
    return XcodeWindowInfo(title: title, documentPath: doc)
}

// Get the Xcode app's AXUIElement, checking permission first.
func xcodeAXApp() throws -> AXUIElement {
    guard hasAccessibilityPermission() else {
        throw NSError(
            domain: "XcodeMCP",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Accessibility permission denied. Grant access in System Settings > Privacy & Security > Accessibility."]
        )
    }
    guard let xcode = findXcode() else {
        throw NSError(
            domain: "XcodeMCP",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Xcode is not currently running."]
        )
    }
    return AXUIElementCreateApplication(xcode.processIdentifier)
}

// MARK: - Tool implementations

func getActiveFile() throws -> (path: String?, windowTitle: String?) {
    let axApp = try xcodeAXApp()
    guard let window = axCopyAttribute(axApp, kAXFocusedWindowAttribute as String) else {
        throw NSError(
            domain: "XcodeMCP",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "No focused Xcode window."]
        )
    }
    let windowElement = window as! AXUIElement
    let i = info(for: windowElement)
    return (i.documentPath, i.title)
}

func getSelectedText() throws -> String? {
    let axApp = try xcodeAXApp()
    guard let focused = axCopyAttribute(axApp, kAXFocusedUIElementAttribute as String) else {
        return nil
    }
    let element = focused as! AXUIElement
    return axCopyAttribute(element, kAXSelectedTextAttribute as String) as? String
}

struct XcodeWindow {
    let path: String
    let title: String?
    let isFocused: Bool
}

// Returns every Xcode window that has an associated document path, along with
// whether it's the currently focused window. Used by the CLI's `--windows`
// flag to let the hook script pick the window matching Claude's cwd when
// multiple Xcode projects are open at once.
func listXcodeWindows() throws -> [XcodeWindow] {
    let axApp = try xcodeAXApp()
    guard let windows = axCopyAttribute(axApp, kAXWindowsAttribute as String) as? [AXUIElement] else {
        return []
    }
    let focusedRaw = axCopyAttribute(axApp, kAXFocusedWindowAttribute as String)
    let focusedElement = focusedRaw as! AXUIElement?
    return windows.compactMap { window in
        let i = info(for: window)
        guard let path = i.documentPath else { return nil }
        let isFocused = focusedElement.map { CFEqual(window, $0) } ?? false
        return XcodeWindow(path: path, title: i.title, isFocused: isFocused)
    }
}

// MARK: - MCP server

class XcodeMCPServer: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Foundation.Notification) {
        Task {
            await startMCPServer()
        }
    }

    private func startMCPServer() async {
        // Gently nudge the user to grant accessibility permission on first launch.
        // Prompt is only shown once per bundle identity; subsequent calls are silent.
        _ = hasAccessibilityPermission(prompt: true)

        let server = Server(
            name: "xcode-context-mcp",
            version: "1.0.0",
            capabilities: .init(tools: .init())
        )

        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: [
                Tool(
                    name: "get_active_file",
                    description: "Returns the file path currently visible in Xcode's focused editor window, plus the window title.",
                    inputSchema: [
                        "type": "object",
                        "properties": [:],
                    ]
                ),
                Tool(
                    name: "get_selected_text",
                    description: "Returns the text currently selected in Xcode's focused editor (empty string if nothing is selected).",
                    inputSchema: [
                        "type": "object",
                        "properties": [:],
                    ]
                ),
            ])
        }

        await server.withMethodHandler(CallTool.self) { params in
            do {
                switch params.name {
                    case "get_active_file":
                        let (path, title) = try getActiveFile()
                        let lines = [
                            "activeFile: \(path ?? "<none>")",
                            "windowTitle: \(title ?? "<none>")",
                        ]
                        return CallTool.Result(content: [.text(lines.joined(separator: "\n"))])

                    case "get_selected_text":
                        let selection = try getSelectedText() ?? ""
                        return CallTool.Result(content: [.text(selection)])

                    default:
                        throw MCPError.invalidParams("Unknown tool: \(params.name)")
                }
            } catch {
                return CallTool.Result(
                    content: [.text(error.localizedDescription)],
                    isError: true
                )
            }
        }

        do {
            let transport = StdioTransport()
            try await server.start(transport: transport)
            await server.waitUntilCompleted()
        } catch {
            fputs("MCP server error: \(error.localizedDescription)\n", stderr)
            await NSApplication.shared.terminate(nil)
        }
    }
}

// MARK: - Entry point

// One-shot CLI mode: used by the UserPromptSubmit hook script so it can reuse
// the AX code path instead of going through MCP or AppleScript (the latter
// can't read Xcode's text selection at all).
let args = CommandLine.arguments
if args.count > 1 {
    switch args[1] {
    case "--active-file":
        do {
            if let path = try getActiveFile().path { print(path) }
            exit(0)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    case "--selected-text":
        do {
            if let text = try getSelectedText(), !text.isEmpty { print(text) }
            exit(0)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    case "--windows":
        do {
            // Tab-separated: "<focused 0|1>\t<path>"; one window per line.
            // Windows without a document path are omitted.
            for w in try listXcodeWindows() {
                print("\(w.isFocused ? 1 : 0)\t\(w.path)")
            }
            exit(0)
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    case "--help", "-h":
        print("""
        xcode-context-mcp — MCP server for inspecting Xcode

        Usage:
          xcode-context-mcp                  Run MCP server on stdio (default).
          xcode-context-mcp --active-file    Print the focused editor's file path, then exit.
          xcode-context-mcp --selected-text  Print the current selection, then exit.
          xcode-context-mcp --windows        List open Xcode windows as "<focused 0|1>\\t<path>".
        """)
        exit(0)
    default:
        fputs("Unknown argument: \(args[1])\n", stderr)
        exit(2)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = XcodeMCPServer()
app.delegate = delegate
app.run()
