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
| A site you added as a tab | Downloads that site's icon for the tab. | Once per added tab (also a link's tab) | [`Web/WebApps.swift`](Sources/AIIsland/Web/WebApps.swift) (`TabIcons`) |

Everything else is traffic of the services you choose to use:

- **Web tabs** (claude.ai, chatgpt.com, any site you add) are ordinary web pages in Apple's WebKit, talking to
  their own site. Their sign-ins and cookies live in AI Island's own web storage, separate from your browsers.
  *Settings → Privacy → Sign out of all services* erases them.
- **Remote Control** (on by default for chats started in the Claude tab, can be turned off in Settings): Claude
  Code connects the chat to claude.ai/code itself, as when you turn on Remote Control in Claude Code, so it also
  opens on the web and on your phone. AI Island only asks Claude Code to do it; it makes no connection of its own.
- **Writing into a Claude app chat** (only when you send a message or answer a question in one): it goes in
  through that chat's Remote Control page on claude.ai/code, opened in a hidden web view with the Claude tab's
  sign-in, the way you would type it there.
- **Sign in from your browser** (optional, only when you click it): see [below](#sign-in-from-your-browser).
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
- `~/Library/Application Support/Claude/claude-code-sessions`: read-only, to tell which chats belong to the
  Claude app (those are written into through Remote Control, never resumed here).
- The *names* of MCP servers from `~/.codex/config.toml`, `~/.claude.json` and Claude Desktop's config. Their
  settings, keys and environment are not read or shown.
- The names of running processes, only to tell whether Roblox Studio or Unity is open.
- Your browser's cookie file (Chrome, Firefox, Arc, Brave, Edge, Opera, Vivaldi, Yandex and similar), only for
  [Sign in from your browser](#sign-in-from-your-browser).

**Written:**
- `~/Documents/AI Island Notes`: your notes, as plain Markdown.
- `ISLAND.md` (and `.island/` for its pictures) in a project's folder: that project's notes, once you or its AI start
  them. New chats are told the file exists and what it's for (off in *Settings → Tabs & AI*). So that they aren't
  published by accident, both names are added to the repository's `.git/info/exclude`, a list that stays on your Mac.
- Files a web page offers to save, where you choose in the save window.
- `~/Library/Application Support/AI Island`: transcripts of AI agent tabs and tab icons.
- `~/Library/Caches/AI Island`: copies of pictures you attach to Claude chats.
- AI Island's own preferences (`UserDefaults`, domain `local.aiisland.app`).
- `~/Library/Logs/AI Island`: only if the app freezes for seconds — a note and a `sample` of what kept it busy,
  for finding the bug. Nothing is sent; share it only if you want to.

**Changed or deleted only when you ask:** deleting a Claude chat moves its file to the Trash. *Change folder…*
asks Claude Code or Codex to move the chat to the folder you pick; the engine moves its own chat file (and
Claude Code, after its own question, remembers that you trust the folder). Turning on
*Get the status from Claude Code's hooks* (Settings → Tabs & AI, after a dialog that shows what's added) adds
one hook to `~/.claude/settings.json` for `UserPromptSubmit`, `PostToolUse`, `Notification`, `Stop` and
`SessionEnd`, and keeps the old file as `settings.json.aiisland-backup`. The hook is a single shell line that
appends Claude Code's event (chat id, event name, message) to `~/Library/Application Support/AI Island/claude-hooks.log`;
it skips chats AI Island runs itself and never blocks Claude Code. Turning it off removes only that hook. Apart from
the project notes above, files in your projects are changed only by Claude Code, Codex or an agent, under the permission mode you picked in the
message box. Claude starts in **Ask**: it asks before every edit and command. Codex starts in **Auto**: it
works inside the project folder and asks for anything outside it.

## Processes it starts

- Claude Code, from the Claude app (in `~/Library/Application Support/Claude`) or your own install.
- `codex app-server`, from the ChatGPT/Codex app or your own install.
- The AI agents you add as tabs, with the command shown in *Settings → Tabs & AI*. They run through your login
  shell, like in Terminal.
- `/usr/bin/open`, only to relaunch AI Island after you change a setting that needs it.
- `/usr/bin/sample`, on AI Island itself, once, if it stays busy for 3 seconds (see Logs above).

AI Island never runs scripts or programs from chat content. Clicking a link to a program or script in a chat
reveals it in Finder instead of running it ([`Chat/MarkdownView.swift`](Sources/AIIsland/Chat/MarkdownView.swift)).

## macOS permissions

| Permission | Used? |
|---|---|
| Notifications | Optional: "done" and "needs your decision" alerts, only if you turn them on and allow them. |
| Accessibility, Input Monitoring | **No.** The global shortcut uses Carbon `RegisterEventHotKey`, and hover uses mouse-move events. Neither needs a permission. |
| Screen Recording, Camera, Microphone, Location, Contacts | **No** |
| Full Disk Access | **No** |
| Keychain | WebKit's own storage for the web tabs' sign-ins (macOS may ask once). And, only when you use *Sign in from your browser*, your browser's "Safe Storage" key: macOS asks you each time. |

## Sign in from your browser

Passkeys and "Continue with Google" can't run inside an app's embedded web page, so AI Island can copy a
sign-in you already have in your browser, for Claude, ChatGPT or any site you open in a tab. Supported:
Chromium browsers (Chrome, Arc, Brave, Edge, Opera, Vivaldi, Yandex Browser, Chromium, Dia, Comet) and Firefox
ones (Firefox, Zen, LibreWolf, Floorp, Waterfox). It happens **only when you click it** (the bar on a sign-in
page, a tab's right-click menu, or *Settings → Tabs & AI*), and only after a dialog that says what will happen
and waits for **Continue**. Then:

1. AI Island looks for browser profiles that have cookies for that one site (claude.ai or chatgpt.com). This
   reads names and dates only, not values, and is how the dialog knows which profile to offer.
2. Chromium browsers only: it asks macOS for the browser's "Safe Storage" key. macOS shows its own prompt and
   you decide; AI Island never sees your Mac password. Firefox stores cookies unencrypted, so no key is needed.
3. It unlocks only that site's cookies, in memory, and puts them into AI Island's own web storage, the same
   place a normal sign-in would. The temporary copy of the cookie file is deleted right away.

Nothing is sent anywhere, other sites' cookies are not unlocked, and your browser stays signed in.

**Safari and other browsers:** macOS doesn't let apps read Safari's cookies without Full Disk Access, which AI
Island doesn't ask for. Instead, *Paste Cookies…* shows step by step how to copy the "Cookie" request header
from the browser's developer tools and paste it in. It's stored the same way, in AI Island's web storage. Code:
[`Web/BrowserSignIn.swift`](Sources/AIIsland/Web/BrowserSignIn.swift).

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
