import Foundation

/// One thing that happened in a session, kept for the end-of-day summary.
struct DayEntry: Codable {
    var time: Date
    var session: String     // session key (tab)
    var name: String        // session name at the time
    var kind: String        // prompt, finished, edit, command, approval, problem
    var text: String
}

/// Stores DayEntries in ~/.watchtower/history/<yyyy-MM-dd>.json.
@MainActor
final class HistoryStore {
    static let retentionDays = 30

    private var cache: [String: [DayEntry]] = [:]
    private var dirty: Set<String> = []
    private var dir: URL { HookInstaller.baseDir.appendingPathComponent("history", isDirectory: true) }

    func record(_ entry: DayEntry) {
        let key = DayKey.string(for: entry.time)
        load(key)
        cache[key, default: []].append(entry)
        dirty.insert(key)
    }

    func entries(for day: String) -> [DayEntry] {
        load(day)
        return cache[day] ?? []
    }

    /// Makes what's on disk private to this user and deletes days past the retention limit.
    func secureAndPrune() {
        let fm = FileManager.default
        let base = HookInstaller.baseDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in [base, dir] { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        let state = base.appendingPathComponent("state-v2.json")
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: state.path)

        let cutoff = DayKey.string(for: Date().addingTimeInterval(-Double(Self.retentionDays) * 86400))
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
            guard name.range(of: #"^\d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression) != nil else { continue }
            let url = dir.appendingPathComponent(name)
            let day = String(name.dropLast(5))
            if day < cutoff {
                try? fm.removeItem(at: url)
                cache[day] = nil
            } else {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
    }

    func flush() {
        guard !dirty.isEmpty else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        for key in dirty {
            if let data = try? encoder.encode(cache[key] ?? []) {
                let url = dir.appendingPathComponent("\(key).json")
                try? data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
        dirty.removeAll()
    }

    private func load(_ key: String) {
        guard cache[key] == nil else { return }
        let url = dir.appendingPathComponent("\(key).json")
        if let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([DayEntry].self, from: data) {
            cache[key] = list
        } else {
            cache[key] = []
        }
    }
}

/// Builds the Markdown end-of-day summary.
enum SummaryBuilder {
    static func build(title: String, entries: [DayEntry], tokens: TokenUsage, rates: CostRates) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm"

        var lines = ["# Claude Code — \(title)", ""]
        guard !entries.isEmpty else {
            lines.append("No Claude Code activity was recorded for this day.")
            return lines.joined(separator: "\n")
        }

        let bySession = Dictionary(grouping: entries, by: \.session)
        let prompts = entries.filter { $0.kind == "prompt" }.count
        let finished = entries.filter { $0.kind == "finished" }.count
        let files = Set(entries.filter { $0.kind == "edit" }.map(\.text)).count
        let commands = entries.filter { $0.kind == "command" }.count

        lines.append("**\(bySession.count) session\(bySession.count == 1 ? "" : "s") · \(prompts) prompts · \(finished) finished turns · \(files) files edited · \(commands) commands run**")
        if tokens.total > 0 {
            var line = "Tokens: \(Format.tokens(tokens.total)) (input \(Format.tokens(tokens.input)), output \(Format.tokens(tokens.output)), cache write \(Format.tokens(tokens.cacheWrite)), cache read \(Format.tokens(tokens.cacheRead)))"
            if rates.isSet { line += " · estimated cost \(Format.dollars(tokens.cost(rates)))" }
            lines.append(line)
        }
        lines.append("")

        let ordered = bySession.values.sorted { ($0.first?.time ?? .distantPast) < ($1.first?.time ?? .distantPast) }
        for group in ordered {
            let name = group.last?.name ?? "Session"
            let first = group.first.map { timeFormatter.string(from: $0.time) } ?? ""
            let last = group.last.map { timeFormatter.string(from: $0.time) } ?? ""
            lines.append("## \(name)  (\(first)–\(last))")

            let sessionPrompts = group.filter { $0.kind == "prompt" }
            for prompt in sessionPrompts {
                lines.append("- \(timeFormatter.string(from: prompt.time))  \(prompt.text)")
            }
            if sessionPrompts.isEmpty { lines.append("- No prompts recorded") }

            var editedOrder: [String] = []
            for entry in group where entry.kind == "edit" && !editedOrder.contains(entry.text) {
                editedOrder.append(entry.text)
            }
            if !editedOrder.isEmpty {
                let shown = editedOrder.prefix(10).map { ($0 as NSString).lastPathComponent }
                let more = editedOrder.count > 10 ? " and \(editedOrder.count - 10) more" : ""
                lines.append("")
                lines.append("Files edited (\(editedOrder.count)): \(shown.joined(separator: ", "))\(more)")
            }
            let sessionCommands = group.filter { $0.kind == "command" }.count
            let doneTurns = group.filter { $0.kind == "finished" }.count
            let problems = group.filter { $0.kind == "problem" }.count
            var tail = "\(doneTurns) finished turn\(doneTurns == 1 ? "" : "s") · \(sessionCommands) command\(sessionCommands == 1 ? "" : "s")"
            if problems > 0 { tail += " · \(problems) problem\(problems == 1 ? "" : "s")" }
            lines.append(tail)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
