# AI Island — architecture

## Idea

The MacBook notch becomes a panel with native **Claude Code** and **Codex** tabs (or Claude Code's
official web app, claude.ai/code) and any web tab the user adds — over any app, including full-screen Roblox Studio, without
switching apps, Spaces or keyboard focus.

With the Claude tab set to the web app, Claude Desktop chats are shared live through Claude Desktop's own **Remote Control**: a chat with
Remote Control on is the same live session on claude.ai/code, so a prompt written in the island shows
up in Claude Desktop immediately, and vice versa. "Connect new sessions to Remote Control" in Claude
Desktop turns it on for every new chat; existing chats use the switch in the chat's toolbar.

## Components (`Sources/AIIsland`)

| Folder | What it does |
|---|---|
| `App` | Entry point, menu bar item, settings window wiring. Accessory app (no Dock icon). |
| `Island` | Non-activating `NSPanel` at the notch: hover/hotkey/Esc/pin, mask-reveal animation, wings, edge resize, focus handed back on close. |
| `Web` | One persistent `WKWebView` per service (sign-ins persist), icon switcher, focus into the page's message box, hidden while collapsed, idle pages released after 10 min. |
| `Chat` | The shared chat screen for native AI tabs: `ChatStore` (state, queue, streaming, approvals, limits) and the `ChatBackend` protocol each engine implements; transcript, composer, markdown, approval cards. |
| `Claude` | Claude Code engine: one `claude -p` (stream-json) process per open chat, from the Claude app; chat list and history read from `~/.claude/projects`. See [CLAUDE-CODE-PROTOCOL.md](CLAUDE-CODE-PROTOCOL.md). |
| `Codex` | Codex engine (`CodexBackend`): runs the official `codex app-server` (JSON-RPC over stdio) from the ChatGPT app or the Codex CLI — threads grouped by project, streaming replies, diffs, approvals, models, limits. |
| `Island/Pointer` | While the island is open, follows the mouse with event monitors: hover highlights, pointing hand, keeping the cursor visible (tracking areas are unreliable in the non-activating panel). |
| `Roblox` | Read-only check of the process list for Roblox Studio's MCP bridge (`StudioMCP`). |
| `Desktop` | Reads Claude Code's session registry (`~/.claude/sessions/*.json`, read-only) for the notch indicator: working / done. Event-driven (DispatchSource on folder, files and pids). |
| `Settings` | UserDefaults-backed preferences applied live. |

## Decisions

- **Why an app at all:** a non-activating panel over full-screen apps, opened from the notch, that never
  takes focus from Roblox Studio — no built-in macOS feature (Safari web apps, the ChatGPT launcher)
  provides that.
- **Live sync = Remote Control** (claude.ai mode). The native Claude tab (1.4) drives the Claude Code CLI
  instead: chats are Claude Code's own sessions, but one open in Claude Desktop is continued as a copy.
  Rejected: hand-off by archiving chats in Desktop, Claude Desktop's internal peer socket (it carries
  agent-to-agent messages, not user prompts).
- **Sign-in inside the island:** use the e-mailed code, not the link (it opens another browser);
  Google blocks embedded sign-in.
- **Code signing:** local self-signed "AI Island Local" identity. Without an Apple Team ID macOS ties
  WebKit's keychain key to the build hash, so it asks once after each rebuild (never on normal launches).
- **One chat screen, several engines:** Codex and Claude Code share every view; an engine only maps its
  protocol to `ChatStore` events. A ready-made chat UI was considered and rejected (none fits a
  non-activating notch panel or these two local protocols).
- **Codex natively, not as a web page:** ChatGPT/Codex on the web runs in the cloud and can't reach local
  project folders; `codex app-server` is the same local server ChatGPT's own Codex UI uses.
- **Cursor while inactive:** the island never activates the app, and macOS ignores cursor changes from
  inactive apps; the `SetsCursorInBackground` connection property (as WebKit uses) allows the I-beam.
- **Privacy:** no telemetry, no backend; network traffic is only the hosted services themselves.
- **Idle cost (collapsed):** ~0% CPU for the page, ~0.4% for the app while a Desktop chat is working.
