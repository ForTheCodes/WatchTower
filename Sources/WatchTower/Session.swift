import Foundation
import SwiftUI

/// What the hooks last told us about a session.
enum SessionState: String, Codable {
    case ready          // started, no prompt yet
    case working        // Claude is thinking or running tools
    case needsApproval  // Claude is asking permission
    case finished       // Claude finished its turn and is waiting for you
    case ended          // claude exited normally
    case errored        // the claude process disappeared without ending the session
}

enum ColorTag: String, Codable, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }
}

struct TokenUsage: Codable, Equatable {
    var input = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0

    var total: Int { input + output + cacheWrite + cacheRead }

    static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output,
                   cacheWrite: a.cacheWrite + b.cacheWrite, cacheRead: a.cacheRead + b.cacheRead)
    }

    static func += (a: inout TokenUsage, b: TokenUsage) { a = a + b }

    /// Rates are US dollars per million tokens.
    func cost(_ rates: CostRates) -> Double {
        (Double(input) * rates.input + Double(output) * rates.output
            + Double(cacheWrite) * rates.cacheWrite + Double(cacheRead) * rates.cacheRead) / 1_000_000
    }
}

struct CostRates {
    var input: Double
    var output: Double
    var cacheWrite: Double
    var cacheRead: Double
    var isSet: Bool { input > 0 || output > 0 || cacheWrite > 0 || cacheRead > 0 }
}

struct ActivityItem: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case prompt, tool, approval, finished, note, problem }

    var id = UUID()
    var time: Date
    var kind: Kind
    var text: String

    var symbol: String {
        switch kind {
        case .prompt: return "text.bubble"
        case .tool: return "wrench.and.screwdriver"
        case .approval: return "hand.raised"
        case .finished: return "checkmark.circle"
        case .note: return "info.circle"
        case .problem: return "exclamationmark.triangle"
        }
    }
}

/// A tool call that has started and not finished, so it may be what Claude is asking about.
struct PendingCall: Codable, Equatable {
    var id: String
    var text: String
}

/// One claude session, keyed by the Terminal tab it runs in.
struct Session: Identifiable, Codable, Equatable {
    var id: String
    var sessionID: String
    var tty: String?
    var claudePID: Int32? = nil
    var claudePIDStart: Double? = nil        // when that process started, to detect a reused pid
    var cwd: String
    var state: SessionState
    var lastEventAt: Date
    var stateSince: Date
    var startedAt: Date
    var lastPrompt: String? = nil
    var detail: String? = nil

    // Yours: kept when a new conversation starts in the same tab.
    var customName: String? = nil
    var colorTag: ColorTag? = nil
    var pinned = false

    // What Claude is doing.
    var pendingTool: String? = nil          // the command or file waiting for approval
    var pendingCalls: [PendingCall]? = nil
    var approvalToken: String? = nil         // identifies the permission prompt the Approve button is for
    var activity: [ActivityItem] = []
    var recentToolKeys: [String] = []
    var looping = false
    var filesEdited: [String] = []

    // Usage, read from the transcript Claude Code keeps on disk.
    var transcriptPath: String? = nil
    var transcriptOffset: UInt64 = 0
    var tokens = TokenUsage()                // finished messages
    var pendingMessageID: String? = nil      // the newest message, still growing
    var pendingUsage = TokenUsage()
    var pendingDay: String? = nil
    var contextTokens = 0
    var model: String? = nil

    var projectName: String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? (cwd.isEmpty ? "Unknown project" : cwd) : name
    }

    var displayName: String {
        if let name = customName, !name.isEmpty { return name }
        return projectName
    }

    var shortTTY: String? {
        tty.map { ($0 as NSString).lastPathComponent }
    }

    var totalTokens: TokenUsage { tokens + pendingUsage }

    static let maxApprovalLength = 20_000

    /// Why this session can't be approved from the panel, or nil if it can.
    var approvalBlocker: String? {
        let calls = pendingCalls ?? []
        if calls.count > 1 { return "Several tool calls are pending, so check which one Claude is asking about in the tab." }
        guard let call = calls.first else { return "Watch Tower doesn't know what Claude is asking for. Check the tab." }
        if call.text.count > Self.maxApprovalLength { return "This request is too long to show in full. Review it in the tab." }
        if approvalToken == nil { return "Already answered, or the request changed. Check the tab." }
        return nil
    }
}

/// How a session is shown: the stored state plus states that depend on the clock or on patterns.
enum DisplayStatus {
    case needsApproval, errored, looping, finished, quiet, working, ready, ended

    var rank: Int {
        switch self {
        case .needsApproval: return 0
        case .errored: return 1
        case .looping: return 2
        case .finished: return 3
        case .quiet: return 4
        case .working: return 5
        case .ready: return 6
        case .ended: return 7
        }
    }

    /// Counts toward the red badges.
    var needsYou: Bool {
        switch self {
        case .needsApproval, .errored, .looping, .finished, .quiet: return true
        default: return false
        }
    }

    /// Offered by Purge.
    var purgeable: Bool {
        switch self {
        case .ready, .finished, .ended, .errored: return true
        default: return false
        }
    }

    var label: String {
        switch self {
        case .needsApproval: return "Needs your approval"
        case .errored: return "Exited unexpectedly"
        case .looping: return "Possibly stuck in a loop"
        case .finished: return "Finished — your turn"
        case .quiet: return "Quiet — no activity"
        case .working: return "Working"
        case .ready: return "Ready"
        case .ended: return "Ended"
        }
    }

    var symbol: String {
        switch self {
        case .needsApproval: return "hand.raised.fill"
        case .errored: return "exclamationmark.octagon.fill"
        case .looping: return "arrow.triangle.2.circlepath"
        case .finished: return "circle"   // not a checkmark: that means selected for Purge
        case .quiet: return "moon.zzz.fill"
        case .working: return "gearshape.2.fill"
        case .ready: return "circle"
        case .ended: return "stop.circle"
        }
    }

    var color: Color {
        switch self {
        case .needsApproval: return .orange
        case .errored: return .red
        case .looping: return .yellow
        case .finished: return .blue
        case .quiet: return .purple
        case .working: return .green
        case .ready, .ended: return .gray
        }
    }
}

struct SessionSection: Identifiable {
    let id: String
    let title: String?
    let sessions: [Session]
}

struct ResourceUsage: Equatable {
    var cpuPercent: Double
    var memoryMB: Double
}

struct GitInfo: Equatable {
    var branch: String
    var changedFiles: Int
}

/// One line written by the hook script.
struct HookEvent {
    let name: String
    let tty: String?
    let pid: Int32?
    let time: Date
    let payload: [String: Any]
}

enum Format {
    /// 950, 12.3K, 1.2M
    static func tokens(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 1_000_000 { return String(format: "%.1fK", Double(n) / 1000).replacingOccurrences(of: ".0K", with: "K") }
        return String(format: "%.1fM", Double(n) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
    }

    static func dollars(_ value: Double) -> String {
        value < 10 ? String(format: "$%.2f", value) : String(format: "$%.0f", value)
    }

    static func oneLine(_ text: String, max: Int = 140) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.count > max ? String(collapsed.prefix(max)) + "…" : collapsed
    }
}

/// "yyyy-MM-dd" in the Mac's time zone, used to group things by day.
enum DayKey {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let iso = ISO8601DateFormatter()

    static func string(for date: Date) -> String { formatter.string(from: date) }
    static var today: String { string(for: Date()) }

    static func date(fromISO text: String?) -> Date? {
        guard let text else { return nil }
        return isoFractional.date(from: text) ?? iso.date(from: text)
    }
}
