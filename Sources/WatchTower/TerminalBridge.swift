import AppKit

enum TTYListResult {
    case notRunning
    case tabs(Set<String>)
    case failed(ScriptError)
}

struct ScriptError: Error {
    let message: String

    /// macOS refused to let Watch Tower control Terminal (Automation permission).
    var notAuthorized: Bool {
        message.contains("-1743")
            || message.localizedCaseInsensitiveContains("not authorized")
            || message.localizedCaseInsensitiveContains("not allowed")
    }
}

/// Talks to Terminal.app with AppleScript: list tabs, jump to a tab, close a tab.
@MainActor
enum TerminalBridge {
    static let bundleID = "com.apple.Terminal"

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func isValidTTY(_ tty: String) -> Bool {
        tty.range(of: #"^/dev/ttys?[0-9]+$"#, options: .regularExpression) != nil
    }

    /// The ttys of every open Terminal tab.
    static func openTTYs() async -> TTYListResult {
        // Never use `tell application "Terminal"` when it isn't running: that would launch it.
        guard isRunning else { return .notRunning }
        switch await runScript(listScript) {
        case .success(let output):
            let ttys = output.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return .tabs(Set(ttys))
        case .failure(let error):
            return .failed(error)
        }
    }

    /// Brings the Terminal window and tab for `tty` to the front.
    static func focus(tty: String) async -> Bool {
        guard isValidTTY(tty), isRunning else { return false }
        if case .success(let output) = await runScript(focusScript, args: [tty]) {
            return output == "ok"
        }
        return false
    }

    static func activateTerminal() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate(options: [.activateIgnoringOtherApps])
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// Closes the tab for `tty`. First tries ⌘W (needs Accessibility). If that isn't allowed and
    /// claude is no longer running in the tab, types `exit` into the shell instead.
    static func closeTab(tty: String, allowExitFallback: Bool) async -> Bool {
        guard isValidTTY(tty), isRunning else { return false }
        if case .success(let output) = await runScript(closeScript, args: [tty, "keys"]) {
            return output == "closed" || output == "notfound"
        }
        guard allowExitFallback else { return false }
        if case .success(let output) = await runScript(closeScript, args: [tty, "exit"]) {
            return output == "closed" || output == "notfound"
        }
        return false
    }

    /// Types `text` followed by Return into the tab, as if you typed it.
    /// An empty string just presses Return (which accepts Claude's highlighted "Yes").
    static func sendText(_ text: String, tty: String) async -> Bool {
        guard isValidTTY(tty), isRunning else { return false }
        let clean = text.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        if case .success(let output) = await runScript(sendTextScript, args: [tty, clean]) {
            return output == "ok"
        }
        return false
    }

    /// Brings the tab to the front and presses Esc (declines Claude's permission request).
    static func pressEscape(tty: String) async -> Bool {
        guard isValidTTY(tty), isRunning else { return false }
        if case .success(let output) = await runScript(escapeScript, args: [tty]) {
            return output == "ok"
        }
        return false
    }

    /// Opens Terminal in `path` and starts `command` (normally `claude`) in a new tab or window.
    static func newSession(path: String, command: String, inNewTab: Bool) async -> Bool {
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "claude" : command
        if inNewTab, case .success = await runScript(newSessionScript, args: [path, cmd, "tab"]) {
            return true
        }
        if case .success = await runScript(newSessionScript, args: [path, cmd, "window"]) {
            return true
        }
        return false
    }

    // MARK: - Running AppleScript

    /// Runs an AppleScript with /usr/bin/osascript off the main thread.
    /// Arguments are passed to the script's `run` handler, never pasted into the source.
    nonisolated static func runScript(_ source: String, args: [String] = []) async -> Result<String, ScriptError> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let scriptFile = FileManager.default.temporaryDirectory
                    .appendingPathComponent("watchtower-\(UUID().uuidString).applescript")
                defer { try? FileManager.default.removeItem(at: scriptFile) }
                do {
                    try source.write(to: scriptFile, atomically: true, encoding: .utf8)
                } catch {
                    continuation.resume(returning: .failure(ScriptError(message: error.localizedDescription)))
                    return
                }

                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = [scriptFile.path] + args
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: .failure(ScriptError(message: error.localizedDescription)))
                    return
                }
                // A hung osascript would otherwise block tab checks until relaunch. Generous,
                // because the first run can sit behind the macOS Automation prompt.
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
                defer { timeout.cancel() }
                let out = outPipe.fileHandleForReading.readDataToEndOfFile()
                let err = errPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()

                if process.terminationStatus == 0 {
                    let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: .success(text))
                } else {
                    continuation.resume(returning: .failure(ScriptError(message: String(decoding: err, as: UTF8.self))))
                }
            }
        }
    }

    // MARK: - Scripts

    private static let listScript = """
    set out to {}
    tell application "Terminal"
        repeat with w in windows
            try
                set out to out & (tty of every tab of w)
            end try
        end repeat
    end tell
    set AppleScript's text item delimiters to linefeed
    return out as text
    """

    /// Finds the tab by tty, then works only with the window's fixed id, because
    /// "window 2" can point at a different window as soon as the order changes.
    private static let findTabHandler = """
    on findTab(targetTTY)
        tell application "Terminal"
            repeat with w in (every window)
                try
                    set wid to id of w
                    set tabCount to count of tabs of window id wid
                    repeat with i from 1 to tabCount
                        if (tty of tab i of window id wid) is targetTTY then
                            return {wid, i}
                        end if
                    end repeat
                end try
            end repeat
        end tell
        return missing value
    end findTab

    on bringToFront(wid, i)
        tell application "Terminal"
            try
                set miniaturized of window id wid to false
            end try
            set selected tab of window id wid to tab i of window id wid
            activate
            set index of window id wid to 1
            try
                set frontmost of window id wid to true
            end try
        end tell
        -- Make it the key window too (uses System Events; skipped if not allowed).
        try
            tell application "System Events" to tell process "Terminal"
                perform action "AXRaise" of window 1
            end tell
        end try
        delay 0.15
        tell application "Terminal"
            if index of window id wid is not 1 then set index of window id wid to 1
        end tell
    end bringToFront
    """

    private static let focusScript = findTabHandler + """

    on run argv
        set found to findTab(item 1 of argv)
        if found is missing value then return "notfound"
        bringToFront(item 1 of found, item 2 of found)
        return "ok"
    end run
    """

    private static let sendTextScript = findTabHandler + """

    on run argv
        set found to findTab(item 1 of argv)
        if found is missing value then return "notfound"
        set wid to item 1 of found
        set i to item 2 of found
        tell application "Terminal" to do script (item 2 of argv) in tab i of window id wid
        return "ok"
    end run
    """

    private static let escapeScript = findTabHandler + """

    on run argv
        set found to findTab(item 1 of argv)
        if found is missing value then return "notfound"
        bringToFront(item 1 of found, item 2 of found)
        delay 0.3
        tell application "Terminal"
            if (tty of selected tab of front window) is not (item 1 of argv) then error "Wrong tab in front"
        end tell
        tell application "System Events"
            if frontmost of process "Terminal" is false then error "Terminal is not frontmost"
            key code 53
        end tell
        return "ok"
    end run
    """

    private static let newSessionScript = """
    on run argv
        set projectPath to item 1 of argv
        set userCommand to item 2 of argv
        set mode to item 3 of argv
        set fullCommand to "cd " & quoted form of projectPath & " && " & userCommand
        tell application "Terminal"
            activate
            if mode is "tab" and (count of windows) > 0 then
                delay 0.2
                tell application "System Events"
                    if frontmost of process "Terminal" is false then error "Terminal is not frontmost"
                    keystroke "t" using command down
                end tell
                delay 0.4
                do script fullCommand in selected tab of front window
            else
                do script fullCommand
            end if
        end tell
        return "ok"
    end run
    """

    private static let closeScript = findTabHandler + """

    on run argv
        set found to findTab(item 1 of argv)
        if found is missing value then return "notfound"
        set wid to item 1 of found
        set i to item 2 of found
        if (item 2 of argv) is "exit" then
            tell application "Terminal" to do script "exit" in tab i of window id wid
            return "closed"
        end if
        bringToFront(wid, i)
        delay 0.3
        tell application "Terminal"
            if (tty of selected tab of front window) is not (item 1 of argv) then error "Wrong tab in front"
        end tell
        tell application "System Events"
            if frontmost of process "Terminal" is false then error "Terminal is not frontmost"
            keystroke "w" using command down
        end tell
        return "closed"
    end run
    """
}
