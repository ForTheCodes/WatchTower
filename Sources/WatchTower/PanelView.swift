import AppKit
import SwiftUI

struct PanelActions {
    var focus: (Session) -> Void
    var openSettings: () -> Void
    var installHooks: () -> Void
    var close: () -> Void
    var openSummary: () -> Void
    var remove: (Session) -> Void
    var purge: (Set<String>) -> Void
    var approve: (Session) -> Void
    var deny: (Session) -> Void
    var reply: (Session, String) -> Void
    var newSession: (String) -> Void
    var chooseFolder: () -> Void
    var openFinder: (Session) -> Void
    var openEditor: (Session) -> Void
}

struct PanelView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var stats: SystemStats
    @ObservedObject var state: PanelState
    @ObservedObject var settings: AppSettings
    let actions: PanelActions

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(store: store, state: state, actions: actions)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)
            StatsView(stats: stats)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            Divider().opacity(0.6)

            PanelBanners(store: store, actions: actions)

            if state.purging {
                PurgeView(store: store, state: state, onConfirm: actions.purge)
            } else {
                SessionListView(store: store, state: state, settings: settings, actions: actions)
            }

            Divider().opacity(0.6)
            PanelFooter(store: store, state: state, settings: settings)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}

// MARK: - Header

struct PanelHeader: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState
    let actions: PanelActions

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "binoculars.fill")
                .foregroundColor(.accentColor)
            Text("Watch Tower")
                .font(.system(size: 14, weight: .bold))
            NeedsYouBadge(count: store.needsYouCount)
            Spacer()
            newSessionMenu
            HeaderIconButton(symbol: "doc.text", help: "Today's summary", action: actions.openSummary)
            HeaderIconButton(symbol: state.pinned ? "pin.fill" : "pin", help: state.pinned ? "Unpin" : "Keep open") {
                state.pinned.toggle()
            }
            HeaderIconButton(symbol: "gearshape", help: "Settings", action: actions.openSettings)
            if state.pinned || state.keyboardMode {
                HeaderIconButton(symbol: "xmark", help: "Close", action: actions.close)
            }
        }
    }

    private var newSessionMenu: some View {
        Menu {
            if !store.recentProjects.isEmpty {
                ForEach(store.recentProjects, id: \.self) { path in
                    Button((path as NSString).lastPathComponent) { actions.newSession(path) }
                        .help(path)
                }
                Divider()
            }
            Button("Choose Folder…", action: actions.chooseFolder)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundColor(.secondary)
        .help("Start a new Claude session")
    }
}

struct NeedsYouBadge: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Text("\(count) need\(count == 1 ? "s" : "") you")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.red))
        }
    }
}

struct HeaderIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
        .help(help)
    }
}

// MARK: - Banners

struct PanelBanners: View {
    @ObservedObject var store: SessionStore
    let actions: PanelActions

    var body: some View {
        if !store.hooksInstalled {
            Banner(color: .orange, text: "Claude Code hooks aren't installed, so Watch Tower can't see your sessions.") {
                Button("Install hooks", action: actions.installHooks).controlSize(.small)
            }
        }
        if store.terminalAccessProblem {
            Banner(color: .orange, text: "Watch Tower isn't allowed to control Terminal, so it can't jump to, type into or close tabs.") {
                Button("Fix in Settings", action: actions.openSettings).controlSize(.small)
            }
        }
        if let notice = store.notice {
            Banner(color: .blue, text: notice) { EmptyView() }
        }
    }
}

// MARK: - Footer

struct PanelFooter: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.keyboardMode {
                Text("↑↓ select · ⏎ go to tab · → details · 1–9 jump · esc close")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            HStack {
                Text(summaryText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                if !state.purging {
                    let purgeable = store.purgeable
                    let picked = state.purgeSelection.intersection(purgeable.map(\.id))
                    // With nothing picked, suggest everything except sessions you haven't used yet.
                    let suggested = Set(purgeable.filter { store.status(of: $0) != .ready }.map(\.id))
                    let selection = picked.isEmpty ? suggested : picked
                    Button {
                        state.purgeSelection = selection
                        state.purging = true
                    } label: {
                        Label(selection.isEmpty ? "Purge" : "Purge (\(selection.count))", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(purgeable.isEmpty)
                    .help("Close the tabs of finished, ended and crashed sessions")
                }
            }
        }
    }

    private var summaryText: String {
        let count = store.sessions.count
        var text = "\(count) session\(count == 1 ? "" : "s")"
        let today = store.todayTokens
        if today.total > 0 {
            text += " · today \(Format.tokens(today.total)) tokens"
            if settings.rates.isSet { text += " · \(Format.dollars(today.cost(settings.rates)))" }
        }
        return text
    }
}

// MARK: - Session list

struct SessionListView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState
    @ObservedObject var settings: AppSettings
    let actions: PanelActions

