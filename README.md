<p align="center">
  <img src="docs/images/banner.png" alt="Watch Tower: mission control for every Claude Code session you have running in Terminal" width="100%">
</p>

<p align="center">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white">
  <img alt="Native SwiftUI" src="https://img.shields.io/badge/UI-SwiftUI-0A84FF">
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <b>Running 5+ Claude Code sessions at once?</b><br>
  Watch Tower shows you which ones need you, lets you answer them, and gets you back into the right Terminal tab in one click.
</p>

<p align="center">
  <img src="docs/images/demo.gif" alt="Hovering at the screen edge opens the Watch Tower panel; clicking a session jumps to its Terminal tab" width="88%">
</p>

<p align="center"><sub>Rest your pointer on the screen edge → the panel slides out → click a session → you're back in its tab.</sub></p>

---

## Why

When you run several `claude` sessions in parallel, you spend more time **checking on them** than working with them: flipping through Terminal windows to find the one waiting for approval, the one that finished ten minutes ago, the one stuck retrying the same failing command.

Watch Tower is a small native Mac app that watches all of them for you:

- 🔴 **Red badge** on the Dock and menu bar when a session needs you
- 🖱️ **One click** (or **⌥ Space**) to see every session and jump to the right tab, even across multiple windows
- ✋ **Approve, deny or reply** from the panel without leaving what you're doing
- 📱 **Notifications** on your Mac, and optionally on your phone when you're away from your desk
- 📊 **Tokens, context, CPU, memory and git** for each session at a glance
- 🧹 **Purge** closes the sessions you select, or all finished ones at once

It's a native Mac app with no background services and no account. Nothing leaves your Mac unless you turn on phone alerts.

---

## Features

### See everything at a glance

<img src="docs/images/hero.png" alt="The Watch Tower panel over two Terminal windows, listing five sessions with their status" width="100%">

Every session shows **what it's doing and for how long**: needs approval, finished, possibly stuck in a loop, quiet, working or ended. It also shows tokens used, how full the context window is, CPU and memory (including the commands it started) and the git branch with changed files. Sessions that need you come first, longest-waiting at the top.

### Approve or deny without switching apps

<img src="docs/images/approve.png" alt="An approval request in the panel showing the exact command, with Approve and Deny buttons, next to Mac and phone notifications" width="100%">

When Claude asks permission, the row shows **the exact command or file** it wants to touch.
- **Approve** answers Claude's prompt with its highlighted option, *Yes*.
- **Deny…** takes you to the tab and presses Esc, so you can tell Claude what to do instead.

Approve is disabled if several tool calls are pending or the request is too long to show in full. Nothing is typed into a tab unless Claude is in the foreground there.

