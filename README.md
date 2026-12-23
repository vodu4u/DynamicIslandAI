<p align="center">
  <img src="Resources/AppIcon-1024.png" width="168" alt="AI Island icon">
</p>

<h1 align="center">AI Island</h1>

<p align="center">
  <b>Claude Code and Codex in your MacBook's notch.</b><br>
  Hover the notch, type, move on — over full-screen apps, without switching apps or losing focus.
</p>

<p align="center">
  <a href="https://github.com/vodu4u/DynamicIslandAI/releases/latest/download/AI-Island-macOS.zip"><b>⬇ Download AI Island for macOS</b></a>
  &nbsp;·&nbsp; macOS 15+ &nbsp;·&nbsp; Apple Silicon &amp; Intel &nbsp;·&nbsp; free &amp; open source
</p>

---

## Why

You're deep in Roblox Studio (or Xcode, Figma, a game engine…) in full screen and want to ask Claude
something. Switching to another app breaks the flow, kicks you to another Space and steals keyboard focus.
AI Island puts your AI right under the notch instead: it opens on hover, never activates over your app,
and when it closes your keystrokes go straight back to where you were.

## Features

- **Lives in the notch** — blends into it when idle; opens on hover, a click, a scroll or only with <kbd>⌃</kbd><kbd>⌥</kbd><kbd>I</kbd> (your choice),
  closes with <kbd>Esc</kbd>, a click outside or when the cursor leaves.
- **One click between AIs** — native **Claude Code** and **Codex** tabs (or the claude.ai web app, if you
  prefer), and any site you add with **+** (e.g. Discord); each stays signed in and keeps its page while you switch.
  Links to other sites open in small tabs beside the page they came from.
- **Claude Code on this Mac** — the same chat screen as Codex, running the Claude Code that comes with the
  Claude app, signed in with its account: your Claude Code chats grouped by project, streaming replies,
  approvals for commands and edits, Claude's questions, Ask / Accept edits / Plan / Full access modes,
  model and effort pickers, queue, stop, forks from any message, 5-hour and weekly limits, context usage. Chats stay Claude
  Code's own, so they also show up in the Claude app and `claude --resume`.
- **Codex on this Mac** — chats grouped by project folder, running Codex locally in your project with your
  ChatGPT account (via the official `codex app-server`): diffs of every edited file, model / reasoning /
  permission pickers, approvals, image attachments, plan limits and token usage.
