import Foundation

/// Installs and removes the Claude Code hooks that report session activity to Watch Tower.
///
/// Each claude session runs `~/.watchtower/hook.sh <Event>` on every hook event. The script
/// writes one small JSON file into `~/.watchtower/events/`, which the app reads and deletes.
enum HookInstaller {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static var baseDir: URL { home.appendingPathComponent(".watchtower", isDirectory: true) }
    static var eventsDir: URL { baseDir.appendingPathComponent("events", isDirectory: true) }
    static var scriptURL: URL { baseDir.appendingPathComponent("hook.sh") }
    static var pidFileURL: URL { baseDir.appendingPathComponent("app.pid") }
    static var settingsURL: URL { home.appendingPathComponent(".claude/settings.json") }
    static var backupURL: URL { home.appendingPathComponent(".claude/settings.json.watchtower-backup") }

    /// Every hook command we add contains this, which is how we find our own entries again.
    static let marker = ".watchtower/hook.sh"

    static let hookEvents = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
        "Notification", "Stop", "SubagentStop", "PreCompact", "SessionEnd",
    ]
    private static let toolEvents: Set<String> = ["PreToolUse", "PostToolUse"]

    enum InstallError: LocalizedError {
        case unreadableSettings(String)
        case unexpectedShape(String)

        var errorDescription: String? {
            switch self {
            case .unreadableSettings(let why):
                return "Couldn't read ~/.claude/settings.json (\(why)). Nothing was changed. Fix the file, then try again."
            case .unexpectedShape(let key):
                return "The \"\(key)\" entry in ~/.claude/settings.json isn't in the format Claude Code uses. Nothing was changed."
            }
        }
    }

    // MARK: - Status

    static func isInstalled() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: scriptURL.path),
              let root = try? readSettings(),
              let hooks = root["hooks"] as? [String: Any] else { return false }
        return hookEvents.allSatisfy { event in
            (hooks[event] as? [[String: Any]])?.contains(where: isOurs) ?? false
        }
    }

    // MARK: - Install / remove

    static func install() throws {
        let fm = FileManager.default
        var root: [String: Any]
        do { root = try readSettings() } catch { throw InstallError.unreadableSettings(error.localizedDescription) }

        try fm.createDirectory(at: eventsDir, withIntermediateDirectories: true)
        try hookScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        if fm.fileExists(atPath: settingsURL.path) {
            // Keep the very first backup: it's the user's settings from before Watch Tower.
            if !fm.fileExists(atPath: backupURL.path) {
                try fm.copyItem(at: settingsURL, to: backupURL)
            }
        } else {
            try fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        var hooks: [String: Any]
        if let existing = root["hooks"] {
            guard let dict = existing as? [String: Any] else { throw InstallError.unexpectedShape("hooks") }
            hooks = dict
        } else {
            hooks = [:]
        }

        let command = "\"\(scriptURL.path)\""
        for event in hookEvents {
            var groups: [[String: Any]] = []
            if let existing = hooks[event] {
                guard let list = existing as? [[String: Any]] else { throw InstallError.unexpectedShape("hooks.\(event)") }
                groups = list.filter { !isOurs($0) }
            }
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": "\(command) \(event)", "timeout": 10]],
            ]
            if toolEvents.contains(event) { group["matcher"] = "*" }
            groups.append(group)
            hooks[event] = groups
        }
        root["hooks"] = hooks
        try writeSettings(root)
    }

    static func uninstall() throws {
        var root: [String: Any]
        do { root = try readSettings() } catch { throw InstallError.unreadableSettings(error.localizedDescription) }

        if var hooks = root["hooks"] as? [String: Any] {
            for (event, value) in hooks {
                guard let groups = value as? [[String: Any]] else { continue }
                let kept = groups.filter { !isOurs($0) }
                if kept.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = kept }
            }
            if hooks.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = hooks }
            try writeSettings(root)
        }
        try? FileManager.default.removeItem(at: scriptURL)
    }

    // MARK: - Helpers

    private static func isOurs(_ group: [String: Any]) -> Bool {
        guard let entries = group["hooks"] as? [[String: Any]] else { return false }
        return entries.contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    private static func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        let data = try Data(contentsOf: settingsURL)
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [:]
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InstallError.unreadableSettings("it isn't a JSON object")
        }
        return object
    }

    private static func writeSettings(_ root: [String: Any]) throws {
        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        // Write through a symlink (dotfiles setups) instead of replacing it with a regular file.
        try data.write(to: settingsURL.resolvingSymlinksInPath(), options: .atomic)
    }

    // MARK: - The hook script

    /// Runs inside every claude session for each hook event. It must be fast and must always
    /// exit 0, because a hook that fails or exits 2 could interfere with Claude.
    static let hookScript = #"""
#!/bin/bash
# Watch Tower hook: reports Claude Code session events to the Watch Tower app.
# Installed by Watch Tower. Safe to delete; remove it from Watch Tower's Settings.
# Always exits 0 so it can never block or change what Claude does.

EVENT="${1:-unknown}"
BASE="$HOME/.watchtower"
DIR="$BASE/events"

# Read the event JSON Claude sends on stdin.
PAYLOAD="$(cat)"
[ -z "$PAYLOAD" ] && PAYLOAD='{}'

# Only record events while the Watch Tower app is running.
APP_PID="$(cat "$BASE/app.pid" 2>/dev/null)"
if [ -z "$APP_PID" ] || ! kill -0 "$APP_PID" 2>/dev/null; then
  exit 0
fi

mkdir -p "$DIR" 2>/dev/null

# Walk up the process tree to find the Terminal tab (tty) and the claude process.
TTY=""
CPID=""
pid=$PPID
i=0
while [ -n "$pid" ] && [ "$pid" -gt 1 ] 2>/dev/null && [ $i -lt 15 ]; do
  info="$(ps -o tty= -o ppid= -p "$pid" 2>/dev/null)" || break
  t="$(echo "$info" | awk '{print $1}')"
  pp="$(echo "$info" | awk '{print $2}')"
  if [ -z "$TTY" ]; then
    case "$t" in tty*) TTY="/dev/$t" ;; esac
  fi
  if [ -z "$CPID" ]; then
    args="$(ps -o args= -p "$pid" 2>/dev/null)"
    first="$(echo "$args" | awk '{print $1}')"
    second="$(echo "$args" | awk '{print $2}')"
    case "$(basename "$first" 2>/dev/null)" in
      claude) CPID="$pid" ;;
      node|bun)
        case "$second" in *claude*) CPID="$pid" ;; esac ;;
    esac
  fi
  [ -n "$TTY" ] && [ -n "$CPID" ] && break
  pid="$pp"
  i=$((i + 1))
done
[ -z "$CPID" ] && CPID="null"

NOW="$(date +%s)"
TMP="$(mktemp "$DIR/.tmp.XXXXXX" 2>/dev/null)" || exit 0
printf '{"wt_event":"%s","wt_tty":"%s","wt_pid":%s,"wt_time":%s,"payload":%s}\n' \
  "$EVENT" "$TTY" "$CPID" "$NOW" "$PAYLOAD" > "$TMP" 2>/dev/null
mv "$TMP" "$DIR/$NOW-$$.json" 2>/dev/null
exit 0
"""#
}
