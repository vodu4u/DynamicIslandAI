import AppKit
import SwiftUI

// What every chat engine (Codex, Claude Code) shows: chats, their messages, limits, approvals.

/// A chat that's open in another app (the Claude app): its status there and how to reach it.
struct ChatElsewhere: Equatable, Sendable {
    /// "busy", "waiting", "idle"…
    var status: String
    /// Its Remote Control session (claude.ai/code/<id>), when Remote Control is on for it.
    var bridge: String?
    /// The Claude app's own id for it ("local_…"), to open it there.
    var host: String?
    var isWorking: Bool { status == "busy" || status == "waiting" }
}

/// A chat pinned to the bar above the conversation (its name kept, for chats past the list's end).
/// Where a fork came from. Kept by AI Island: the engines don't show it.
struct ChatFork: Codable, Equatable, Sendable {
    /// The chat it was made from, and its name then (shown if that chat is deleted).
    var parent: String
    var parentTitle: String
    /// The last answer both chats share: its id, and how it starts (an engine may number a copy's messages anew).
    var entry: String?
    var text = ""
    /// The first message sent in the fork: tells forks of one chat apart.
    var first: String?

    static let suffix = " (fork)"

    func isPoint(_ e: ChatEntry) -> Bool { e.id == entry }
    func looksLikePoint(_ e: ChatEntry) -> Bool { !text.isEmpty && e.kind == .agent && e.text.hasPrefix(text) }
}

struct ChatPin: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    /// A `TabColor` the user gave this tab.
    var color: String? = nil
    /// The `ChatGroup` it's in (nil: none).
    var group: String? = nil
}

/// A named set of chat tabs (a project, say); the tab row shows one group at a time.
struct ChatGroup: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /// A `TabColor` for its name (nil: the usual text colour).
    var color: String? = nil
}

struct ChatThread: Identifiable, Hashable {
    var id: String
    var title: String
    var cwd: String
    var updatedAt: Date

    var folderName: String { (cwd as NSString).lastPathComponent }
}

/// One visible line of a conversation.
nonisolated struct ChatEntry: Identifiable, Hashable {
    /// nextStep: the Claude app's end-of-turn box (text = recap, title = question, detail = answer buttons, one per line;
    /// finished = still open, false once you've written after it).
    enum Kind: Hashable { case user, agent, command, fileChange, tool, plan, error, stopped, nextStep }
    var id: String
    var kind: Kind
    var text: String
    /// Tools: a short title ("Ran `git status`", "Edited 2 files").
    var title = ""
    var detail = ""
    var finished = true
    var failed = false
    /// Attached images that are files on this Mac, and how many others there are.
    var images: [URL] = []
    var otherImages = 0
    /// Shown right away, before Codex confirms it.
    var pending = false
    /// File changes: one per file, with its diff.
    var files: [ChatFileChange] = []
    /// When it was written, when the engine says (shown under answers: "2 minutes ago").
    var date: Date?
}

nonisolated struct ChatFileChange: Hashable, Identifiable {
    enum Kind: Hashable { case add, delete, update }
    var path: String
    var kind: Kind
    var diff: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    /// Lines added / removed.
    let added: Int
    let removed: Int
    var counts: (added: Int, removed: Int) { (added, removed) }

    /// Counted once; a huge diff (e.g. an encoded file) is kept only as far as it can be shown.
    init(path: String, kind: Kind, diff: String) {
        self.path = path
        self.kind = kind
        var a = 0, r = 0
        let unified = diff.contains("@@")
        for l in diff.utf8.split(separator: 10, omittingEmptySubsequences: false) where !diff.isEmpty {
            if !unified { if kind == .delete { r += 1 } else { a += 1 } }
            else if l.starts(with: "+".utf8), !l.starts(with: "+++".utf8) { a += 1 }
            else if l.starts(with: "-".utf8), !l.starts(with: "---".utf8) { r += 1 }
        }
        added = a
        removed = r
        self.diff = diff.utf8.count > 120_000 ? String(diff.prefix(120_000)) + "\n…" : diff
    }
}

struct ChatModel: Identifiable, Hashable {
    var id: String
    var name: String
    var efforts: [String]
    var defaultEffort: String?
    var isDefault: Bool
    /// The exact model behind the id ("opus" is always the newest Opus).
    var resolved: String?
    /// An earlier version: under "More models".
    var older = false
}

/// A message waiting for the running turn to finish; it's sent as the next turn.
struct ChatQueued: Identifiable, Hashable {
    let id = UUID()
    var text: String
    var images: [URL]
}

struct ChatAccount: Hashable {
    var email: String?
    /// "plus", "pro", "team"… (ChatGPT plan), or "API key".
    var plan: String
}

/// One usage window of the ChatGPT plan (e.g. 5 hours, 1 week).
struct ChatLimit: Hashable, Identifiable {
    var usedPercent: Double
    var windowMinutes: Int
    var resetsAt: Date?
    var id: Int { windowMinutes }

