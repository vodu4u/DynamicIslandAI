# AI Island

A Dynamic Island for the MacBook notch that hosts Claude Code, ChatGPT and Codex on top of
full-screen apps like Roblox Studio — without switching apps, Spaces or keyboard focus.

- Hover the notch or press ⌃⌥I to open; Esc, click outside or move away to close.
- One click on an icon in the top bar switches between Claude Code (claude.ai/code), ChatGPT and Codex.
- Claude Desktop chats with **Remote Control** on are the same live chat in the island:
  write in Desktop, continue from the notch, see the answer back in Desktop.
- The collapsed notch shows when Claude Desktop chats are working and when they finish.
- Resizable from its edges, pinnable, optional Liquid Glass (macOS 26).

No telemetry and no backend: the island hosts the services' official web apps and reads
Claude Desktop's local session registry read-only.

## Build

Requires macOS 15+ and the Command Line Tools (Xcode isn't needed).

```bash
./scripts/build-app.sh
open "build/AI Island.app"
```

The build is signed with a local code-signing identity named "AI Island Local" when one exists in your
keychain, ad-hoc otherwise. Without an Apple Developer Team ID, macOS asks once after each rebuild for
access to WebKit's keychain key — not on normal launches. `scripts/make-icon.swift` regenerates the app icon.

To show your Claude Desktop chats in the island, turn on Remote Control for them in Claude Desktop
(or enable "Connect new sessions to Remote Control" in its settings), then sign in to claude.ai inside
the island — use the e-mailed code; Google sign-in isn't available in embedded web views.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it works and why.

## Disclaimer

AI Island is an independent project. It is not affiliated with, endorsed by or sponsored by
Anthropic or OpenAI. Claude, Claude Code, ChatGPT and Codex are trademarks of their respective
owners; AI Island only displays their official web apps, which you sign in to yourself. Service
icons are read at runtime from the apps installed on your Mac and are not included in this repository.

## License

MIT — see [LICENSE](LICENSE).
