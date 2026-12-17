# Watch Tower — How to Use

Watch Tower keeps an eye on every `claude` session you have running in **Terminal.app**.
Rest your pointer at the edge of the screen (or press **⌥ Space**) and a panel slides out listing every session and what it's doing. You can jump to a session's tab, approve requests, send replies and start new sessions without hunting through tabs.

---

## 1. What you need

- A Mac running **macOS 13 (Ventura) or newer**
- **Swift**, from Xcode or the free Command Line Tools. If you're not sure, open Terminal and run `xcode-select --install`.
- Claude Code (`claude`) running in **Terminal.app**

---

## 2. Build and install (or update)

1. If you have an older copy, delete its folder first: `rm -rf ~/Downloads/WatchTower`
2. Double-click `WatchTower.zip` in Downloads to unzip it.
3. Run:

   ```bash
   cd ~/Downloads/WatchTower
   ./scripts/build_app.sh --install
   ```

The script quits any running copy, replaces `/Applications/Watch Tower.app` and opens the new one. Your hooks, settings, names and colors carry over.

---

## 3. First launch (one-time setup)

| Prompt | What it's for | What to do |
|---|---|---|
| **Connect Watch Tower to Claude Code?** | Adds hooks to `~/.claude/settings.json` so sessions report what they're doing. Your original file is backed up to `settings.json.watchtower-backup`. | **Install Hooks** |
| **Watch Tower wants to send notifications** | Banners when a session needs you | **Allow** |
| **…wants to control Terminal** | Finding, switching to, typing into and closing tabs | **OK** |
| **…wants to control System Events** | Pressing keys in Terminal: ⌘W (Purge), Esc (Deny), ⌘T (new tab) | **OK** |
| **Accessibility** (Settings → Setup → Allow Accessibility…) | Needed for those key presses | Turn Watch Tower on |

> claude sessions that were already running **before** the hooks were installed won't appear. Restart them (`claude --continue` picks up where you left off).

Every rebuild may make macOS ask for these permissions again. That's normal.

---

## 4. Opening Watch Tower

- **Hover** at the screen edge (right by default) for a moment. Move away and the panel tucks back in.
- **Press ⌥ Space** from any app. Use the arrow keys to pick a session, ⏎ to go to its tab, → to show details, 1–9 to jump straight to a row, and Esc to close.
- **Press ⌃⌥ J** to jump straight to the session that has been waiting for you longest.
- **Click the Dock icon or the 🔭 menu bar icon** to open the panel and keep it open.
- 📌 in the panel's header keeps it open; ✕ closes it.

You can change both shortcuts in **Settings → General**. If another app already uses one, Watch Tower tells you so you can pick another.

---

## 5. Reading the panel

**Top of the panel:** your Mac's total **CPU** and **memory**.

**Each session row shows:**
- an icon and status (see the table below), the session's name and how long it has been in that status
- what it's doing (e.g. *Using Bash*) or your last prompt
- a detail line: tab · tokens used · how full the context window is · CPU and memory used by this session (including commands it started) · git branch and number of changed files

| Icon | Status | Counts in red badges? |
|---|---|---|
| ✋ orange | **Needs your approval** | ✅ |
| ⛔ red | **Exited unexpectedly** | ✅ |
| 🔁 yellow | **Possibly stuck in a loop**: the same tool call 4+ times in a row | ✅ |
| ✅ blue | **Finished — your turn** | ✅ |
| 🌙 purple | **Quiet**: busy but no activity for 5+ min | ✅ |
| ⚙️ green | **Working** | — |
| ○ gray | **Ready**: just started | — |
| ■ gray | **Ended**: you exited claude, but the tab is still open | — |

Sessions that need you come first, longest-waiting at the top. The red numbers on the Dock icon and the menu bar icon count them.

The **footer** shows today's total tokens across all sessions, plus a dollar estimate if you've set prices (see Settings → Usage).

---

## 6. Doing things from the panel

**Go to a tab:** click a row. Terminal comes forward with that exact window and tab selected.

**Approve or deny:** when a session needs approval, its row shows the command or file Claude wants to touch, with two buttons:
- **Approve** answers Claude's prompt with its highlighted option, *Yes*.
- **Deny…** takes you to the tab and presses Esc, so you can tell Claude what to do instead.

Check the command shown before you approve, just as you would in Terminal. **Approve** is disabled when several tool calls are pending or the request is too long to show, and nothing is typed into a tab unless Claude is in the foreground there.

