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

    private static func info(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    /// When the process started. Together with the pid this identifies one process.
    static func startTime(_ pid: Int32) -> Double? {
        info(pid).map { Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1_000_000 }
    }

    static func looksLikeClaude(_ pid: Int32) -> Bool {
        guard let path = executablePath(pid)?.lowercased() else { return false }
        return path.contains("claude") || path.hasSuffix("/node") || path.hasSuffix("/bun")
    }

    /// Alive, claude-like and, if we know when it started, still the same process.
    static func isClaudeRunning(_ pid: Int32, startedAt: Double?) -> Bool {
        guard isAlive(pid), looksLikeClaude(pid) else { return false }
        guard let startedAt else { return true }
        guard let actual = startTime(pid) else { return false }
        return abs(actual - startedAt) < 0.01
    }

    /// True if `pid` is in the foreground of `tty`, i.e. it's what receives anything typed there.
    static func isForeground(_ pid: Int32, tty: String) -> Bool {
        var st = stat()
        guard stat(tty, &st) == 0, let info = info(pid) else { return false }
        return info.e_tdev == UInt32(bitPattern: st.st_rdev) && info.pbi_pgid == info.e_tpgid
    }

    /// True if nothing is running on `tty` except login and shells sitting at a prompt.
    /// Fails closed: if we can't tell, the answer is false.
    static func isIdle(tty: String) -> Bool {
        let name = (tty as NSString).lastPathComponent
        guard let output = Shell.run("/bin/ps", ["-t", name, "-o", "args="]) else { return false }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.isEmpty else { return false }
        let idle = #"^((/usr/bin/)?login( .*)?|-?(/\S*/)?(zsh|bash|fish|sh)( -(l|i|il|li|-login))*|\S*gitstatusd\S*( .*)?)$"#
        return lines.allSatisfy { $0.range(of: idle, options: .regularExpression) != nil }
    }

    /// Asks claude to quit (SIGTERM), then forces it after 2 seconds if it's still the same process.
    static func terminate(_ pid: Int32, startedAt: Double) async {
        await Task.detached {
            guard isClaudeRunning(pid, startedAt: startedAt) else { return }
            kill(pid, SIGTERM)
            for _ in 0..<20 {
                if !isClaudeRunning(pid, startedAt: startedAt) { return }
                usleep(100_000)
            }
            if isClaudeRunning(pid, startedAt: startedAt) { kill(pid, SIGKILL) }
        }.value
    }
}
