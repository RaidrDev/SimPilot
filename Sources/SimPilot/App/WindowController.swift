import AppKit
import ApplicationServices
import Observation
import SwiftUI

/// Owns the side window that follows the Simulator, and the UserDefaults editor.
@MainActor
@Observable
final class WindowController: NSObject, NSWindowDelegate {
    private static let followKey = "showSideWindow"

    /// Whether the side window appears next to the Simulator on its own.
    var followsSimulator = UserDefaults.standard.object(forKey: WindowController.followKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followsSimulator, forKey: Self.followKey)
            if !followsSimulator { openedByHand = false }
            update()
        }
    }

    /// Without it the side window can't tell several simulators apart.
    private(set) var canReadWindowTitles = AXIsProcessTrusted()

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var panel: SidePanel?
    @ObservationIgnored private var defaultsWindow: NSWindow?
    @ObservationIgnored private var timer: Timer?
    /// Opened from the menu: stays up even without a Simulator window.
    @ObservationIgnored private var openedByHand = false
    @ObservationIgnored private var simulatorWasFront = false

    init(model: AppModel) {
        self.model = model
    }

    func start() {
        // Reading window bounds needs no privacy permission, and there is no public
        // notification for another app's window moving.
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(
            self, selector: #selector(menuDidOpen), name: NSMenu.didBeginTrackingNotification, object: nil)
        refresh()
    }

    /// Shows the system prompt that leads to Privacy & Security → Accessibility.
    func installCommandLineTool() {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/simpilot")
        do {
            try CommandLineTool.install(tool, at: Self.commandLineLink)
            model.notice = Notice(text: String(localized: "Installed as \(Self.commandLineLink.path)."))
        } catch {
            model.notice = Notice(text: error.localizedDescription, isError: true)
        }
        openSideWindow()
    }

    /// The text to paste into a CLAUDE.md or AGENTS.md.
    func copyAgentInstructions() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(
            AgentCLI.guide + "\n\nIf `simpilot` is not on the PATH, it is at \(Self.commandLineLink.path).\n",
            forType: .string)
    }

    private static let commandLineLink = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/simpilot")

    func requestWindowTitleAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func openSideWindow() {
        openedByHand = true
        refresh()
        update()
        panel?.makeKeyAndOrderFront(nil)
    }

    func closeSideWindow() {
        if SimulatorWindow.current() != nil {
            followsSimulator = false
        } else {
            openedByHand = false
            update()
        }
    }

    func showDefaults() {
        if defaultsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered, defer: false)
            window.title = String(localized: "User Defaults Editor")
            window.contentView = NSHostingView(rootView: DefaultsView(model: model))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            defaultsWindow = window
        }
        NSApp.activate()
        defaultsWindow?.makeKeyAndOrderFront(nil)
        Task { await model.showDefaults() }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === defaultsWindow { model.hideDefaults() }
    }

    /// Only the menu bar item's menu: refreshing under a pop-up of the panel would disturb it.
    @objc private func menuDidOpen(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu,
              menu.items.contains(where: { $0.title == String(localized: "Open Side Window") })
        else { return }
        refresh()
    }

    private func refresh() {
        Task { await model.refresh() }
    }

    private func update() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let simulatorIsFront = front == SimulatorWindow.bundleIdentifier
        if simulatorIsFront, !simulatorWasFront { refresh() }
        simulatorWasFront = simulatorIsFront

        let trusted = AXIsProcessTrusted()
        if trusted != canReadWindowTitles { canReadWindowTitles = trusted }
        let window = SimulatorWindow.current()
        let frame = window?.frame
        if let title = window?.title { Task { await model.follow(windowTitle: title) } }
        // Once there is a window to follow, it decides: minimizing it takes the panel along.
        if frame != nil, followsSimulator { openedByHand = false }
        let ours = front == Bundle.main.bundleIdentifier || panel?.isKeyWindow == true
        let follows = followsSimulator && frame != nil && (simulatorIsFront || ours)
        // A pending confirmation asked for from the menu needs somewhere to appear.
        guard follows || openedByHand || model.confirmation != nil else {
            panel?.orderOut(nil)
            return
        }
        let panel = panel ?? makePanel()
        place(panel, beside: frame)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func place(_ panel: NSPanel, beside frame: CGRect?) {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        if let frame {
            let rect = SidePanelPlacement.appKitRect(
                fromWindowServer: frame, primaryScreenHeight: primary.frame.height)
            let screen = screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } ?? primary
            let origin = SidePanelPlacement.origin(
                panel: panel.frame.size, beside: rect, in: screen.visibleFrame)
            if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        } else if !panel.isVisible {
            let visible = primary.visibleFrame
            panel.setFrameTopLeftPoint(CGPoint(x: visible.maxX - panel.frame.width - 16, y: visible.maxY - 8))
        }
    }

    private func makePanel() -> SidePanel {
        let panel = SidePanel()
        // Kept before there is content: sizing it calls `update()`, which must find this one.
        self.panel = panel
        let root = SidePanelView(model: model, windows: self)
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak self, weak panel] size in
                guard let self, let panel, size.width > 0 else { return }
                // Grow downwards: the toolbar stays where it was.
                let top = panel.frame.maxY
                panel.setFrame(
                    NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height),
                    display: true)
                update()
            }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        return panel
    }
}

