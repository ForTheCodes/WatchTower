import Foundation

// Everything here runs off the main thread and only reads files or runs read-only commands.

/// Runs a command and returns its standard output, or nil if it failed.
enum Shell {
    static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Transcript (token usage)

struct TranscriptDelta {
    var newOffset: UInt64
    var restarted = false
    var committed: [(id: String, day: String, usage: TokenUsage)] = []
    var pendingID: String?
    var pendingUsage: TokenUsage
    var pendingDay: String?
    var contextTokens: Int?
    var model: String?
}

/// Reads the new lines of a Claude Code transcript (~/.claude/projects/…/<session>.jsonl)
/// and adds up the token usage Claude reported for each reply.
enum TranscriptReader {
    static func read(path: String, from offset: UInt64,
                     pendingID: String?, pendingUsage: TokenUsage, pendingDay: String?) -> TranscriptDelta? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let start = size < offset ? 0 : offset   // the file was replaced: start over
        var delta = TranscriptDelta(newOffset: start, pendingID: pendingID,
                                    pendingUsage: pendingUsage, pendingDay: pendingDay)
        if size < offset {
            delta.restarted = true
            delta.pendingID = nil
            delta.pendingUsage = TokenUsage()
            delta.pendingDay = nil
        }
        guard size > start else { return delta }

        do { try handle.seek(toOffset: start) } catch { return nil }
        let toRead = Int(min(size - start, 64 * 1024 * 1024))
        let data = handle.readData(ofLength: toRead)
        // Only use complete lines; a half-written last line is read next time.
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return delta }
        let chunk = data[data.startIndex...lastNewline]
        delta.newOffset = start + UInt64(chunk.count)

        for line in chunk.split(separator: 0x0A) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { continue }

            let tokens = TokenUsage(
                input: number(usage["input_tokens"]),
                output: number(usage["output_tokens"]),
                cacheWrite: number(usage["cache_creation_input_tokens"]),
                cacheRead: number(usage["cache_read_input_tokens"])
            )
            let id = message["id"] as? String ?? object["uuid"] as? String ?? UUID().uuidString
            let day = DayKey.date(fromISO: object["timestamp"] as? String).map(DayKey.string(for:)) ?? DayKey.today

            // One reply is written as several lines with the same id; the last one has the final count.
            if id == delta.pendingID {
                delta.pendingUsage = tokens
            } else {
                if let finishedID = delta.pendingID, let pendingDay = delta.pendingDay {
                    delta.committed.append((finishedID, pendingDay, delta.pendingUsage))
                }
                delta.pendingID = id
                delta.pendingUsage = tokens
                delta.pendingDay = day
            }
            delta.contextTokens = tokens.input + tokens.cacheWrite + tokens.cacheRead
            if let model = message["model"] as? String, !model.hasPrefix("<") { delta.model = model }
        }
        return delta
    }

    private static func number(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }
}

// MARK: - CPU and memory per session

enum ProcessTree {
    /// For each (session id, claude pid), the CPU % and memory of claude plus everything it started.
    static func sample(roots: [(String, Int32)]) -> [String: ResourceUsage] {
        guard !roots.isEmpty, let output = Shell.run("/bin/ps", ["-A", "-o", "pid=,ppid=,pcpu=,rss="]) else { return [:] }

        var children: [Int32: [Int32]] = [:]
        var stats: [Int32: (cpu: Double, rssKB: Double)] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " })
            guard parts.count >= 4,
                  let pid = Int32(parts[0]), let ppid = Int32(parts[1]),
                  let cpu = Double(parts[2]), let rss = Double(parts[3]) else { continue }
            children[ppid, default: []].append(pid)
            stats[pid] = (cpu, rss)
        }

        var result: [String: ResourceUsage] = [:]
        for (sessionID, root) in roots where stats[root] != nil {
            var cpu = 0.0, rss = 0.0
            var stack = [root]
            var seen = Set<Int32>()
            while let pid = stack.popLast() {
                guard seen.insert(pid).inserted else { continue }
                if let s = stats[pid] { cpu += s.cpu; rss += s.rssKB }
                stack.append(contentsOf: children[pid] ?? [])
            }
            result[sessionID] = ResourceUsage(cpuPercent: cpu, memoryMB: rss / 1024)
        }
        return result
    }
}

// MARK: - Git

enum GitReader {
    /// The real git binary. /usr/bin/git is a shim that execs another program, which the sandbox would block.
    private static let gitPath: String? = Shell.run("/usr/bin/xcrun", ["-f", "git"])?
        .trimmingCharacters(in: .whitespacesAndNewlines)

    /// A repository's own config can tell `git status` to run programs (core.fsmonitor, clean filters
    /// and others), and we run it in directories we don't control. So git gets a sandbox in which it
    /// can't run anything but itself, write files or use the network.
    private static let sandboxProfile = """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (literal "/dev/null"))
        (deny process-exec*)
        (allow process-exec (literal (param "GIT")))
        """

    static func info(for path: String) -> GitInfo? {
        guard FileManager.default.fileExists(atPath: path), let git = gitPath, !git.isEmpty,
              let output = Shell.run("/usr/bin/sandbox-exec", [
                  "-D", "GIT=\(git)", "-p", sandboxProfile,
                  git, "-c", "core.fsmonitor=false", "--no-optional-locks", "-C", path,
                  "status", "--porcelain=v1", "-b", "--ignore-submodules=all",
              ]) else { return nil }
        let lines = output.split(whereSeparator: \.isNewline)
        guard let first = lines.first, first.hasPrefix("## ") else { return nil }

        var branch = String(first.dropFirst(3))
        if branch.hasPrefix("No commits yet on ") { branch = String(branch.dropFirst("No commits yet on ".count)) }
        if let range = branch.range(of: "...") { branch = String(branch[..<range.lowerBound]) }
        if let space = branch.firstIndex(of: " ") { branch = String(branch[..<space]) }
        return GitInfo(branch: branch, changedFiles: lines.count - 1)
    }
}
