import AppKit
import SwiftUI

/// A floating panel that never steals focus from the app you're in.
final class EdgePanel: NSPanel {
    /// Gets key presses first. Return true if handled. The Bool says whether a text field is being edited.
    var keyHandler: ((NSEvent, Bool) -> Bool)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var isEditingText: Bool { firstResponder is NSTextView }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let handler = keyHandler, handler(event, isEditingText) {
            return
        }
        super.sendEvent(event)
    }
}

/// Lets the first click on the panel act immediately, even though it isn't the key window.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Polls the pointer position and slides the panel in when it rests at the chosen screen edge.
/// Polling NSEvent.mouseLocation needs no special permission.
@MainActor
final class EdgePanelController: NSObject, NSWindowDelegate {
    private let panel: EdgePanel
    private let settings: AppSettings
    private let state: PanelState
    private var timer: Timer?
    private var dwellStart: Date?
    private var leaveStart: Date?
    private(set) var isShown = false

    private let panelWidth: CGFloat = 380
    private let cornerMargin: CGFloat = 60     // ignore corners so hot corners keep working

    init<Content: View>(settings: AppSettings, state: PanelState, rootView: Content) {
        self.settings = settings
        self.state = state
        self.panel = EdgePanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 600))
        super.init()
        let host = FirstMouseHostingView(rootView: rootView)
        host.sizingOptions = []
        panel.contentView = host
        panel.delegate = self
    }

    func setKeyHandler(_ handler: @escaping (NSEvent, Bool) -> Bool) {
        panel.keyHandler = handler
    }

    func endTextEditing() {
        panel.makeFirstResponder(nil)
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    // MARK: - Hover tracking

    /// True while something in the panel needs it to stay open.
    private var mustStayOpen: Bool {
        state.pinned || state.keyboardMode || state.purging || state.purgeInProgress
            || state.renamingID != nil || (panel.isKeyWindow && panel.isEditingText)
    }

    private func tick() {
        let point = NSEvent.mouseLocation
        let now = Date()

        if isShown {
            if mustStayOpen {
                leaveStart = nil
                return
            }
            if panel.frame.insetBy(dx: -30, dy: -30).contains(point) {
                leaveStart = nil
            } else if let left = leaveStart {
                if now.timeIntervalSince(left) > 0.35 { hide() }
            } else {
                leaveStart = now
            }
            return
        }

        // Don't pop out while the user is dragging something (e.g. a window to the edge).
        guard NSEvent.pressedMouseButtons == 0,
              let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }),
              isAtEdge(point, of: screen.frame) else {
            dwellStart = nil
            return
        }

        if let start = dwellStart {
            if now.timeIntervalSince(start) >= settings.popDelay {
                dwellStart = nil
                show(on: screen, pinned: false, keyboard: false)
            }
        } else {
            dwellStart = now
            if settings.popDelay <= 0 { show(on: screen, pinned: false, keyboard: false) }
        }
    }

    private func isAtEdge(_ p: NSPoint, of f: NSRect) -> Bool {
        switch settings.edge {
        case .left:
            return p.x <= f.minX + 1 && p.y > f.minY + cornerMargin && p.y < f.maxY - cornerMargin
        case .right:
            return p.x >= f.maxX - 2 && p.y > f.minY + cornerMargin && p.y < f.maxY - cornerMargin
        case .top:
            return p.y >= f.maxY - 2 && p.x > f.minX + cornerMargin && p.x < f.maxX - cornerMargin
        case .bottom:
            return p.y <= f.minY + 1 && p.x > f.minX + cornerMargin && p.x < f.maxX - cornerMargin
        }
    }

    // MARK: - Show / hide

    private var currentScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Opens the panel and keeps it open until closed (Dock click, menu bar icon, menu).
    func showPinned() {
        guard let screen = currentScreen else { return }
        if isShown { state.pinned = true } else { show(on: screen, pinned: true, keyboard: false) }
    }

    /// Opens the panel for keyboard use (global shortcut): arrows, Return, Esc.
    func showForKeyboard() {
        guard let screen = currentScreen else { return }
        if isShown {
            state.keyboardMode = true
            panel.makeKey()
        } else {
            show(on: screen, pinned: false, keyboard: true)
        }
    }

    func toggleForKeyboard() {
        if isShown && state.keyboardMode { hide() } else { showForKeyboard() }
    }

    func show(on screen: NSScreen, pinned: Bool, keyboard: Bool) {
        state.pinned = pinned
        state.keyboardMode = keyboard
        let edge = settings.edge
        let target = frame(on: screen, edge: edge)
        var start = target
        switch edge {
        case .left: start.origin.x -= 24
        case .right: start.origin.x += 24
        case .top: start.origin.y += 24
        case .bottom: start.origin.y -= 24
        }

        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        if keyboard { panel.makeKey() }
        isShown = true
        leaveStart = nil

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        state.resetTransient()
        panel.makeFirstResponder(nil)
        let panel = self.panel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if self?.isShown == false { panel.orderOut(nil) }
            }
        })
    }

    // Clicking outside a panel opened from the keyboard closes it.
    nonisolated func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isShown, self.state.keyboardMode, !self.state.purgeInProgress else { return }
                self.hide()
            }
        }
    }

    private func frame(on screen: NSScreen, edge: ScreenEdge) -> NSRect {
        let visible = screen.visibleFrame
        let gap: CGFloat = 8
        let height = min(680, visible.height - 2 * gap)
        switch edge {
        case .left:
            return NSRect(x: visible.minX + gap, y: visible.midY - height / 2, width: panelWidth, height: height)
        case .right:
            return NSRect(x: visible.maxX - panelWidth - gap, y: visible.midY - height / 2, width: panelWidth, height: height)
        case .top:
            return NSRect(x: visible.midX - panelWidth / 2, y: visible.maxY - height - gap, width: panelWidth, height: height)
        case .bottom:
            return NSRect(x: visible.midX - panelWidth / 2, y: visible.minY + gap, width: panelWidth, height: height)
        }
    }
}
