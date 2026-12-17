import AppKit
import Foundation

enum ScreenEdge: String, CaseIterable, Identifiable {
    case left, right, top, bottom
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum GroupBy: String, CaseIterable, Identifiable {
    case off = "none", project, color
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Don't group"
        case .project: return "Project"
        case .color: return "Color tag"
        }
    }
}

enum NewSessionTarget: String, CaseIterable, Identifiable {
    case tab, window
    var id: String { rawValue }
    var label: String { self == .tab ? "New tab" : "New window" }
}

enum EditorChoice: String, CaseIterable, Identifiable {
    case finder, vscode, cursor, zed, xcode, sublime
    var id: String { rawValue }

    var label: String {
        switch self {
        case .finder: return "Finder"
        case .vscode: return "Visual Studio Code"
        case .cursor: return "Cursor"
        case .zed: return "Zed"
        case .xcode: return "Xcode"
        case .sublime: return "Sublime Text"
        }
    }

    var bundleID: String? {
        switch self {
        case .finder: return nil
        case .vscode: return "com.microsoft.VSCode"
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        case .zed: return "dev.zed.Zed"
        case .xcode: return "com.apple.dt.Xcode"
        case .sublime: return "com.sublimetext.4"
        }
    }

    var appURL: URL? {
        bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    var isInstalled: Bool { bundleID == nil || appURL != nil }
}

/// A global keyboard shortcut. Modifier values are Carbon's: ⌘ 0x100, ⇧ 0x200, ⌥ 0x800, ⌃ 0x1000.
struct HotKeyPreset: Identifiable, Equatable {
    let id: String
    let label: String
    let keyCode: UInt32
    let modifiers: UInt32

    static let none = HotKeyPreset(id: "none", label: "Off", keyCode: 0, modifiers: 0)

    static let openChoices: [HotKeyPreset] = [
        none,
        HotKeyPreset(id: "opt-space", label: "⌥ Space", keyCode: 49, modifiers: 0x800),
        HotKeyPreset(id: "ctrl-opt-space", label: "⌃⌥ Space", keyCode: 49, modifiers: 0x1800),
        HotKeyPreset(id: "ctrl-opt-w", label: "⌃⌥ W", keyCode: 13, modifiers: 0x1800),
        HotKeyPreset(id: "cmd-shift-space", label: "⌘⇧ Space", keyCode: 49, modifiers: 0x300),
    ]

    static let jumpChoices: [HotKeyPreset] = [
        none,
        HotKeyPreset(id: "ctrl-opt-j", label: "⌃⌥ J", keyCode: 38, modifiers: 0x1800),
        HotKeyPreset(id: "ctrl-opt-n", label: "⌃⌥ N", keyCode: 45, modifiers: 0x1800),
        HotKeyPreset(id: "cmd-shift-j", label: "⌘⇧ J", keyCode: 38, modifiers: 0x300),
    ]

    static func find(_ id: String, in list: [HotKeyPreset]) -> HotKeyPreset {
        list.first { $0.id == id } ?? none
    }
}

@MainActor
final class AppSettings: ObservableObject {
    // Pop-out
    @Published var edge: ScreenEdge { didSet { put("edge", edge.rawValue) } }
    @Published var popDelay: Double { didSet { put("popDelay", popDelay) } }
    @Published var showMenuBarIcon: Bool { didSet { put("showMenuBarIcon", showMenuBarIcon) } }
    @Published var openHotKey: String { didSet { put("openHotKey", openHotKey) } }
    @Published var jumpHotKey: String { didSet { put("jumpHotKey", jumpHotKey) } }

    // Sessions
    @Published var idleMinutes: Int { didSet { put("idleMinutes", idleMinutes) } }
    @Published var groupBy: GroupBy { didSet { put("groupBy", groupBy.rawValue) } }
    @Published var editor: EditorChoice { didSet { put("editor", editor.rawValue) } }
    @Published var newSessionTarget: NewSessionTarget { didSet { put("newSessionTarget", newSessionTarget.rawValue) } }
    @Published var newSessionCommand: String { didSet { put("newSessionCommand", newSessionCommand) } }

