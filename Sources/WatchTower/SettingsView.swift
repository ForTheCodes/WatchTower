import AppKit
import SwiftUI

struct SettingsActions {
    var installHooks: () -> Void
    var removeHooks: () -> Void
    var testPhone: () -> Void
    var testNotification: () -> Void
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var store: SessionStore
    let actions: SettingsActions

    var body: some View {
        TabView {
            GeneralSettings(settings: settings)
                .tabItem { Label("General", systemImage: "gearshape") }
            AlertSettings(settings: settings, actions: actions)
                .tabItem { Label("Alerts", systemImage: "bell") }
            UsageSettings(settings: settings)
                .tabItem { Label("Usage", systemImage: "chart.bar") }
            SetupSettings(store: store, actions: actions)
                .tabItem { Label("Setup", systemImage: "wrench.and.screwdriver") }
        }
        .padding(12)
        .frame(width: 560, height: 600)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Pop-out") {
                Picker("Screen edge", selection: $settings.edge) {
                    ForEach(ScreenEdge.allCases) { edge in Text(edge.label).tag(edge) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Hover delay: \(String(format: "%.2f", settings.popDelay)) s")
                    Slider(value: $settings.popDelay, in: 0...1, step: 0.05)
                }
                Toggle("Show count in the menu bar", isOn: $settings.showMenuBarIcon)
                Text("Corners are ignored so hot corners keep working. Click the Dock or menu bar icon to open the panel pinned.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Keyboard shortcuts") {
                Picker("Open Watch Tower", selection: $settings.openHotKey) {
                    ForEach(HotKeyPreset.openChoices) { preset in Text(preset.label).tag(preset.id) }
                }
                Picker("Jump to the session waiting longest", selection: $settings.jumpHotKey) {
                    ForEach(HotKeyPreset.jumpChoices) { preset in Text(preset.label).tag(preset.id) }
                }
                Text("In the panel: ↑↓ select, Return goes to the tab, → shows details, 1–9 jump, Esc closes.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Sessions") {
                Picker("Group sessions by", selection: $settings.groupBy) {
                    ForEach(GroupBy.allCases) { group in Text(group.label).tag(group) }
                }
                Picker("Open projects in", selection: $settings.editor) {
                    ForEach(EditorChoice.allCases.filter(\.isInstalled)) { editor in Text(editor.label).tag(editor) }
                }
                Picker("New sessions open in", selection: $settings.newSessionTarget) {
                    ForEach(NewSessionTarget.allCases) { target in Text(target.label).tag(target) }
                }
                TextField("Command to start Claude", text: $settings.newSessionCommand)
                Text("New tabs use ⌘T, which needs Accessibility (Setup tab). Without it, a new window opens instead.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Alerts

struct AlertSettings: View {
    @ObservedObject var settings: AppSettings
    let actions: SettingsActions

    var body: some View {
        Form {
            Section("Mac notifications") {
                Toggle("Needs approval", isOn: $settings.notifyApproval)
                Toggle("Finished its turn", isOn: $settings.notifyFinished)
                Toggle("Crashed or stuck in a loop", isOn: $settings.notifyProblems)
                Toggle("Gone quiet", isOn: $settings.notifyQuiet)
                Toggle("Play a sound", isOn: $settings.notificationSound)
                Stepper("Count a busy session as quiet after \(settings.idleMinutes) min",
                        value: $settings.idleMinutes, in: 1...120)
                Button("Send a test notification", action: actions.testNotification)
            }

            Section("Phone alerts (ntfy)") {
                Toggle("Send alerts to my phone", isOn: $settings.phoneEnabled)
                TextField("Server", text: $settings.phoneServer)
                TextField("Topic", text: $settings.phoneTopic)
                Toggle("Only when I've been away from my Mac", isOn: $settings.phoneOnlyWhenAway)
                Stepper("Away means no keyboard or mouse for \(settings.phoneAwayMinutes) min",
                        value: $settings.phoneAwayMinutes, in: 1...60)
                    .disabled(!settings.phoneOnlyWhenAway)
                Button("Send a test to my phone", action: actions.testPhone)
                    .disabled(settings.phoneTopic.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("Install the free ntfy app on your phone and subscribe to the same topic. Anyone who knows a topic name on ntfy.sh can read it, so pick something hard to guess. Phone alerts include the session name (by default the project folder name), but never prompts, commands or file contents.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Usage

struct UsageSettings: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Context window") {
                Picker("Context window size", selection: $settings.contextWindow) {
                    Text("200K tokens").tag(200_000)
                    Text("1M tokens").tag(1_000_000)
                }
                Text("Used for the context bar. Pick the size of the model you usually run.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Cost estimate (optional)") {
                rateField("Input", $settings.rateInput)
                rateField("Output", $settings.rateOutput)
                rateField("Cache write", $settings.rateCacheWrite)
                rateField("Cache read", $settings.rateCacheRead)
                Text("Dollars per million tokens. Copy them from the API pricing page for the model you use. Leave them at 0 to hide costs (for example on a subscription plan).")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func rateField(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, value: value, format: .number)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
            Text("$/M").foregroundColor(.secondary)
        }
    }
}

// MARK: - Setup

struct SetupSettings: View {
    @ObservedObject var store: SessionStore
    let actions: SettingsActions

    var body: some View {
        Form {
            Section("Claude Code hooks") {
                LabeledContent("Status") {
                    Text(store.hooksInstalled ? "Installed" : "Not installed")
                        .foregroundColor(store.hooksInstalled ? .green : .orange)
                }
                HStack {
                    Button(store.hooksInstalled ? "Reinstall Hooks" : "Install Hooks", action: actions.installHooks)
                    Button("Remove Hooks", action: actions.removeHooks)
                        .disabled(!store.hooksInstalled)
                }
                Text("Hooks are added to ~/.claude/settings.json; your original file is backed up next to it the first time. Restart claude sessions that were already running.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Permissions") {
                LabeledContent("Control Terminal") {
                    Text(store.terminalAccessProblem ? "Not allowed" : "OK")
                        .foregroundColor(store.terminalAccessProblem ? .orange : .green)
                }
                Button("Open Automation Settings…") { openPrivacyPane("Privacy_Automation") }
                LabeledContent("Accessibility") {
                    Text(store.accessibilityAllowed ? "Allowed" : "Not allowed")
                        .foregroundColor(store.accessibilityAllowed ? .green : .orange)
                }
                Button("Allow Accessibility…") {
                    if !store.requestAccessibility() { openPrivacyPane("Privacy_Accessibility") }
                }
                Button("Open Notification Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Text("Accessibility lets Watch Tower press keys in Terminal: ⌘W for Purge, Esc for Deny and ⌘T for new tabs.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { store.refreshAccessibility() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshAccessibility()
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Summary window

@MainActor
final class SummaryModel: ObservableObject {
    @Published var dayOffset = 0 { didSet { refresh() } }
    @Published private(set) var text = ""
    private let build: (Int) -> String

    init(build: @escaping (Int) -> String) {
        self.build = build
        refresh()
    }

    func refresh() { text = build(dayOffset) }

    static func date(forOffset offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
    }

    static func label(forOffset offset: Int) -> String {
        if offset == 0 { return "Today" }
        if offset == 1 { return "Yesterday" }
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMM d"
        return f.string(from: date(forOffset: offset))
    }
}

struct SummaryView: View {
    @ObservedObject var model: SummaryModel
    let onCopy: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Day", selection: $model.dayOffset) {
                    ForEach(0..<7) { offset in Text(SummaryModel.label(forOffset: offset)).tag(offset) }
                }
                .frame(width: 240)
                Button("Refresh") { model.refresh() }
                Spacer()
                Button("Copy", action: onCopy)
                Button("Save to Desktop", action: onSave)
            }
            ScrollView {
                Text(model.text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        }
        .padding(14)
        .frame(minWidth: 620, minHeight: 520)
    }
}
