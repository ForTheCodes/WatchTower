import Darwin
import Foundation

enum ProcessUtil {
    static func isAlive(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    /// Guards against acting on an unrelated process that reused an old pid.
    static func looksLikeClaude(_ pid: Int32) -> Bool {
        guard let path = executablePath(pid)?.lowercased() else { return false }
        return path.contains("claude") || path.hasSuffix("/node") || path.hasSuffix("/bun")
    }

    /// Alive and still a claude-like process.
    static func isClaudeRunning(_ pid: Int32) -> Bool {
        isAlive(pid) && looksLikeClaude(pid)
    }

    /// Asks claude to quit (SIGTERM), then forces it after 2 seconds.
    static func terminate(_ pid: Int32) async {
        await Task.detached {
            kill(pid, SIGTERM)
            for _ in 0..<20 {
                if !isAlive(pid) { return }
                usleep(100_000)
            }
            kill(pid, SIGKILL)
        }.value
    }
}
