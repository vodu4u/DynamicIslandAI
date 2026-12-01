import AppKit
import Darwin
import Observation
import SwiftUI

/// Whether the Roblox Studio MCP bridge is running (agents can read and edit the open place).
/// A read-only look at the process list, refreshed only while the island is open.
@Observable
final class RobloxStatus {
    static let shared = RobloxStatus()

    private(set) var mcpRunning = false

    func refresh() {
        let running = Self.isRunning("StudioMCP")
        if running != mcpRunning { mcpRunning = running }
    }

    /// Whether a process with this short name exists (no subprocess, no permissions needed).
    private nonisolated static func isRunning(_ name: String) -> Bool {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 64)
        return pids.prefix(Int(max(n, 0))).contains { pid in
            pid > 0 && proc_name(pid, &buffer, UInt32(buffer.count)) > 0 && strcmp(buffer, name) == 0
        }
    }
}

/// "● MCP" pill in the island's top bar.
struct RobloxStatusView: View {
    let status: RobloxStatus
    let visible: Bool

    var body: some View {
        let on = status.mcpRunning
        HStack(spacing: 4) {
            Circle().fill(on ? Color.green : Color.white.opacity(0.25)).frame(width: 6, height: 6)
            Text("MCP").font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(on ? .primary : .tertiary)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .help(on ? "Roblox Studio MCP is running: agents can read and edit the open place"
                 : "Roblox Studio MCP isn't running")
        .task(id: visible) {
            while visible, !Task.isCancelled {
                status.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}
