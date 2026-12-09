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
    /// A new chat with this one's history.
    func fork(_ thread: String) async -> ChatThread?
    func answer(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String])
    func rename(_ thread: String, to name: String) async
    func delete(_ thread: String) async
    func findFiles(_ query: String, in folder: String) async -> [ChatFileMatch]
    /// Starts signing in; returns an error to show, or nil.
    func signIn() async -> String?
    func signOut() async
    /// Spends a free limit reset; returns what happened. Engines without resets never get asked.
    func useResetCredit(_ credit: ChatResetCredit?) async -> String
}