    // Notifications
    @Published var notifyApproval: Bool { didSet { put("notifyApproval", notifyApproval) } }
    @Published var notifyFinished: Bool { didSet { put("notifyFinished", notifyFinished) } }
    @Published var notifyProblems: Bool { didSet { put("notifyProblems", notifyProblems) } }
    @Published var notifyQuiet: Bool { didSet { put("notifyQuiet", notifyQuiet) } }
    @Published var notificationSound: Bool { didSet { put("notificationSound", notificationSound) } }

    // Phone (ntfy)
    @Published var phoneEnabled: Bool { didSet { put("phoneEnabled", phoneEnabled) } }
    @Published var phoneServer: String { didSet { put("phoneServer", phoneServer) } }
    @Published var phoneTopic: String { didSet { put("phoneTopic", phoneTopic) } }
    @Published var phoneOnlyWhenAway: Bool { didSet { put("phoneOnlyWhenAway", phoneOnlyWhenAway) } }
    @Published var phoneAwayMinutes: Int { didSet { put("phoneAwayMinutes", phoneAwayMinutes) } }

    // Usage
    @Published var contextWindow: Int { didSet { put("contextWindow", contextWindow) } }
    @Published var rateInput: Double { didSet { put("rateInput", rateInput) } }
    @Published var rateOutput: Double { didSet { put("rateOutput", rateOutput) } }
    @Published var rateCacheWrite: Double { didSet { put("rateCacheWrite", rateCacheWrite) } }
    @Published var rateCacheRead: Double { didSet { put("rateCacheRead", rateCacheRead) } }

    var rates: CostRates {
        CostRates(input: rateInput, output: rateOutput, cacheWrite: rateCacheWrite, cacheRead: rateCacheRead)
    }

    init() {
        let d = UserDefaults.standard
        func string(_ key: String, _ fallback: String) -> String { d.string(forKey: key) ?? fallback }
        func bool(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }
        func int(_ key: String, _ fallback: Int) -> Int { d.object(forKey: key) as? Int ?? fallback }
        func double(_ key: String, _ fallback: Double) -> Double { d.object(forKey: key) as? Double ?? fallback }

        edge = ScreenEdge(rawValue: string("edge", "right")) ?? .right
        popDelay = double("popDelay", 0.15)
        showMenuBarIcon = bool("showMenuBarIcon", true)
        openHotKey = string("openHotKey", "opt-space")
        jumpHotKey = string("jumpHotKey", "ctrl-opt-j")

        idleMinutes = max(1, int("idleMinutes", 5))
        groupBy = GroupBy(rawValue: string("groupBy", "none")) ?? .off
        editor = EditorChoice(rawValue: string("editor", "finder")) ?? .finder
        newSessionTarget = NewSessionTarget(rawValue: string("newSessionTarget", "tab")) ?? .tab
        newSessionCommand = string("newSessionCommand", "claude")

        notifyApproval = bool("notifyApproval", true)
        notifyFinished = bool("notifyFinished", true)
        notifyProblems = bool("notifyProblems", true)
        notifyQuiet = bool("notifyQuiet", false)
        notificationSound = bool("notificationSound", true)

        phoneEnabled = bool("phoneEnabled", false)
        phoneServer = string("phoneServer", "https://ntfy.sh")
        phoneTopic = string("phoneTopic", "")
        phoneOnlyWhenAway = bool("phoneOnlyWhenAway", true)
        phoneAwayMinutes = max(1, int("phoneAwayMinutes", 5))

        contextWindow = int("contextWindow", 200_000)
        rateInput = double("rateInput", 0)
        rateOutput = double("rateOutput", 0)
        rateCacheWrite = double("rateCacheWrite", 0)
        rateCacheRead = double("rateCacheRead", 0)
    }

    private func put(_ key: String, _ value: Any) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

/// UI state for the pop-out panel.
@MainActor
final class PanelState: ObservableObject {
    @Published var pinned = false
    @Published var keyboardMode = false
    @Published var purging = false
    @Published var purgeInProgress = false
    @Published var purgeSelection: Set<String> = []
    @Published var hoveredID: String?
    @Published var selectedID: String?
    @Published var expandedID: String?
    @Published var renamingID: String?
    @Published var renameText = ""
    @Published var replyText = ""

    func resetTransient() {
        pinned = false
        keyboardMode = false
        purging = false
        renamingID = nil
        hoveredID = nil
    }
}