- **Any AI agent as a tab** — Gemini CLI, OpenCode, GitHub Copilot, Kimi, Qoder or any tool that speaks the
  [Agent Client Protocol](https://agentclientprotocol.com): the same chat screen, approvals, plans and diffs.
- **A real chat for Codex** — live plan and progress, approvals for commands, edits and MCP tools, lists and
  formatting as you type, `@` to mention project files, image and file drops, highlighted code.
- **Continue anywhere with Remote Control** — chats you start in the island turn on Claude Code's Remote Control,
  so the same chat also opens on claude.ai/code and in the Claude app on your phone (can be turned off). Prefer
  the website? Set the Claude tab to the claude.ai site instead.
- **Official status hooks** — optionally, Claude Code's own hooks tell the island when a chat works, waits for you
  or is done; turning them on shows exactly what's added to Claude Code's settings.
- **Tab status at a glance** — a blue dot while an AI works, a check mark when it's done; each AI has its own
  colour for progress and task lists, and chat tabs can be given colours too. A chat that finishes while you're
  in another one lights up in the tabs and the list (a sweep of light, then a soft glow) until you open it.
- **Sign in from your browser** — where passkeys or "Continue with Google" can't run inside the island, one
  click copies your sign-in from Chrome, Firefox, Arc, Brave, Edge, Opera, Vivaldi, Yandex and others, for any
  site. From Safari: paste the cookies by hand, with step-by-step instructions. Always asks first, inside the island.
- **Status in the notch** — a spinner while Claude or Codex is working, an orange hand when one waits for your
  decision, a check mark when it's done; opening the island jumps to that chat. When one finishes while another
  still works, the finished one shows for a moment, with an optional sound and a Siri-like glow around the
  notch. Optional macOS notifications.
- **Update check** — once a day AI Island asks GitHub for the latest release and offers its page (can be turned
  off in Settings; nothing is downloaded or sent).
- **Notes beside the chat** — a notebook panel with checklists, headings, links, lists and pictures (right-click for
  all of them), saved as plain Markdown in Documents. Drag a picture, link or file from it into a chat.
- **Project notes** — a project can have its own short notes, `ISLAND.md` in its folder, shown under *This project*.
  The AI working there can write your tasks and deadlines into it and link to them (can be turned off).
- **Engine and MCP status** — a Roblox Studio or Unity icon appears while the engine is open; hover it for every
  MCP server your AI apps use and who it's running for, plus Rojo.
- **Your way to switch** — keyboard shortcuts, mouse buttons, two-finger swipes over the island; every one can
  be changed or removed. Turn Claude or Codex off to use the island for your own tabs only.
- **Over full-screen apps** — no Space switch, no focus theft; focus returns to your app when it closes.
- **Make it yours** — resize from the edges, pin it open (pin button, mouse wheel button, or a Force Click / two-finger click on the island),
  drag tabs into the order you like, drag a file onto the notch to open it, pick the open/close animation (Island, Elastic, Fade,
  Slide, Zoom, Instant), Liquid Glass on macOS 26.
- **Light** — ~0% CPU while collapsed; tabs switch instantly and stay loaded.
- **Private** — no telemetry, no servers of its own, no Accessibility or Full Disk Access. What it reads, writes
  and connects to, and how to check it yourself: [PRIVACY.md](PRIVACY.md).

## Install

1. [Download `AI-Island-macOS.zip`](https://github.com/vodu4u/DynamicIslandAI/releases/latest/download/AI-Island-macOS.zip),
   unzip it and move **AI Island** to **Applications**.
2. Open it. The app isn't notarized by Apple, so the first launch is blocked:
   open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. Or in Terminal:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/AI Island.app"
   ```
3. Hover the notch and sign in to the services you use. The Codex tab needs the ChatGPT app or the Codex
   CLI installed and uses its sign-in; the Claude tab needs the Claude app (it includes Claude Code) and uses
   its sign-in. For claude.ai and other sites, sign in with the **e-mailed code**, or right-click the tab →
   **Sign in from Your Browser…** (Google sign-in and passkeys aren't available in embedded web views).

### Use it with Claude Desktop

The Claude tab lists your Claude Code chats. If a chat is open in the Claude app at the same time, Claude Code
continues it from the island as a copy, so finish it in one place.

To use the claude.ai page instead, choose *AI Island Settings → Tabs & AI → Claude tab shows → claude.ai page*.
Then turn on **Remote Control** for a chat in Claude Desktop (the switch in the chat's toolbar), or enable
*Claude Desktop Settings → Claude Code → Connect new sessions to Remote Control*. Those chats then appear in
the island as the same live session.

## Build from source

Requires macOS 15+ and the Command Line Tools — Xcode isn't needed.

```bash
git clone https://github.com/vodu4u/DynamicIslandAI.git
cd DynamicIslandAI
./scripts/build-app.sh            # → build/AI Island.app
open "build/AI Island.app"
```

`UNIVERSAL=1 ./scripts/build-app.sh` builds Apple Silicon + Intel; `./scripts/release.sh` packages a release.
Pushing a version tag (`git tag v1.1.0 && git push origin v1.1.0`) builds it on GitHub Actions and publishes the release.
See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it works.

## Disclaimer

AI Island is an independent project and is not affiliated with, endorsed by or sponsored by Anthropic or
OpenAI. Claude, Claude Code, ChatGPT and Codex are trademarks of their respective owners. AI Island only
displays their official web apps and runs their official command-line tools already on your Mac, which you
sign in to yourself; service icons are read from the apps
installed on your Mac and are not included in this repository.

## License

MIT — see [LICENSE](LICENSE).