/// Borderless, floating, and able to take typing without taking focus from the Simulator's app.
final class SidePanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: SideStyle.width, height: 400),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }

    /// The app isn't active while its panel is typed in, so the Edit menu doesn't handle these.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        let actions: [String: Selector] = [
            "x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)),
            "v": #selector(NSText.paste(_:)), "a": #selector(NSResponder.selectAll(_:)),
            "z": Selector(("undo:")),
        ]
        guard let key = event.charactersIgnoringModifiers, let action = actions[key] else { return false }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}

enum SimulatorWindow {
    static let bundleIdentifier = "com.apple.iphonesimulator"

    struct Info {
        /// In window-server coordinates (origin top left).
        let frame: CGRect
        /// Nil without the Accessibility permission.
        let title: String?
    }

    /// The device window the user is on, unless it is minimized or there is none.
    static func current() -> Info? {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleIdentifier).first, !app.isHidden
        else { return nil }
        return AXIsProcessTrusted() ? focused(of: app.processIdentifier) : frontmost(of: app.processIdentifier)
    }

    private static func focused(of pid: pid_t) -> Info? {
        let app = AXUIElementCreateApplication(pid)
        // A stuck Simulator must not freeze this app's main thread.
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let value = attribute(kAXMainWindowAttribute, of: app),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return frontmost(of: pid) }
        let window = value as! AXUIElement
        guard attribute(kAXMinimizedAttribute, of: window) as? Bool != true else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = attribute(kAXPositionAttribute, of: window),
              let extent = attribute(kAXSizeAttribute, of: window),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(extent as! AXValue, .cgSize, &size)
        else { return frontmost(of: pid) }
        // A window on another Space is still "main"; it has to be on screen too.
        let frame = CGRect(origin: origin, size: size)
        guard onScreen(of: pid).contains(where: { abs($0.minX - frame.minX) < 2 && abs($0.minY - frame.minY) < 2 })
        else { return nil }
        return Info(frame: frame, title: attribute(kAXTitleAttribute, of: window) as? String)
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private static func frontmost(of pid: pid_t) -> Info? {
        onScreen(of: pid).first.map { Info(frame: $0, title: nil) }
    }

    /// Device-sized windows on screen, front to back.
    private static func onScreen(of pid: pid_t) -> [CGRect] {
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  // Skips tooltips and other small helpers.
                  rect.width > 150, rect.height > 150
            else { return nil }
            return rect
        }
    }
}