    var body: some View {
        let sections = store.sections(groupBy: settings.groupBy)
        if sections.isEmpty {
            EmptySessionsView(hooksInstalled: store.hooksInstalled)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections) { section in
                            if let title = section.title {
                                Text(title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)
                            }
                            ForEach(section.sessions) { session in
                                SessionRow(session: session, status: store.status(of: session),
                                           store: store, state: state, settings: settings, actions: actions)
                                    .id(session.id)
                            }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: state.selectedID) { id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

struct EmptySessionsView: View {
    let hooksInstalled: Bool

    var body: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "terminal")
                .font(.system(size: 28))
                .foregroundColor(.secondary)
            Text("No Claude sessions yet")
                .font(.system(size: 13, weight: .semibold))
            Text(hooksInstalled
                 ? "Start claude in a Terminal tab, or use + to open one."
                 : "Install the hooks, then start claude in a Terminal tab.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row

struct SessionRow: View {
    let session: Session
    let status: DisplayStatus
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState
    @ObservedObject var settings: AppSettings
    let actions: PanelActions

    private var isExpanded: Bool { state.expandedID == session.id }
    private var isSelected: Bool { state.selectedID == session.id }
    private var isHovered: Bool { state.hoveredID == session.id }
    private var isPicked: Bool { status.purgeable && state.purgeSelection.contains(session.id) }

    private var statusIcon: some View {
        Image(systemName: isPicked ? "checkmark.circle.fill" : status.symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(isPicked ? .accentColor : status.color)
            .frame(width: 18)
            .padding(.top, 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                summary
                    .contentShape(Rectangle())
                    .onTapGesture { actions.focus(session) }
                Button {
                    toggleExpanded()
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .help(isExpanded ? "Hide details" : "Show details")
            }

            if state.renamingID == session.id {
                RenameBox(session: session, store: store, state: state)
            }
            if status == .needsApproval {
                ApprovalBox(session: session, actions: actions)
            }
            if isExpanded {
                SessionDetails(session: session, status: status, store: store, state: state,
                               settings: settings, actions: actions)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered || isExpanded ? Color.white.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .onHover { inside in
            if inside {
                state.hoveredID = session.id
            } else if state.hoveredID == session.id {
                state.hoveredID = nil
            }
        }
        .contextMenu { contextMenuItems }
    }

    private func toggleExpanded() {
        if isExpanded {
            state.expandedID = nil
        } else {
            state.replyText = ""
            state.expandedID = session.id
        }
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 10) {
            if status.purgeable {
                Button {
                    state.purgeSelection.formSymmetricDifference([session.id])
                } label: {
                    statusIcon
                        .frame(width: 22, height: 26, alignment: .top)
                        .contentShape(Rectangle())
                        .padding(.horizontal, -2)
                }
                .buttonStyle(.plain)
                .help(isPicked ? "Deselect" : "Select for Purge")
            } else {
                statusIcon
            }

            VStack(alignment: .leading, spacing: 2) {
                titleLine
                Text(status.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(status.color)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                let meta = metaText
                if !meta.isEmpty {
                    Text(meta)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary.opacity(0.8))
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let tag = session.colorTag {
                Circle().fill(tag.color).frame(width: 7, height: 7)
            }
            if session.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            Text(session.displayName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(Self.elapsed(since: status == .quiet ? session.lastEventAt : session.stateSince, now: store.now))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }

    private var subtitle: String? {
        switch status {
        case .needsApproval:
            return session.detail
        case .working, .errored, .looping:
            return session.detail ?? session.lastPrompt.map { "“\($0)”" }
        default:
            return session.lastPrompt.map { "“\($0)”" } ?? session.detail
        }
    }

    private var metaText: String {
        var parts: [String] = []
        if let tty = session.shortTTY { parts.append(tty) }
        let tokens = session.totalTokens.total
        if tokens > 0 { parts.append("\(Format.tokens(tokens)) tok") }
        let context = store.contextFraction(session)
        if context > 0 { parts.append("ctx \(Int((context * 100).rounded()))%") }
        if let usage = store.resources[session.id] {
            parts.append("\(Int(usage.cpuPercent.rounded()))% CPU")
            parts.append("\(Int(usage.memoryMB.rounded())) MB")
        }
        if let git = store.git[session.cwd] {
            parts.append("⎇ \(git.branch)" + (git.changedFiles > 0 ? " ±\(git.changedFiles)" : ""))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("Go to Tab") { actions.focus(session) }
        Button(isExpanded ? "Hide Details" : "Show Details") { toggleExpanded() }
        Divider()
        Button("Rename…") {
            state.renameText = session.customName ?? session.projectName
            state.renamingID = session.id
        }
        Menu("Color Tag") {
            Button("None") { store.setColor(session.id, nil) }
            ForEach(ColorTag.allCases) { tag in
                Button(tag.label) { store.setColor(session.id, tag) }
            }
        }
        Button(session.pinned ? "Unpin" : "Pin to Top") { store.togglePin(session.id) }
        Divider()
        Button("Open in Finder") { actions.openFinder(session) }
        if settings.editor != .finder {
            Button("Open in \(settings.editor.label)") { actions.openEditor(session) }
        }
        Button("Copy Project Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.cwd, forType: .string)
        }
        Divider()
        Button("Remove from Watch Tower") { actions.remove(session) }
    }

    static func elapsed(since date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h \(minutes % 60)m" }
        return "\(hours / 24)d"
    }
}

// MARK: - Rename

struct RenameBox: View {
    let session: Session
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState

    var body: some View {
        HStack(spacing: 6) {
            TextField("Name for this session", text: $state.renameText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onSubmit(save)
            Button("Save", action: save)
            Button("Cancel") { state.renamingID = nil }
        }
        .controlSize(.small)
        .padding(.leading, 28)
    }

    private func save() {
        store.rename(session.id, to: state.renameText)
        state.renamingID = nil
    }
}

// MARK: - Approve / deny

struct ApprovalBox: View {
    let session: Session
    let actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                Text(requestText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: requestText.count < 300 && !requestText.contains("\n"))
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.16)))
            if let blocker = session.approvalBlocker {
                Text(blocker)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button { actions.approve(session) } label: {
                    Label("Approve", systemImage: "checkmark")
                }
                .disabled(session.approvalBlocker != nil)
                .help("Answers Claude's prompt with its highlighted option (Yes)")
                Button { actions.deny(session) } label: {
                    Label("Deny…", systemImage: "xmark")
                }
                .help("Takes you to the tab and presses Esc, so you can tell Claude what to do instead")
                Spacer()
            }
            .controlSize(.small)
        }
        .padding(.leading, 28)
    }

    private var requestText: String {
        let calls = session.pendingCalls ?? []
        if calls.isEmpty { return session.pendingTool ?? "Claude is asking for permission" }
        return calls.map(\.text).joined(separator: "\n\n")
    }
}

// MARK: - Details

struct SessionDetails: View {
    let session: Session
    let status: DisplayStatus
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState
    @ObservedObject var settings: AppSettings
    let actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            replyBox
            usage
            buttons
            if !session.filesEdited.isEmpty {
                Text("Edited \(session.filesEdited.count) file\(session.filesEdited.count == 1 ? "" : "s"): " +
                     session.filesEdited.suffix(6).map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            activity
        }
        .padding(.leading, 28)
    }

    private var canReply: Bool {
        session.tty != nil && status != .needsApproval && status != .ended && status != .errored
    }

    private var replyBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("Message \(session.displayName)…", text: $state.replyText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit(send)
                    .disabled(!canReply)
                Button("Send", action: send)
                    .controlSize(.small)
                    .disabled(!canReply || state.replyText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if status == .needsApproval {
                Text("Approve or deny first. Typing now would answer the permission prompt.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            } else if status == .working || status == .quiet || status == .looping {
                Text("Claude is busy; your message will be queued for its next turn.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func send() {
        let text = state.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canReply, !text.isEmpty else { return }
        state.replyText = ""
        actions.reply(session, text)
    }

    private var usage: some View {
        let total = session.totalTokens
        let context = store.contextFraction(session)
        return VStack(alignment: .leading, spacing: 4) {
            if session.contextTokens > 0 {
                MeterRow(label: "Context", fraction: context,
                         value: "\(Format.tokens(session.contextTokens)) / \(Format.tokens(settings.contextWindow))")
            }
            if total.total > 0 {
                Text(tokenLine(total))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            if let model = session.model {
                Text(model)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func tokenLine(_ t: TokenUsage) -> String {
        var line = "\(Format.tokens(t.total)) tokens · in \(Format.tokens(t.input)) · out \(Format.tokens(t.output)) · cache \(Format.tokens(t.cacheWrite + t.cacheRead))"
        if settings.rates.isSet { line += " · \(Format.dollars(t.cost(settings.rates)))" }
        return line
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Button("Finder") { actions.openFinder(session) }
            if settings.editor != .finder {
                Button(settings.editor.label) { actions.openEditor(session) }
            }
            Button("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.cwd, forType: .string)
            }
            Spacer()
        }
        .controlSize(.small)
    }

    private var activity: some View {
        let items = Array(session.activity.suffix(8).reversed())
        return VStack(alignment: .leading, spacing: 4) {
            if !items.isEmpty {
                Text("Recent activity")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .frame(width: 12)
                    Text(SessionDetails.timeFormatter.string(from: item.time))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(item.text)
                        .font(.system(size: 10))
                        .lineLimit(2)
                }
            }
        }
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

// MARK: - Purge

struct PurgeView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var state: PanelState
    let onConfirm: (Set<String>) -> Void

    var body: some View {
        let candidates = store.purgeable
        let selected = state.purgeSelection.intersection(Set(candidates.map(\.id)))

        VStack(alignment: .leading, spacing: 10) {
            Text("Purge finished sessions")
                .font(.system(size: 13, weight: .bold))
            Text("Ends Claude in each checked tab and closes the tab. Conversation history stays on disk, so claude --resume can still bring it back.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(candidates) { session in
                        Toggle(isOn: binding(for: session.id)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(session.displayName)
                                    .font(.system(size: 12, weight: .medium))
                                Text(store.status(of: session).label + (session.shortTTY.map { " · \($0)" } ?? ""))
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Cancel") {
                    state.purgeSelection = []
                    state.purging = false
                }
                    .disabled(state.purgeInProgress)
                Spacer()
                if state.purgeInProgress {
                    ProgressView().controlSize(.small)
                }
                Button("Close \(selected.count) tab\(selected.count == 1 ? "" : "s")") {
                    onConfirm(selected)
                }
                .disabled(selected.isEmpty || state.purgeInProgress)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { state.purgeSelection.contains(id) },
            set: { isOn in
                if isOn { state.purgeSelection.insert(id) } else { state.purgeSelection.remove(id) }
            }
        )
    }
}

// MARK: - Stats

struct StatsView: View {
    @ObservedObject var stats: SystemStats

    var body: some View {
        VStack(spacing: 6) {
            MeterRow(label: "CPU", fraction: stats.cpu, value: "\(Int((stats.cpu * 100).rounded()))%")
            MeterRow(label: "Memory", fraction: memoryFraction,
                     value: "\(gigabytes(stats.memoryUsed)) / \(gigabytes(stats.memoryTotal)) GB")
        }
    }

    private var memoryFraction: Double {
        stats.memoryTotal > 0 ? Double(stats.memoryUsed) / Double(stats.memoryTotal) : 0
    }

    private func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / 1_073_741_824)
    }
}

struct MeterRow: View {
    let label: String
    let fraction: Double
    let value: String

    private var color: Color {
        fraction > 0.85 ? .red : (fraction > 0.65 ? .orange : .green)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundColor(.secondary)
                .frame(width: 52, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(color)
                        .frame(width: max(3, geometry.size.width * min(max(fraction, 0), 1)))
                }
            }
            .frame(height: 6)
            Text(value)
                .monospacedDigit()
                .frame(width: 104, alignment: .trailing)
        }
        .font(.system(size: 11))
    }
}

// MARK: - Pieces

struct Banner<Accessory: View>: View {
    let color: Color
    let text: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            accessory()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.18)))
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }
}

struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