Mac notifications take you straight to the tab. Phone alerts (via the free [ntfy](https://ntfy.sh) app) can fire only after you've been away from your Mac for a few minutes.

### Reply, inspect and open projects

<img src="docs/images/details.png" alt="An expanded session showing a reply box, context bar, token use, editor buttons and recent activity" width="100%">

Expand a session to **send it a message**, check its **context window and token use** (with an optional cost estimate), open the project in **Finder, VS Code, Cursor, Zed, Xcode or Sublime Text**, and see its **recent activity**: prompts, tools used, files edited and approvals.

Right-click any session to **rename** it ("Rate limiting" instead of "api-server"), give it a **color tag**, or **pin it** to the top. You can also **group** sessions by project or color.

### Drive it from the keyboard

<img src="docs/images/keyboard.png" alt="Keyboard shortcuts: Option-Space opens the panel, Control-Option-J jumps to the session waiting longest" width="100%">

| Shortcut | What it does |
|---|---|
| **⌥ Space** | Open Watch Tower from any app |
| **↑ ↓** | Select a session |
| **⏎** | Go to its Terminal tab |
| **→ / ←** | Show / hide details |
| **1 – 9** | Jump straight to a session |
| **Esc** | Close |
| **⌃⌥ J** | Jump to the session that has waited longest, without opening the panel |

You can change both global shortcuts in Settings.

### End-of-day summary

<img src="docs/images/summary.png" alt="A daily summary listing each session's prompts, files edited, commands and token totals" width="100%">

See every session's prompts with times, the files it edited and how many commands it ran, plus the day's total tokens, for today or any of the last 7 days. **Save it to your Desktop** as Markdown for standups, timesheets or your own notes.

### And more

- **Start new sessions:** **+** opens a new Terminal tab (a new window without Accessibility) in a recent project or any folder, and runs `claude`.
- **Loop detection:** flags a session that repeats the same tool call over and over.
- **Crash detection:** notices when `claude` exits without ending its session.
- **Purge:** click the circle on ready or finished sessions to select them, or let Purge suggest all finished, ended and crashed ones. After you confirm, it ends Claude and closes each tab, leaving any tab where something else is running. Your conversations stay on disk, so `claude --resume` still works.
- **Mac stats:** total CPU and memory are always visible at the top of the panel.

<sub>Images are design renders of Watch Tower's interface; the real app can differ slightly in details.</sub>

---

## Install

### Requirements

- macOS 13 Ventura or newer
- Swift 5.9+ (from Xcode or the Command Line Tools: `xcode-select --install`)
- [Claude Code](https://docs.claude.com/en/docs/claude-code/overview) running in **Terminal.app**

### Build

```bash
git clone https://github.com/ForTheCodes/WatchTower.git
cd WatchTower
./scripts/build_app.sh --install
```

This builds **Watch Tower.app**, copies it to `/Applications` and opens it. Run the same command again to update.

### First launch

1. Click **Install Hooks** when asked. Watch Tower adds a small hook to `~/.claude/settings.json` so each session can report what it's doing. Your original file is backed up first.
2. Allow the permissions macOS asks for:
   - **Notifications**
   - **Automation** → Terminal and System Events (to switch to, type into and close tabs)
   - **Accessibility** (optional): lets Watch Tower press ⌘W, Esc and ⌘T for Purge, Deny and new tabs
3. **Restart any `claude` sessions that were already running**, because Claude Code reads hooks when a session starts. `claude --continue` picks up where you left off.

That's it. Rest your pointer on the right edge of the screen, or press **⌥ Space**.

The full guide is in **[HOW_TO_USE.md](HOW_TO_USE.md)**: every feature, phone alerts, settings, troubleshooting and uninstalling.

---

## How it works

```
 claude (Terminal tab) ──hook──▶ ~/.watchtower/hook.sh ──writes──▶ ~/.watchtower/events/*.json
                                                                           │
                                                   Watch Tower.app ◀───────┘
                                                      │   reads Claude's transcripts (tokens, context)
                                                      │   runs ps and git status (CPU, memory, branch)
                                                      ▼
                                       AppleScript ──▶ Terminal (switch tab, type, close)
```

- **Hooks:** Claude Code runs `hook.sh` on events such as *prompt sent*, *tool used*, *needs permission*, *finished* and *session ended*. The script records the event, the session's Terminal tab and its process ID, then exits. It **always exits successfully**, so it can never block or change what Claude does, and it does nothing while Watch Tower isn't running.
- **The app** turns those events into the session list. It reads Claude Code's own transcripts in `~/.claude/projects` for token usage, and uses `ps` and `git` for resources and branch info.
- **Terminal control** uses AppleScript to find tabs by their tty, so it jumps to the right tab even with many windows open.

### Privacy

Everything stays on your Mac. Session state and history (including prompts and commands) are in `~/.watchtower`, and your settings are in macOS preferences. There's no analytics, no account and no network access, apart from phone alerts if you turn them on. Those include the session name (by default the project folder name), but never prompts, commands or file contents. Daily history is deleted after 30 days.

---

## FAQ

**Does it work with iTerm2, Ghostty, Warp, VS Code or tmux?**
Not yet; this version supports **Terminal.app**. Sessions inside `tmux` are tracked, but Watch Tower can't jump to their tab. Support for other terminals is the top item on the roadmap, and PRs are welcome.

**Will it slow Claude down?**
Not noticeably. The hook writes a small file per event and typically finishes in under a tenth of a second.

**Do I need an Anthropic API key?**
No. Watch Tower never talks to Claude or Anthropic; it only watches your local sessions. The cost estimate is optional and uses prices you enter yourself.

**How do I remove it?**
Choose **Watch Tower → Remove Claude Code Hooks**, quit the app and delete it from Applications. To remove its data too:

```bash
rm -rf ~/.watchtower
rm -f ~/.claude/settings.json.watchtower-backup
defaults delete local.watchtower.WatchTower
```

---

## Roadmap

- [ ] iTerm2, Ghostty and Warp support
- [ ] Jump into `tmux` panes
- [ ] Signed and notarized download (no building required)
- [ ] Approve with "don't ask again"
- [ ] Per-project cost reports

Have an idea? [Open an issue](../../issues).

## Contributing

Issues and pull requests are welcome. The app is plain Swift Package Manager:

```bash
swift build                      # compile
./scripts/build_app.sh           # build Watch Tower.app into ./build
```

The code is small and split by job: `SessionStore.swift` (state), `TerminalBridge.swift` (AppleScript), `HookInstaller.swift` (hooks), `PanelView.swift` (UI).

## License

[MIT](LICENSE)

---

<sub>Watch Tower is an independent open-source project. It is not affiliated with, endorsed by or sponsored by Anthropic. Claude and Claude Code are trademarks of Anthropic, PBC.</sub>
