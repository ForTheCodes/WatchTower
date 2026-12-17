import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings: AppSettings
    let store: SessionStore
    let stats = SystemStats()
    let panelState = PanelState()
    let notifier: Notifier

    private var panel: EdgePanelController?
    private var watcher: EventWatcher?
    private var settingsWindow: NSWindow?
    private var summaryWindow: NSWindow?
    private var summaryModel: SummaryModel?
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []

    private static let openHotKeyID: UInt32 = 1
    private static let jumpHotKeyID: UInt32 = 2

    override init() {
        let settings = AppSettings()
        self.settings = settings
        self.store = SessionStore(settings: settings)
        self.notifier = Notifier(settings: settings)
        super.init()
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = AppIcon.make()
        buildMainMenu()
        writePIDFile()

        notifier.setup()
        notifier.onOpen = { [weak self] id in
            guard let self, let session = self.store.session(withID: id) else { return }
            self.focus(session)
        }
        store.onAlert = { [weak self] alert in self?.notifier.handle(alert) }
        store.onBadgeChange = { [weak self] count in self?.updateStatusItem(count) }

        let watcher = EventWatcher(dir: HookInstaller.eventsDir) { [weak self] events in
            self?.store.apply(events)
        }
        self.watcher = watcher
        store.drainEvents = { [weak watcher] in watcher?.drain() }
        store.start()      // loads saved sessions first…
        watcher.start()    // …then applies any new events on top
        stats.start()

        let root = PanelView(store: store, stats: stats, state: panelState, settings: settings, actions: makePanelActions())
        let panel = EdgePanelController(settings: settings, state: panelState, rootView: root)
        panel.setKeyHandler { [weak self] event, editing in
            self?.handleKey(event, editing: editing) ?? false
        }
        self.panel = panel
        panel.start()

        observeSettings()

        if !HookInstaller.isInstalled() {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.offerHookInstall() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.save()
        try? FileManager.default.removeItem(at: HookInstaller.pidFileURL)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon opens the panel pinned.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.showPinned()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        addItem(to: menu, "Show Watch Tower", #selector(showPanel), "")
        addItem(to: menu, "Jump to Session Waiting Longest", #selector(jumpToWaiting), "")
        addItem(to: menu, "Today's Summary", #selector(openSummary), "")
        return menu
    }

    // MARK: - Settings observers

    private func observeSettings() {
        settings.$showMenuBarIcon
            .sink { [weak self] show in self?.setStatusItemVisible(show) }
            .store(in: &cancellables)
        settings.$openHotKey
            .sink { [weak self] id in self?.registerOpenHotKey(id) }
            .store(in: &cancellables)
        settings.$jumpHotKey
            .sink { [weak self] id in self?.registerJumpHotKey(id) }
            .store(in: &cancellables)
    }

    private func registerOpenHotKey(_ id: String) {
        let preset = HotKeyPreset.find(id, in: HotKeyPreset.openChoices)
        let ok = HotKeyCenter.shared.register(id: Self.openHotKeyID, preset: preset) { [weak self] in
            self?.panel?.toggleForKeyboard()
            self?.selectFirstIfNeeded()
        }
        if !ok { store.flash("\(preset.label) is already used by another app. Pick a different shortcut in Settings.", seconds: 10) }
    }

    private func registerJumpHotKey(_ id: String) {
        let preset = HotKeyPreset.find(id, in: HotKeyPreset.jumpChoices)
        let ok = HotKeyCenter.shared.register(id: Self.jumpHotKeyID, preset: preset) { [weak self] in
            self?.jumpToWaiting()
        }
        if !ok { store.flash("\(preset.label) is already used by another app. Pick a different shortcut in Settings.", seconds: 10) }
    }

    // MARK: - Menu bar icon

    private func setStatusItemVisible(_ visible: Bool) {
        if visible, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: "binoculars.fill", accessibilityDescription: "Watch Tower")
            item.button?.imagePosition = .imageLeading
            item.button?.target = self
            item.button?.action = #selector(showPanel)
            statusItem = item
            updateStatusItem(store.needsYouCount)
        } else if !visible, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateStatusItem(_ count: Int) {
        guard let button = statusItem?.button else { return }
        if count > 0 {
            button.attributedTitle = NSAttributedString(
                string: " \(count)",
                attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.menuBarFont(ofSize: 0)]
            )
        } else {
            button.title = ""
        }
    }

    // MARK: - Panel actions

    private func makePanelActions() -> PanelActions {
        PanelActions(
            focus: { [weak self] session in self?.focus(session) },
            openSettings: { [weak self] in self?.openSettings() },
            installHooks: { [weak self] in self?.installHooks() },
            close: { [weak self] in self?.panel?.hide() },
            openSummary: { [weak self] in self?.openSummary() },
            remove: { [weak self] session in self?.store.remove(session) },
            purge: { [weak self] ids in self?.purge(ids) },
            approve: { [weak self] session in self?.approve(session) },
            deny: { [weak self] session in self?.deny(session) },
            reply: { [weak self] session, text in self?.reply(session, text) },
            newSession: { [weak self] path in self?.newSession(at: path) },
            chooseFolder: { [weak self] in self?.chooseFolderForNewSession() },
            openFinder: { session in
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.cwd)])
            },
            openEditor: { [weak self] session in self?.openInEditor(session) }
        )
    }

    private func focus(_ session: Session) {
        if !panelState.pinned { panel?.hide() }
        Task { [weak self] in
            guard let tty = session.tty else {
                TerminalBridge.activateTerminal()
                return
            }
            let found = await TerminalBridge.focus(tty: tty)
            if !found {
                TerminalBridge.activateTerminal()
                self?.store.flash("Couldn't find the Terminal tab for \(session.displayName).")
            }
        }
    }

    /// Re-reads the session just before typing into its tab. Returns nil (and says why) if the
    /// keys could go to a shell, another program or a different prompt than the one you saw.
    private func sessionSafeToType(_ shown: Session) -> Session? {
        store.drainEvents?()
        guard let current = store.session(withID: shown.id), current.sessionID == shown.sessionID else {
            store.flash("That session has changed. Check the tab.")
            return nil
        }
        guard store.isClaudeInFront(current) else {
            store.flash("Nothing was sent: Claude isn't in the foreground of \(current.displayName)'s tab. Check the tab.", seconds: 10)
            return nil
        }
        return current
    }

    private func approve(_ session: Session) {
        guard let current = sessionSafeToType(session), let tty = current.tty else { return }
        guard current.state == .needsApproval, current.approvalBlocker == nil,
              current.approvalToken == session.approvalToken, current.pendingCalls == session.pendingCalls else {
            store.flash("Nothing was sent: the request changed. Check the tab.", seconds: 10)
            return
        }
        // One press per prompt.
        store.update(current.id) { $0.approvalToken = nil }
        Task { [weak self] in
            let ok = await TerminalBridge.sendText("", tty: tty)
            if ok {
                self?.store.note(session.id, "Approved from Watch Tower")
            } else {
                self?.store.flash("Couldn't reach that tab. Allow Watch Tower to control Terminal in Settings.")
            }
        }
    }

    private func deny(_ session: Session) {
        guard let current = sessionSafeToType(session), let tty = current.tty else { return }
        guard current.state == .needsApproval else {
            store.flash("Nothing was sent: Claude is no longer asking for permission.")
            return
        }
        panel?.hide()
        Task { [weak self] in
            let ok = await TerminalBridge.pressEscape(tty: tty)
            if ok {
                self?.store.note(session.id, "Denied from Watch Tower")
            } else {
                _ = await TerminalBridge.focus(tty: tty)
                self?.store.flash("Opened the tab. Press Esc there to deny (Watch Tower needs Accessibility to press it for you).", seconds: 10)
            }
        }
    }

    private func reply(_ session: Session, _ text: String) {
        guard let current = sessionSafeToType(session), let tty = current.tty else {
            panelState.replyText = text   // keep what you wrote
            return
        }
        guard current.state != .needsApproval else {
            panelState.replyText = text
            store.flash("Nothing was sent: Claude is asking for permission. Approve or deny first.")
            return
        }
        Task { [weak self] in
            let ok = await TerminalBridge.sendText(text, tty: tty)
            if ok {
                self?.store.flash("Sent to \(session.displayName).", seconds: 3)
            } else {
                self?.store.flash("Couldn't reach that tab. Allow Watch Tower to control Terminal in Settings.")
            }
        }
    }

    private func newSession(at path: String) {
        panel?.hide()
        let command = settings.newSessionCommand
        let inTab = settings.newSessionTarget == .tab
        Task { [weak self] in
            let ok = await TerminalBridge.newSession(path: path, command: command, inNewTab: inTab)
            if !ok { self?.store.flash("Couldn't open Terminal. Allow Watch Tower to control Terminal in Settings.") }
        }
    }

    private func chooseFolderForNewSession() {
        panel?.hide()
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "Start Claude Here"
        openPanel.message = "Choose a project folder for the new Claude session"
        NSApp.activate(ignoringOtherApps: true)
        if openPanel.runModal() == .OK, let url = openPanel.url {
            newSession(at: url.path)
        }
    }

    private func openInEditor(_ session: Session) {
        let folder = URL(fileURLWithPath: session.cwd)
        guard let appURL = settings.editor.appURL else {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
            return
        }
        NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func purge(_ ids: Set<String>) {
        panelState.purgeInProgress = true
        Task { [weak self] in
            guard let self else { return }
            await self.store.purge(ids: ids)
            self.panelState.purgeInProgress = false
            self.panelState.purging = false
            self.panelState.purgeSelection = []
        }
    }

    // MARK: - Keyboard

    private func selectFirstIfNeeded() {
        let ids = store.orderedIDs(groupBy: settings.groupBy)
        if panelState.selectedID == nil || !ids.contains(panelState.selectedID ?? "") {
            panelState.selectedID = ids.first
        }
    }

    private func handleKey(_ event: NSEvent, editing: Bool) -> Bool {
        let escape: UInt16 = 53
        if event.keyCode == escape {
            if panelState.renamingID != nil { panelState.renamingID = nil; return true }
            if editing { panel?.endTextEditing(); return true }
            if panelState.purging && !panelState.purgeInProgress { panelState.purging = false; return true }
            panel?.hide()
            return true
        }
        if editing { return false }   // let text fields have every other key

        let ids = store.orderedIDs(groupBy: settings.groupBy)
        let current = panelState.selectedID.flatMap { ids.firstIndex(of: $0) }

        switch event.keyCode {
        case 125:   // down
            guard !ids.isEmpty else { return true }
            panelState.selectedID = ids[min((current ?? -1) + 1, ids.count - 1)]
            return true
        case 126:   // up
            guard !ids.isEmpty else { return true }
            panelState.selectedID = ids[max((current ?? ids.count) - 1, 0)]
            return true
        case 36, 76:   // return, enter
            if let id = panelState.selectedID, let session = store.session(withID: id) { focus(session) }
            return true
        case 124:   // right
            if let id = panelState.selectedID {
                panelState.replyText = ""
                panelState.expandedID = id
            }
            return true
        case 123:   // left
            panelState.expandedID = nil
            return true
        default:
            if let characters = event.charactersIgnoringModifiers, let number = Int(characters),
               (1...9).contains(number), number <= ids.count,
               let session = store.session(withID: ids[number - 1]) {
                focus(session)
                return true
            }
            return false
        }
    }

    @objc func jumpToWaiting() {
        if let session = store.longestWaiting {
            focus(session)
        } else {
            store.flash("Nothing needs you right now.", seconds: 3)
            panel?.showPinned()
        }
    }

    // MARK: - Windows

    @objc func showPanel() {
        panel?.showPinned()
    }

    @objc func openSettings() {
        if !panelState.pinned { panel?.hide() }
        if settingsWindow == nil {
            let actions = SettingsActions(
                installHooks: { [weak self] in self?.installHooks() },
                removeHooks: { [weak self] in self?.removeHooks() },
                testPhone: { [weak self] in self?.testPhone() },
                testNotification: { [weak self] in
                    self?.notifier.postLocal(title: "Watch Tower test", body: "Notifications are working.", sessionID: "")
                }
            )
            let view = SettingsView(settings: settings, store: store, actions: actions)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Watch Tower Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func openSummary() {
        if !panelState.pinned { panel?.hide() }
        if summaryWindow == nil {
            let model = SummaryModel { [weak self] offset in
                self?.summaryText(forOffset: offset) ?? ""
            }
            summaryModel = model
            let view = SummaryView(
                model: model,
                onCopy: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.text, forType: .string)
                },
                onSave: { [weak self] in self?.saveSummary(model) }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Claude Code Summary"
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 680, height: 600))
            window.center()
            summaryWindow = window
        }
        store.save()
        summaryModel?.refresh()
        NSApp.activate(ignoringOtherApps: true)
        summaryWindow?.makeKeyAndOrderFront(nil)
    }

    private func summaryText(forOffset offset: Int) -> String {
        let date = SummaryModel.date(forOffset: offset)
        let day = DayKey.string(for: date)
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        let tokens = offset == 0 ? store.todayTokens : (store.tokenLedger[day] ?? TokenUsage())
        return SummaryBuilder.build(title: formatter.string(from: date),
                                    entries: store.history.entries(for: day),
                                    tokens: tokens, rates: settings.rates)
    }

    private func saveSummary(_ model: SummaryModel) {
        let day = DayKey.string(for: SummaryModel.date(forOffset: model.dayOffset))
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? HookInstaller.home.appendingPathComponent("Desktop")
        let url = desktop.appendingPathComponent("Claude Code summary \(day).md")
        do {
            try model.text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            showError("Couldn't save the summary", error)
        }
    }

    private func testPhone() {
        notifier.push(title: "Watch Tower test", body: "Phone alerts are working.") { ok in
            MainActor.assumeIsolated {
                let alert = NSAlert()
                alert.messageText = ok ? "Test sent" : "Phone test failed"
                alert.informativeText = ok
                    ? "Check the ntfy app on your phone."
                    : "Couldn't reach the ntfy server. Check the server address, the topic and your internet connection."
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    // MARK: - Hooks

    @objc func installHooks() {
        do {
            try HookInstaller.install()
            store.hooksInstalled = true
            store.flash("Hooks installed. Restart any claude sessions that were already running so they show up.", seconds: 12)
        } catch {
            showError("Couldn't install the hooks", error)
        }
    }

    @objc func removeHooks() {
        do {
            try HookInstaller.uninstall()
            store.hooksInstalled = false
            store.flash("Hooks removed. Restart claude sessions to stop them reporting.", seconds: 10)
        } catch {
            showError("Couldn't remove the hooks", error)
        }
    }

    private func offerHookInstall() {
        let alert = NSAlert()
        alert.messageText = "Connect Watch Tower to Claude Code?"
        alert.informativeText = """
        Watch Tower adds small hooks to ~/.claude/settings.json so each claude session can report \
        what it's doing. Your current settings file is backed up first, and you can remove the hooks \
        any time from Settings.
        """
        alert.addButton(withTitle: "Install Hooks")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            installHooks()
        }
    }

    private func showError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Setup

    /// The hook script only records events while this pid is alive.
    private func writePIDFile() {
        try? FileManager.default.createDirectory(at: HookInstaller.baseDir, withIntermediateDirectories: true)
        try? String(getpid()).write(to: HookInstaller.pidFileURL, atomically: true, encoding: .utf8)
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Watch Tower",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        addItem(to: appMenu, "Settings…", #selector(openSettings), ",")
        addItem(to: appMenu, "Show Watch Tower", #selector(showPanel), "0")
        addItem(to: appMenu, "Jump to Session Waiting Longest", #selector(jumpToWaiting), "j")
        addItem(to: appMenu, "Today's Summary", #selector(openSummary), "y")
        appMenu.addItem(.separator())
        addItem(to: appMenu, "Install Claude Code Hooks", #selector(installHooks), "")
        addItem(to: appMenu, "Remove Claude Code Hooks", #selector(removeHooks), "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Watch Tower", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Watch Tower", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        // Edit menu so ⌘C / ⌘V / ⌘A work in text fields.
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    private func addItem(to menu: NSMenu, _ title: String, _ action: Selector, _ key: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }
}
