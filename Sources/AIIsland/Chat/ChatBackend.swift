import SwiftUI

/// How much the AI may do without asking (Codex: Read only / Auto / Full access).
struct ChatPermission: Identifiable, Hashable {
    var id: String
    var label: String
    var detail: String
    var symbol: String
    /// Shown in orange: it lets the AI do things without asking.
    var risky = false
}

/// What a chat engine is, for the parts of the screen that differ.
struct ChatEngineInfo {
    var id: String
    var name: String
    /// Prefix of its saved settings ("codex" → "codexLastChat", "codexDrafts"…).
    var defaultsPrefix: String
    var permissions: [ChatPermission]
    var defaultPermission: String
    /// Highlights: progress, unread dots, limit bars.
    var accent: Color
    /// The account it signs in with ("ChatGPT", "Claude").
    var accountName: String
    var canSignOut = true
    /// The message field's hint while a turn runs.
    var runningHint: String
}

private struct ChatAccentKey: EnvironmentKey {
    static let defaultValue = ChatTheme.accent
}

extension EnvironmentValues {
    /// The open engine's highlight colour.
    var chatAccent: Color {
        get { self[ChatAccentKey.self] }
        set { self[ChatAccentKey.self] = newValue }
    }
}

/// A message on its way to the engine, with the options chosen for it.
struct ChatMessage {
    var text: String
    var images: [URL]
    var model: String?
    var effort: String?
    var permission: String
}

/// One AI agent behind the shared chat screen. It talks its own protocol and reports what happens
/// through the `ChatStore` it's attached to (`upsert`, `buffer`, `setActive`, `turnEnded`…).
protocol ChatBackend: AnyObject {
    var info: ChatEngineInfo { get }
    var isRunning: Bool { get }
    func attach(_ store: ChatStore)
    func start() async throws
    /// Reads the account and its limits into the store.
    func refreshAccount() async
    func loadModels() async -> [ChatModel]
    func listThreads() async -> [ChatThread]?
    /// Loads a chat's history into the store (`showHistory`); false if it couldn't.
    func loadHistory(_ id: String) async -> Bool
    func newChat(in folder: URL) async -> ChatThread?
    /// Starts a turn, or adds to the running one. Throws if it wasn't sent.
    func send(_ message: ChatMessage, to thread: String) async throws
    func interrupt(_ thread: String) async
    /// A new chat with this one's history: all of it, or up to and including the answer `through`.
    func fork(_ thread: String, through entry: String?) async -> ChatThread?
    func answer(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String])
    func rename(_ thread: String, to name: String) async
    func delete(_ thread: String) async
    func findFiles(_ query: String, in folder: String) async -> [ChatFileMatch]
    /// Starts signing in; returns an error to show, or nil.
    func signIn() async -> String?
    func signOut() async
    /// Spends a free limit reset; returns what happened. Engines without resets never get asked.
    func useResetCredit(_ credit: ChatResetCredit?) async -> String
    /// Whether a chat can move to another folder (Claude Code, Codex).
    var canMoveFolder: Bool { get }
    /// Moves a chat to another folder: its next steps run there. `trusted`: you agreed to let the AI work in it.
    func moveFolder(_ thread: String, to folder: URL, trusted: Bool) async -> FolderMove
    /// Compacts the chat's context (a summary of it so far replaces the history). False if the engine can't here.
    func compact(_ thread: String) async -> Bool
}

/// What moving a chat to another folder did.
enum FolderMove {
    case moved(String)
    /// Claude Code hasn't worked in this folder yet: ask first, then move again with `trusted`.
    case needsTrust(String)
    case failed(String)
}

extension ChatBackend {
    var canMoveFolder: Bool { false }
    func compact(_ thread: String) async -> Bool { false }
    /// The chat's saved text on disk, if the engine keeps one (to find its folder again by the files it names).
    func transcript(_ thread: String) -> URL? { nil }
    func moveFolder(_ thread: String, to folder: URL, trusted: Bool) async -> FolderMove {
        .failed("\(info.name) chats stay in the folder they started in.")
    }
}

/// Chats moved to another folder, kept across launches: the engines' own lists still name the first folder
/// until something is written in the new one.
enum FolderMoves {
    private static func key(_ engine: String) -> String { engine + "FolderMoves" }
    static func all(_ engine: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key(engine)) as? [String: String] ?? [:]
    }
    static func set(_ engine: String, _ thread: String, _ path: String) {
        var d = all(engine); d[thread] = path
        UserDefaults.standard.set(d, forKey: key(engine))
    }
    /// The list with moved chats in their new folders (if those still exist).
    static func apply(_ engine: String, _ list: [ChatThread]) -> [ChatThread] {
        let moves = all(engine)
        guard !moves.isEmpty else { return list }
        return list.map { t in
            var t = t
            if let path = moves[t.id], FileManager.default.fileExists(atPath: path) { t.cwd = path }
            return t
        }
    }
}
