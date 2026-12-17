import AppKit
import ApplicationServices
import Foundation

enum AlertKind {
    case approval, finished, errored, looping, quiet
}

struct SessionAlert {
    let kind: AlertKind
    let session: Session
    let message: String
}

/// The list of claude sessions and everything that changes it.
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var now = Date()
    @Published var hooksInstalled = HookInstaller.isInstalled()
    @Published var terminalAccessProblem = false
    @Published var notice: String?
    @Published private(set) var accessibilityAllowed = AXIsProcessTrusted()
    @Published private(set) var resources: [String: ResourceUsage] = [:]   // by session id
    @Published private(set) var git: [String: GitInfo] = [:]                // by project path
    @Published private(set) var tokenLedger: [String: TokenUsage] = [:]     // finished replies, by day
    @Published private(set) var recentProjects: [String] = []

    /// Set by the app so each check reads any pending hook events first.
    var drainEvents: (() -> Void)?
    var onAlert: ((SessionAlert) -> Void)?
    var onBadgeChange: ((Int) -> Void)?

    let history = HistoryStore()

    private let settings: AppSettings
    private var timer: Timer?
    private var checking = false
    private var sampling = false
    private var tickCount = 0
    private var recentlyPurged: [String: Date] = [:]
    private var quietAlerted: Set<String> = []
    private var transcriptBusy: Set<String> = []
    private var lastTranscriptRead: [String: Date] = [:]
    private var lastBadge = -1
    private var countedMessages: [String: String] = [:]   // message id -> day, already in the ledger
    private var stateURL: URL { HookInstaller.baseDir.appendingPathComponent("state-v2.json") }

    private struct Persisted: Codable {
        var sessions: [Session]
        var tokenLedger: [String: TokenUsage]
        var recentProjects: [String]
        var countedMessages: [String: String]?
    }

    init(settings: AppSettings) {
        self.settings = settings
    }

    func start() {
        history.secureAndPrune()
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    // MARK: - Derived values

    func status(of session: Session) -> DisplayStatus {
        switch session.state {
        case .needsApproval: return .needsApproval
        case .errored: return .errored
        case .finished: return .finished
        case .ended: return .ended
        case .ready: return .ready
        case .working:
            if session.looping { return .looping }
            let quietAfter = Double(max(1, settings.idleMinutes)) * 60
            return now.timeIntervalSince(session.lastEventAt) >= quietAfter ? .quiet : .working
        }
    }

    private func ordered(_ list: [Session]) -> [Session] {
        list.sorted { a, b in
            let sa = status(of: a), sb = status(of: b)
            if sa.rank != sb.rank { return sa.rank < sb.rank }
            if sa.needsYou { return a.stateSince < b.stateSince }   // longest-waiting first
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
    }

    var sortedSessions: [Session] { ordered(sessions) }

    func sections(groupBy: GroupBy) -> [SessionSection] {
        var result: [SessionSection] = []
        let pinned = ordered(sessions.filter(\.pinned))
        let rest = sessions.filter { !$0.pinned }
        if !pinned.isEmpty { result.append(SessionSection(id: "pinned", title: "Pinned", sessions: pinned)) }

        switch groupBy {
        case .off:
            if !rest.isEmpty {
                result.append(SessionSection(id: "all", title: pinned.isEmpty ? nil : "Other sessions", sessions: ordered(rest)))
            }
        case .project:
            let groups = Dictionary(grouping: rest, by: \.projectName)
            for name in groups.keys.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
                result.append(SessionSection(id: "p:" + name, title: name, sessions: ordered(groups[name] ?? [])))
            }
        case .color:
            for tag in ColorTag.allCases {
                let list = rest.filter { $0.colorTag == tag }
                if !list.isEmpty { result.append(SessionSection(id: "c:" + tag.rawValue, title: tag.label, sessions: ordered(list))) }
            }
            let untagged = rest.filter { $0.colorTag == nil }
            if !untagged.isEmpty { result.append(SessionSection(id: "c:none", title: "No color", sessions: ordered(untagged))) }
        }
        return result
    }

    func orderedIDs(groupBy: GroupBy) -> [String] {
        sections(groupBy: groupBy).flatMap { $0.sessions.map(\.id) }
    }

    func session(withID id: String) -> Session? { sessions.first { $0.id == id } }

    var needsYouCount: Int { sessions.filter { status(of: $0).needsYou }.count }
    var purgeable: [Session] { sortedSessions.filter { status(of: $0).purgeable } }

    /// The session that has been waiting for you the longest.
    var longestWaiting: Session? {
        sessions.filter { status(of: $0).needsYou }
            .sorted { a, b in
                let ra = status(of: a).rank, rb = status(of: b).rank
                return ra != rb ? ra < rb : a.stateSince < b.stateSince
            }
            .first
    }

    var todayTokens: TokenUsage {
        let today = DayKey.today
        var total = tokenLedger[today] ?? TokenUsage()
        for s in sessions where s.pendingDay == today {
            if let id = s.pendingMessageID, countedMessages[id] != nil { continue }
            total += s.pendingUsage
        }
        return total
    }

    func contextFraction(_ s: Session) -> Double {
        guard settings.contextWindow > 0, s.contextTokens > 0 else { return 0 }
        return min(1, Double(s.contextTokens) / Double(settings.contextWindow))
    }

    // MARK: - Hook events

    func apply(_ events: [HookEvent]) {
        guard !events.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-12 * 3600)
        recentlyPurged = recentlyPurged.filter { $0.value > Date().addingTimeInterval(-60) }
        for event in events where event.time > cutoff {
            apply(event)
        }
        save()
        updateBadge()
    }

    private func apply(_ event: HookEvent) {
        let p = event.payload
        guard let sid = p["session_id"] as? String, !sid.isEmpty else { return }
        if recentlyPurged[sid] != nil { return }

        let cwd = p["cwd"] as? String ?? ""
        let key = event.tty.map { "tty:" + $0 } ?? "sid:" + sid
        let existing = sessions.first { $0.id == key }

        var s: Session
        var oldStatus: DisplayStatus?
        if let existing, existing.sessionID == sid {
            s = existing
            oldStatus = status(of: existing)
        } else {
            // New tab, or a new conversation in the same tab (/clear, or claude restarted).
            s = Session(id: key, sessionID: sid, tty: event.tty, cwd: cwd, state: .ready,
                        lastEventAt: event.time, stateSince: event.time, startedAt: event.time)
            if let existing {   // keep what you set for this tab
                s.customName = existing.customName
                s.colorTag = existing.colorTag
                s.pinned = existing.pinned
            }
        }
        if !cwd.isEmpty { s.cwd = cwd; rememberProject(cwd) }
        if let pid = event.pid {
            // Only a fresh event proves the pid still belongs to the process that sent it.
            if Date().timeIntervalSince(event.time) < 120 {
                s.claudePIDStart = ProcessUtil.startTime(pid)
            } else if s.claudePID != pid {
                s.claudePIDStart = nil
            }
            s.claudePID = pid
        }
        if let path = p["transcript_path"] as? String, !path.isEmpty, s.transcriptPath != path {
            if let id = s.pendingMessageID, let day = s.pendingDay { count(id, day, s.pendingUsage) }
            s.transcriptPath = path
            s.transcriptOffset = 0
            s.tokens = TokenUsage()
            s.pendingMessageID = nil
            s.pendingUsage = TokenUsage()
            s.pendingDay = nil
        }
        s.lastEventAt = max(s.lastEventAt, event.time)

        func move(to newState: SessionState) {
            if s.state != newState {
                s.state = newState
                s.stateSince = event.time
            }
        }
        func log(_ kind: ActivityItem.Kind, _ text: String) {
            s.activity.append(ActivityItem(time: event.time, kind: kind, text: text))
            if s.activity.count > 40 { s.activity.removeFirst(s.activity.count - 40) }
        }
        func record(_ kind: String, _ text: String) {
            history.record(DayEntry(time: event.time, session: key, name: s.displayName, kind: kind, text: text))
        }

        var readTranscript = false
        var forceTranscript = false

        switch event.name {
        case "SessionStart":
            move(to: .ready)
            s.detail = nil
            s.pendingCalls = nil
            s.approvalToken = nil
            readTranscript = true
        case "UserPromptSubmit":
            move(to: .working)
            let prompt = Format.oneLine(p["prompt"] as? String ?? "", max: 200)
            if !prompt.isEmpty {
                s.lastPrompt = prompt
                log(.prompt, prompt)
                record("prompt", prompt)
            }
            s.detail = "Thinking…"
            s.looping = false
            s.recentToolKeys = []
            s.pendingTool = nil
            s.pendingCalls = nil
            s.approvalToken = nil
            readTranscript = true
        case "PreToolUse":
            move(to: .working)
            s.approvalToken = nil
            s.pendingCalls = (s.pendingCalls ?? []) + [Self.pendingCall(p)]
            let tool = p["tool_name"] as? String ?? "a tool"
            let input = p["tool_input"] as? [String: Any]
            let description = Self.describeTool(tool, input)
            s.detail = "Using \(tool)"
            s.pendingTool = description
            log(.tool, description)
            if let path = (input?["file_path"] ?? input?["notebook_path"]) as? String,
               ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(tool) {
                if !s.filesEdited.contains(path) { s.filesEdited.append(path) }
                record("edit", path)
            }
            if tool == "Bash", let command = input?["command"] as? String {
                record("command", Format.oneLine(command, max: 120))
            }
            // Loop detection: the same call 4+ times in the last 6.
            let loopKey = Self.loopKey(tool, input)
            s.recentToolKeys.append(loopKey)
            if s.recentToolKeys.count > 8 { s.recentToolKeys.removeFirst(s.recentToolKeys.count - 8) }
            let repeats = s.recentToolKeys.suffix(6).filter { $0 == loopKey }.count
            let wasLooping = s.looping
            s.looping = repeats >= 4
            if s.looping && !wasLooping {
                log(.problem, "Repeated the same \(tool) call \(repeats) times")
                record("problem", "Possibly looping on \(tool)")
            }
        case "PostToolUse":
            move(to: .working)
            s.detail = "Thinking…"
            s.pendingTool = nil
            s.approvalToken = nil
            let finishedID = Self.pendingCall(p).id
            if let i = s.pendingCalls?.firstIndex(where: { $0.id == finishedID }) { s.pendingCalls?.remove(at: i) }
            readTranscript = true
        case "PreCompact":
            move(to: .working)
            s.detail = "Compacting the conversation…"
            log(.note, "Compacting the conversation")
        case "Notification":
            let message = p["message"] as? String ?? ""
            let type = p["notification_type"] as? String ?? ""
            if type == "permission_prompt" || message.localizedCaseInsensitiveContains("permission") {
                move(to: .needsApproval)
                s.approvalToken = UUID().uuidString
                s.detail = message.isEmpty ? "Waiting for your approval" : message
                log(.approval, s.pendingTool ?? s.detail ?? "Waiting for approval")
                record("approval", s.pendingTool ?? message)
            } else if type == "idle_prompt" || message.localizedCaseInsensitiveContains("waiting for your input") {
                if s.state == .working {
                    move(to: .finished)
                    s.detail = "Waiting for your next message"
                }
            } else if !message.isEmpty {
                s.detail = message
                log(.note, message)
            }
        case "Stop":
            move(to: .finished)
            s.detail = "Waiting for your next message"
            s.pendingTool = nil
            s.pendingCalls = nil
            s.approvalToken = nil
            s.looping = false
            log(.finished, "Finished its turn")
            record("finished", s.lastPrompt ?? "")
            readTranscript = true
            forceTranscript = true
        case "SessionEnd":
            move(to: .ended)
            s.detail = "Claude exited"
            s.pendingTool = nil
            s.pendingCalls = nil
            s.approvalToken = nil
            log(.note, "Claude exited")
            readTranscript = true
            forceTranscript = true
        default:
            break   // SubagentStop etc. only refresh lastEventAt
        }

        sessions.removeAll { $0.id == key || $0.sessionID == sid }
        sessions.append(s)

        // Alerts, only for fresh events (not ones replayed at launch).
        let newStatus = status(of: s)
        if Date().timeIntervalSince(event.time) < 120, newStatus != oldStatus {
            switch newStatus {
            case .needsApproval:
                alert(.approval, s, s.pendingTool ?? s.detail ?? "Waiting for your approval")
            case .finished:
                if let old = oldStatus, [.working, .quiet, .looping, .needsApproval].contains(old) {
                    alert(.finished, s, s.lastPrompt.map { "Done: \($0)" } ?? "Finished its turn")
                }
            case .looping:
                alert(.looping, s, "Keeps repeating the same \(s.detail ?? "tool call")")
            default:
                break
            }
        }

        if readTranscript { refreshTranscript(for: key, force: forceTranscript) }
    }

    private func alert(_ kind: AlertKind, _ session: Session, _ message: String) {
        onAlert?(SessionAlert(kind: kind, session: session, message: message))
    }

    private func rememberProject(_ path: String) {
        guard recentProjects.first != path else { return }
        recentProjects.removeAll { $0 == path }
        recentProjects.insert(path, at: 0)
        if recentProjects.count > 10 { recentProjects.removeLast(recentProjects.count - 10) }
    }

    /// The full, untruncated description of a tool call, for the approval card.
    static func pendingCall(_ payload: [String: Any]) -> PendingCall {
        let tool = payload["tool_name"] as? String ?? "a tool"
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        let json = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        var text = "\(tool): \(json)"
        if let command = input["command"] as? String { text = "\(tool): \(command)" }
        let id = payload["tool_use_id"] as? String ?? "\(tool):\(json)"
        // Keep one character past the limit so approvalBlocker can tell it was too long.
        return PendingCall(id: String(id.prefix(500)), text: String(text.prefix(Session.maxApprovalLength + 1)))
    }

    static func describeTool(_ tool: String, _ input: [String: Any]?) -> String {
        guard let input else { return tool }
        if let command = input["command"] as? String { return "\(tool): \(Format.oneLine(command, max: 300))" }
        if let path = (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String { return "\(tool): \(path)" }
        if let url = input["url"] as? String { return "\(tool): \(url)" }
        if let pattern = input["pattern"] as? String { return "\(tool): \(pattern)" }
        if let query = input["query"] as? String { return "\(tool): \(Format.oneLine(query, max: 200))" }
        if let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) {
            return "\(tool): \(Format.oneLine(String(decoding: data, as: UTF8.self), max: 200))"
        }
        return tool
    }

    private static func loopKey(_ tool: String, _ input: [String: Any]?) -> String {
        guard let input, let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]) else { return tool }
        return tool + ":" + String(String(decoding: data, as: UTF8.self).prefix(500))
    }

    // MARK: - Transcript (tokens, context)

    private func refreshTranscript(for id: String, force: Bool) {
        guard let s = session(withID: id), let path = s.transcriptPath, !transcriptBusy.contains(id) else { return }
        if !force, let last = lastTranscriptRead[id], Date().timeIntervalSince(last) < 3 { return }
        transcriptBusy.insert(id)
        lastTranscriptRead[id] = Date()

        let offset = s.transcriptOffset
        let pendingID = s.pendingMessageID, pendingUsage = s.pendingUsage, pendingDay = s.pendingDay
        Task.detached(priority: .utility) { [weak self] in
            let delta = TranscriptReader.read(path: path, from: offset, pendingID: pendingID,
                                              pendingUsage: pendingUsage, pendingDay: pendingDay)
            await self?.applyTranscript(delta, id: id, path: path, expectedOffset: offset)
        }
    }

    private func applyTranscript(_ delta: TranscriptDelta?, id: String, path: String, expectedOffset: UInt64) {
        transcriptBusy.remove(id)
        guard let delta, let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].transcriptPath == path,
              sessions[index].transcriptOffset == expectedOffset else { return }

        var s = sessions[index]
        if delta.restarted { s.tokens = TokenUsage() }
        for message in delta.committed {
            count(message.id, message.day, message.usage)
            s.tokens += message.usage
        }
        s.transcriptOffset = delta.newOffset
        s.pendingMessageID = delta.pendingID
        s.pendingUsage = delta.pendingUsage
        s.pendingDay = delta.pendingDay
        if let context = delta.contextTokens { s.contextTokens = context }
        if let model = delta.model { s.model = model }
        sessions[index] = s
    }

    /// Adds a finished reply to the daily totals once. Resumed sessions repeat old replies in a new transcript.
    private func count(_ id: String, _ day: String, _ usage: TokenUsage) {
        guard countedMessages[id] == nil else { return }
        countedMessages[id] = day
        tokenLedger[day, default: TokenUsage()] += usage
    }

    // MARK: - Periodic check

    private func tick() {
        now = Date()
        drainEvents?()
        tickCount += 1
        if tickCount % 900 == 0 { history.secureAndPrune() }   // about hourly
        quietCheck()
        updateBadge()
        sample()

        // Pick up token usage for sessions that are busy.
        for s in sessions where s.state == .working {
            refreshTranscript(for: s.id, force: false)
        }

        guard !checking else { return }
        checking = true
        let started = Date()
        Task { [weak self] in
            let result = await TerminalBridge.openTTYs()
            self?.reconcile(result, fetchedAt: started)
            self?.checking = false
        }
    }

    private func quietCheck() {
        for s in sessions {
            if status(of: s) == .quiet {
                if !quietAlerted.contains(s.id) {
                    quietAlerted.insert(s.id)
                    // Don't alert about sessions that went quiet long ago (e.g. restored at launch).
                    if now.timeIntervalSince(s.lastEventAt) < 2 * 3600 {
                        alert(.quiet, s, "No activity for \(settings.idleMinutes)+ minutes")
                    }
                }
            } else {
                quietAlerted.remove(s.id)
            }
        }
    }

    /// CPU/memory every check; git status every 5th check (about every 20 seconds).
    private func sample() {
        guard !sampling else { return }
        sampling = true
        let roots: [(String, Int32)] = sessions.compactMap { s in s.claudePID.map { (s.id, $0) } }
        let paths: [String] = tickCount % 5 == 1 ? Array(Set(sessions.map(\.cwd).filter { !$0.isEmpty })) : []
        Task.detached(priority: .utility) { [weak self] in
            let usage = ProcessTree.sample(roots: roots)
            var gitInfo: [String: GitInfo]? = nil
            if !paths.isEmpty {
                var found: [String: GitInfo] = [:]
                for path in paths { if let info = GitReader.info(for: path) { found[path] = info } }
                gitInfo = found
            }
            await self?.applySamples(usage, gitInfo)
        }
    }

    private func applySamples(_ usage: [String: ResourceUsage], _ gitInfo: [String: GitInfo]?) {
        sampling = false
        if resources != usage { resources = usage }
        if let gitInfo, git != gitInfo { git = gitInfo }
    }

    private func reconcile(_ result: TTYListResult, fetchedAt: Date) {
        var changed = false
        let before = sessions.count

        func claudeGone(_ s: Session) -> Bool {
            guard let pid = s.claudePID else { return true }
            return !ProcessUtil.isClaudeRunning(pid, startedAt: s.claudePIDStart)
        }

        switch result {
        case .notRunning:
            terminalAccessProblem = false
            sessions.removeAll { $0.tty != nil && $0.lastEventAt < fetchedAt && claudeGone($0) }
        case .tabs(let open):
            terminalAccessProblem = false
            // Drop sessions whose tab was closed. If claude is somehow still running
            // (e.g. inside tmux), keep it: we just can't jump to its tab.
            sessions.removeAll { s in
                guard let tty = s.tty, !open.contains(tty), s.lastEventAt < fetchedAt else { return false }
                return claudeGone(s)
            }
        case .failed(let error):
            terminalAccessProblem = error.notAuthorized
        }
        if sessions.count != before { changed = true }

        // The tab is still there but claude vanished without a SessionEnd: it crashed or was killed.
        for i in sessions.indices {
            guard let pid = sessions[i].claudePID,
                  sessions[i].state != .ended, sessions[i].state != .errored,
                  !ProcessUtil.isClaudeRunning(pid, startedAt: sessions[i].claudePIDStart) else { continue }
            sessions[i].state = .errored
            sessions[i].stateSince = Date()
            sessions[i].detail = "Claude stopped without ending the session"
            sessions[i].pendingTool = nil
            sessions[i].activity.append(ActivityItem(time: Date(), kind: .problem, text: "Claude exited unexpectedly"))
            history.record(DayEntry(time: Date(), session: sessions[i].id, name: sessions[i].displayName,
                                    kind: "problem", text: "Exited unexpectedly"))
            if Date().timeIntervalSince(sessions[i].lastEventAt) < 2 * 3600 {
                alert(.errored, sessions[i], "Claude exited unexpectedly")
            }
            changed = true
        }

        if changed { save() }
        updateBadge()
    }

    // MARK: - Actions on sessions

    func update(_ id: String, _ change: (inout Session) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        change(&sessions[index])
        save()
    }

    func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        update(id) { $0.customName = trimmed.isEmpty ? nil : trimmed }
    }

    func setColor(_ id: String, _ tag: ColorTag?) { update(id) { $0.colorTag = tag } }
    func togglePin(_ id: String) { update(id) { $0.pinned.toggle() } }

    func note(_ id: String, _ text: String) {
        update(id) { s in
            s.activity.append(ActivityItem(time: Date(), kind: .note, text: text))
            if s.activity.count > 40 { s.activity.removeFirst(s.activity.count - 40) }
        }
    }

    /// True if text or keys sent to this session's tab would go to its claude process.
    func isClaudeInFront(_ s: Session) -> Bool {
        guard let tty = s.tty, let pid = s.claudePID,
              ProcessUtil.isClaudeRunning(pid, startedAt: s.claudePIDStart) else { return false }
        return ProcessUtil.isForeground(pid, tty: tty)
    }

    /// Ends claude in each session's tab, closes the tab and removes it from the list.
    /// A tab that is being used for anything else is left alone.
    func purge(ids: Set<String>) async {
        let targets = sessions.filter { ids.contains($0.id) }
        var failed = 0
        var skipped = 0
        for s in targets {
            recentlyPurged[s.sessionID] = Date()
            guard await endClaude(in: s) else {
                recentlyPurged[s.sessionID] = nil
                skipped += 1
                continue
            }
            if let tty = s.tty {
                let closed = await TerminalBridge.closeTab(tty: tty, allowExitFallback: true)
                if !closed { failed += 1 }
            }
            sessions.removeAll { $0.id == s.id }
        }
        save()
        updateBadge()
        if skipped > 0 {
            flash("Left \(skipped) tab\(skipped == 1 ? "" : "s") open: something else may be running there. Close \(skipped == 1 ? "it" : "them") yourself, or use Remove from Watch Tower.", seconds: 12)
        } else if failed > 0 {
            flash("Couldn't close \(failed) tab\(failed == 1 ? "" : "s"). Allow Accessibility for Watch Tower in Settings.")
        }
    }

    /// Stops the session's claude if it's safe to. Returns true once its tab is safe to close.
    private func endClaude(in s: Session) async -> Bool {
        if let pid = s.claudePID, ProcessUtil.isClaudeRunning(pid, startedAt: s.claudePIDStart) {
            // Never signal a process we can't positively identify.
            guard let start = s.claudePIDStart else { return false }
            if let tty = s.tty, !ProcessUtil.isForeground(pid, tty: tty) { return false }
            await ProcessUtil.terminate(pid, startedAt: start)
        }
        guard let tty = s.tty else { return true }
        // Give claude's own child processes a moment to exit.
        for _ in 0..<6 {
            let idle = await Task.detached { ProcessUtil.isIdle(tty: tty) }.value
            if idle { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    func remove(_ session: Session) {
        sessions.removeAll { $0.id == session.id }
        save()
        updateBadge()
    }

    func flash(_ message: String, seconds: Double = 6) {
        notice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                if self?.notice == message { self?.notice = nil }
            }
        }
    }

    // MARK: - Accessibility

    func refreshAccessibility() {
        accessibilityAllowed = AXIsProcessTrusted()
    }

    /// Shows the macOS prompt to allow Accessibility. Returns true if already allowed.
    func requestAccessibility() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        accessibilityAllowed = AXIsProcessTrustedWithOptions(options)
        return accessibilityAllowed
    }

    // MARK: - Badges

    func updateBadge() {
        let count = needsYouCount
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        if count != lastBadge {
            lastBadge = count
            onBadgeChange?(count)
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        sessions = state.sessions
        tokenLedger = state.tokenLedger
        recentProjects = state.recentProjects
        let cutoff = DayKey.string(for: Date().addingTimeInterval(-Double(HistoryStore.retentionDays) * 86400))
        countedMessages = (state.countedMessages ?? [:]).filter { $0.value >= cutoff }
    }

    func save() {
        try? FileManager.default.createDirectory(at: HookInstaller.baseDir, withIntermediateDirectories: true)
        let state = Persisted(sessions: sessions, tokenLedger: tokenLedger, recentProjects: recentProjects,
                              countedMessages: countedMessages)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
        }
        history.flush()
    }
}