**Show details:** click the ⌄ arrow on a row (or press → when it's selected). Details include:
- **Message box:** type a reply and press Return. Watch Tower types it into that tab for you. If Claude is busy, your message waits until its next turn.
- **Context bar and token use:** input, output and cache tokens, plus cost if you've set prices.
- **Buttons:** open the project in Finder or your editor, or copy its path.
- **Files edited** and **recent activity:** prompts, tools used, approvals, problems.

**Right-click a row** to rename it ("auth refactor" instead of "api-server"), give it a **color tag**, **pin it to the top**, open it in Finder or your editor, or remove it from the list. Names, colors and pins stay with the tab, even after `/clear`.

**Start a new session:** click **+** in the header and pick a recent project, or **Choose Folder…**. Terminal opens a new tab (or window) and runs `claude` there.

**Purge:** Click the status icon on a ready, finished, ended or crashed session to select it, then click **Purge** in the footer. With nothing selected, Purge suggests all finished, ended and crashed sessions. Untick any you want to keep, then click **Close N tabs**. Watch Tower ends Claude in each one and closes the tab. A tab where something else is running (a dev server, ssh, a suspended job) is left open. Your conversations aren't deleted, so `claude --resume` can still bring any of them back.

---

## 7. Alerts

**Mac notifications** appear when a session needs approval, finishes, crashes or seems stuck. You can also turn them on for sessions that go quiet. Click a notification to jump to that tab. Choose which ones you get in **Settings → Alerts**.

**Phone alerts** use **ntfy**, a free push-notification app:
1. Install **ntfy** on your iPhone or Android phone.
2. In the app, subscribe to a topic with a long, hard-to-guess name, e.g. `rajeev-watchtower-7f3k9`.
3. In **Settings → Alerts**, turn on *Send alerts to my phone* and enter the same topic. Leave the server as `https://ntfy.sh`.
4. Click **Send a test to my phone**.

By default your phone is only alerted after 5 minutes without keyboard or mouse use, so it stays quiet while you're at your desk. Phone alerts include the session name (by default the project folder name), but never prompts, commands or file contents.

---

## 8. End-of-day summary

Click 📄 in the panel's header (or press ⌘Y while Watch Tower is active). The summary shows each session's prompts with times, files edited, commands run, finished turns and problems, plus total tokens and cost. You can pick any of the last 7 days, **Copy** the summary, or **Save to Desktop** as a Markdown file.

Summaries only include activity from while Watch Tower was running.

---

## 9. Settings

| Tab | What's there |
|---|---|
| **General** | Screen edge, hover delay, menu bar icon, keyboard shortcuts, grouping (by project or color tag), which editor "Open in…" uses, new tab or new window for new sessions, and the command that starts Claude |
| **Alerts** | Which Mac notifications you get, sound, how long before a session counts as quiet, phone alerts |
| **Usage** | Context window size (200K or 1M) and optional prices in $ per million tokens for the cost estimate. Leave prices at 0 if you're on a subscription. |
| **Setup** | Install or remove the hooks; check and fix permissions |

---

## 10. Troubleshooting

**A session isn't showing up:** it was probably started before the hooks were installed, so restart it. Also check **Settings → Setup** says *Installed*.

**Approve, reply or switching tabs does nothing:** allow Watch Tower in **System Settings → Privacy & Security → Automation** (for both Terminal and System Events).

**Deny, Purge or new tabs don't work, or a new window opens instead of a tab:** allow **Accessibility** (Settings → Setup). If it's already on but still doesn't work after a rebuild, remove Watch Tower from the Accessibility list with the – button and add it again.

**No notifications:** open **System Settings → Notifications → Watch Tower** and allow them.

**Tokens show 0:** usage is read from Claude Code's own log files and updates after each reply. A brand-new session shows numbers after its first reply.

**Permissions seem stuck:**
```bash
tccutil reset AppleEvents local.watchtower.WatchTower
tccutil reset Accessibility local.watchtower.WatchTower
```

---

## 11. Uninstall

1. **Watch Tower → Remove Claude Code Hooks**
2. Quit Watch Tower and delete `/Applications/Watch Tower.app`.
3. Optionally delete its data: `rm -rf ~/.watchtower`

---

## 12. How it works (for the curious)

- **Hooks:** each claude session runs `~/.watchtower/hook.sh` on events such as prompt sent, tool used, needs permission, finished and ended. The script records which tab and process the event came from in a tiny file, then exits immediately. It can't block or change what Claude does, and it does nothing while Watch Tower isn't running.
- **Tokens and context** come from the transcripts Claude Code already keeps in `~/.claude/projects`. **Git status** comes from `git status`. **CPU and memory** come from `ps`.
- **Terminal control:** Watch Tower uses AppleScript to select tabs and type text, and System Events to press keys.
- **Your data** stays on your Mac, in `~/.watchtower` (session state, and daily history that's deleted after 30 days). The only thing that ever leaves it is the short phone alert, and only if you turn phone alerts on.