    var label: String {
        switch windowMinutes {
        case 0..<120: "\(windowMinutes)m"
        case 120..<1440: "\(windowMinutes / 60)h"
        case 10080: "Week"
        default: "\(windowMinutes / 1440)d"
        }
    }
    /// Used now: a window whose reset time has passed starts over, whatever was last reported.
    var used: Double { resetsAt.map { $0 <= Date() } == true ? 0 : usedPercent }
    var leftPercent: Int { max(0, 100 - Int(used.rounded())) }
    /// "5-hour limit", "Weekly limit".
    var title: String {
        switch windowMinutes {
        case 10080: "Weekly limit"
        case 1440: "Daily limit"
        case 0..<120: "\(windowMinutes)-minute limit"
        case 120..<1440: "\(windowMinutes / 60)-hour limit"
        default: "\(windowMinutes / 1440)-day limit"
        }
    }
}

/// One metered bucket (usually just "Codex"), with its windows.
struct ChatLimitGroup: Identifiable, Hashable {
    var id: String
    var name: String
    var limits: [ChatLimit]
    var reached: Bool
}

/// A free "reset my limits" the account has been given.
struct ChatResetCredit: Identifiable, Hashable {
    var id: String
    var title: String
    var detail: String?
    var expiresAt: Date?
}

struct ChatTokenUsage: Hashable {
    var totalTokens: Int
    var contextWindow: Int?
    /// Tokens of the latest turn — roughly how full the context is now.
    var lastTokens: Int
}

/// One step of Codex's current plan.
nonisolated struct ChatPlanStep: Hashable, Sendable {
    enum Status: Hashable, Sendable { case pending, inProgress, completed }
    var text: String
    var status: Status
}

struct ChatFileMatch: Hashable, Identifiable {
    var path: String
    var isFolder: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// Something the AI is waiting for the user to decide. Nothing is ever answered automatically.
struct ChatApproval: Identifiable, Hashable {
    enum Kind: Hashable {
        case command, fileChange
        /// Extra folders/network for the sandbox.
        case permissions
        /// An MCP server (e.g. Roblox Studio) asks to run a tool or for some input.
        case mcp
        /// Codex asks the user a question.
        case question
    }
    /// The engine's own handle for answering it.
    var requestID: String
    var threadID: String
    var kind: Kind
    var title: String
    var detail: String
    var fields: [ChatField] = []
    /// A page to finish something on (MCP "url" requests).
    var url: URL?
    /// "Allow for this chat" makes sense.
    var canRemember = false
    /// Can't be filled in here (an unusual form): only declining is offered.
    var unsupported = false
    /// permissions: the profile to grant, as sent by Codex.
    var payload = Data()
    /// Asked in a Claude app chat: answered through its Remote Control page.
    var remote = false
    var id: String { requestID }
}

struct ChatField: Identifiable, Hashable {
    enum Kind: Hashable { case text, secret, number, integer, toggle, choice }
    struct Option: Hashable { var value: String; var label: String; var detail = "" }
    var id: String
    var title: String
    var detail = ""
    var kind: Kind
    var options: [Option] = []
    var allowsOther = false
    /// Choice: several options may be picked (the value is their labels joined by ",", as Claude Code takes them).
    var multiple = false
    var required = true
    var initial = ""
}

enum ChatAnswer { case allow, allowForChat, decline }

extension ChatApproval {
    /// Whether these values are enough to accept.
    func isComplete(_ values: [String: String]) -> Bool {
        fields.allSatisfy { f in
            let v = (values[f.id] ?? f.initial).trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { return !f.required }
            switch f.kind {
            case .number: return Double(v) != nil
            case .integer: return Int(v) != nil
            default: return true
            }
        }
    }
}

/// Colours a chat tab can be given from its right-click menu.
enum TabColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, mint, teal, blue, indigo, purple, pink, brown, gray
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .red: Color(red: 0.95, green: 0.33, blue: 0.31)
        case .orange: Color(red: 0.97, green: 0.58, blue: 0.22)
        case .yellow: Color(red: 0.96, green: 0.80, blue: 0.22)
        case .green: Color(red: 0.30, green: 0.80, blue: 0.40)
        case .mint: Color(red: 0.30, green: 0.85, blue: 0.75)
        case .teal: Color(red: 0.22, green: 0.70, blue: 0.85)
        case .blue: Color(red: 0.30, green: 0.55, blue: 1.0)
        case .indigo: Color(red: 0.42, green: 0.42, blue: 0.95)
        case .purple: Color(red: 0.70, green: 0.42, blue: 0.95)
        case .pink: Color(red: 0.96, green: 0.40, blue: 0.62)
        case .brown: Color(red: 0.70, green: 0.53, blue: 0.38)
        case .gray: Color(white: 0.6)
        }
    }
    /// A round swatch for the menu (menus draw images, not SwiftUI shapes).
    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor(color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return image
    }
}


/// A chat's folder that is gone: where it was, and where it most likely is now.
struct LostFolder: Hashable {
    var old: String
    var likely: String?
}
