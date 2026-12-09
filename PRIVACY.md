# Privacy & Security

AI Island is a small, open-source macOS app (MIT). It has **no account, no server, no analytics and no
telemetry**. Everything below can be checked in the source code. The file and line pointers are there so you
(or an AI assistant you ask) can verify each claim.

## In short

- **Nothing about you is sent to the developer.** The project has no server and no analytics SDK, and it makes
  no requests of its own except one daily update check to GitHub, which you can turn off.
- **Your AI conversations go only to the AI service you use.** AI Island shows Claude, ChatGPT and Codex
  through their own official apps and command-line tools, signed in with your own accounts.
- **No special permissions.** It doesn't use Accessibility, Input Monitoring, Screen Recording, Full Disk
  Access, the microphone, the camera, contacts or location.
- **It never approves anything on its own.** When Claude Code, Codex or an agent asks permission to run a
  command or edit a file, the question is shown to you. AI Island doesn't answer it for you.
- **Reproducible download.** Release zips are built from this repository by GitHub Actions
  ([`.github/workflows/release.yml`](.github/workflows/release.yml)), with a SHA-256 checksum next to each one.

## Network

AI Island itself connects only to:

| Where | Why | When | Code |
|---|---|---|---|
| `api.github.com` (this repo's latest release) | Update check: reads the latest version number. Nothing is downloaded or uploaded. | Once a day; off in *Settings → General* | [`App/Updater.swift`](Sources/AIIsland/App/Updater.swift) |
| `127.0.0.1:34872` (your own Mac) | Asks a running `rojo serve` for the project name (Roblox developers). | While the island shows engine status | [`Engines/EngineStatus.swift`](Sources/AIIsland/Engines/EngineStatus.swift) |
| A site you added as a tab | Downloads that site's icon for the tab. | Once per added tab | [`Web/WebApps.swift`](Sources/AIIsland/Web/WebApps.swift) (`TabIcons`) |

Everything else is traffic of the services you choose to use:

- **Web tabs** (claude.ai, chatgpt.com, any site you add) are ordinary web pages in Apple's WebKit, talking to
  their own site. Their sign-ins and cookies live in AI Island's own web storage, separate from your browsers.
  *Settings → Privacy → Sign out of all services* erases them.
- **Claude Code tab:** runs the Claude Code that ships with the Claude app on your Mac. It talks to Anthropic
  with the Claude app's sign-in. AI Island never sees or stores your Claude password or tokens.
- **Codex tab:** runs OpenAI's official `codex app-server` on your Mac. It talks to OpenAI with your ChatGPT
  or Codex sign-in.
- **AI agent tabs** (Gemini CLI, OpenCode, GitHub Copilot, Kimi, Qoder, or one you add): run the agent's own
  command-line tool, which talks to its own service.

## Files

**Read:**
- `~/.claude/projects`: the Claude tab's chat list and history (Claude Code's own chat files).
- `~/.claude/sessions`: read-only, for the "working / done" status of Claude app chats in the notch.
- The *names* of MCP servers from `~/.codex/config.toml`, `~/.claude.json` and Claude Desktop's config. Their
  settings, keys and environment are not read or shown.
- The names of running processes, only to tell whether Roblox Studio or Unity is open.

**Written:**
- `~/Documents/AI Island Notes`: your notes, as plain Markdown.
- `~/Library/Application Support/AI Island`: transcripts of AI agent tabs and tab icons.
- `~/Library/Caches/AI Island`: copies of pictures you attach to Claude chats.
- AI Island's own preferences (`UserDefaults`, domain `local.aiisland.app`).

**Changed or deleted only when you ask:** deleting a Claude chat moves its file to the Trash. Files in your
projects are changed only by Claude Code, Codex or an agent, under the permission mode you picked in the
message box. Claude starts in **Ask**: it asks before every edit and command. Codex starts in **Auto**: it
works inside the project folder and asks for anything outside it.

## Processes it starts

- Claude Code, from the Claude app (`~/Library/Application Support/Claude/claude-code/...`) or your own install.
- `codex app-server`, from the ChatGPT/Codex app or your own install.
- The AI agents you add as tabs, with the command shown in *Settings → Tabs & AI*. They run through your login
  shell, like in Terminal.
- `/usr/bin/open`, only to relaunch AI Island after you change a setting that needs it.

AI Island never runs scripts or programs from chat content. Clicking a link to a program or script in a chat
reveals it in Finder instead of running it ([`Chat/MarkdownView.swift`](Sources/AIIsland/Chat/MarkdownView.swift)).

## macOS permissions

| Permission | Used? |
|---|---|
| Notifications | Optional: "done" and "needs your decision" alerts, only if you turn them on and allow them. |
| Accessibility, Input Monitoring | **No.** The global shortcut uses Carbon `RegisterEventHotKey`, and hover uses mouse-move events. Neither needs a permission. |
| Screen Recording, Camera, Microphone, Location, Contacts | **No** |
| Full Disk Access | **No** |
| Keychain | Only WebKit's own storage for the web tabs' sign-ins (macOS may ask once). |

## Is the download safe?

- **Open source.** All code is in this repository, in Swift, with no third-party packages
  ([`Package.swift`](Package.swift) has no dependencies).
- **Built in public.** Each release is built from its tagged commit by GitHub Actions, and the run's log is
  public. Compare the zip with its `.sha256` file (the two lines must match):
  ```bash
  shasum -a 256 AI-Island-macOS.zip; cat AI-Island-macOS.zip.sha256
  ```
- **Build it yourself** in one command, without Xcode (see [README → Build from source](README.md#build-from-source)).
- **Not notarized by Apple.** The app is ad-hoc signed because the project has no paid Apple Developer
  account. That's why macOS asks you to confirm the first launch (*Privacy & Security → Open Anyway*). It
  isn't a sign of malware, but it also means Apple hasn't scanned this build. Building from source is the way
  to avoid trusting a downloaded binary.
- **Not sandboxed.** AI Island has to start Claude Code and Codex and read their chat files, which App Sandbox
  doesn't allow. That's why this page lists exactly what it touches.

Check it yourself:

```bash
# Where does AI Island connect? Watch its connections while you use it:
nettop -p "$(pgrep -x AIIsland)"
# Which network calls does the code make? (all are listed above)
grep -rn "URLSession" Sources/
# What is the app signed with?
codesign -dv "/Applications/AI Island.app"
```

## Reporting a security problem

Please open a private report on GitHub (*Security → Report a vulnerability*) rather than a public issue.
See [SECURITY.md](SECURITY.md).
