import AppKit
import Observation
import SwiftUI
import WattCore

/// The menu bar item and its panel. SwiftUI's MenuBarExtra leaves a gap under the
/// menu bar and draws its own corners, so the panel is an NSPanel placed by hand.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let monitor = Monitor()
    private let updater = Updater()
    private let alerts = Alerts()
    private let curtailer = Curtailer()
    private var statusItem: NSStatusItem!
    private var panel: MenuPanel?
    private var devicesWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var clickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggle)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        updateLabel()
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.scheduleLabelUpdate() } }
        monitor.onLive = { [alerts, curtailer, monitor] live in
            alerts.check(live)
            curtailer.check(live, prices: monitor.prices, market: monitor.market)
        }
        // Asleep, WattBar can't follow the price: back to full power first.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [curtailer] _ in MainActor.assumeIsolated { _ = Task { await curtailer.restore(reason: "The Mac went to sleep.") } } }
        monitor.start()
        // `brew upgrade` unloads the logger; start it again if it recorded before.
        Task.detached { LoggerService.restoreIfRemoved() }
        updater.onOpen = { [weak self] in if self?.panel?.isVisible != true { self?.show() } }
        updater.start()
        // The first start, or nothing added yet: find the devices.
        if monitor.devices.isEmpty && monitor.configError == nil { showWelcome() }
    }

    /// An inverter WattBar turned down goes back to full power before it quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard curtailer.active else { return .terminateNow }
        Task {
            // A few seconds: each request gives up after 4. An inverter that doesn't
            // answer is put back at the next start.
            await curtailer.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Label

    private var layout: MenuBarLayout {
        UserDefaults.standard.string(forKey: MenuBarLayout.key).flatMap(MenuBarLayout.init) ?? .horizontal
    }

    private var labelUpdatePending = false

    /// Redraws the label soon, once for any number of changes. Never synchronously:
    /// drawing it while it's being drawn (a defaults change fires mid-render) aborts.
    private func scheduleLabelUpdate() {
        guard !labelUpdatePending else { return }
        labelUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.labelUpdatePending = false
                self?.updateLabel()
            }
        }
    }

    /// Redraws the label, and again whenever a value it reads changes.
    private func updateLabel() {
        let image = withObservationTracking {
            MenuLabel.image(for: monitor, layout: layout)
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleLabelUpdate() }
        }
        statusItem.button?.image = image
        statusItem.button?.setAccessibilityLabel(MenuLabel.accessibilityText(for: monitor))
    }

    // MARK: Panel

    @objc private func toggle() {
        if panel?.isVisible == true { close() } else { show() }
    }

    private func show() {
        guard let button = statusItem.button, let itemWindow = button.window else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel

        // Flush with the bottom of the menu bar, centred on the item, kept on screen.
        let item = itemWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (itemWindow.screen ?? NSScreen.main)?.frame ?? .zero
        panel.top = itemWindow.frame.minY
        let size = panel.contentViewController?.view.fittingSize ?? .zero
        let x = min(max(item.midX - size.width / 2, screen.minX + 6), screen.maxX - size.width - 6)
        panel.setFrame(NSRect(x: x, y: panel.top - size.height, width: size.width, height: size.height), display: true)

        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        button.highlight(true)
        // A click in another app closes the panel, like a menu.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func close() {
        panel?.orderOut(nil)
        statusItem.button?.highlight(false)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func makePanel() -> MenuPanel {
        let root = PopoverView(monitor: monitor, updater: updater, alerts: alerts, curtailer: curtailer)
            .clipShape(RoundedRectangle(cornerRadius: MenuPanel.cornerRadius, style: .continuous))
            .environment(\.openDevices, OpenDevicesAction { [weak self] scan in self?.showDevices(scan: scan) })
            .environment(\.openWelcome, OpenDevicesAction { [weak self] _ in self?.showWelcome() })
        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]   // the panel follows the content's height

        let panel = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: true)
        panel.contentViewController = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)   // the panel is always dark
        panel.onResignKey = { [weak self] in self?.close() }
        panel.onCancel = { [weak self] in self?.close() }
        return panel
    }

    // MARK: Welcome window

    private func showWelcome() {
        close()
        if welcomeWindow == nil {
            let view = WelcomeView(monitor: monitor, openDevices: { [weak self] in
                self?.showDevices(scan: false)
            }, done: { [weak self] in
                self?.welcomeWindow?.close()
                self?.welcomeWindow = nil   // a fresh start next time
                if self?.monitor.devices.isEmpty == false { self?.show() }
            })
            let host = NSHostingController(rootView: view)
            host.sizingOptions = [.preferredContentSize]   // follows the steps' height
            let window = NSWindow(contentViewController: host)
            window.title = "Welcome to WattBar"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            welcomeWindow = window
        }
        NSApp.activate()
        welcomeWindow?.makeKeyAndOrderFront(nil)
        welcomeWindow?.orderFrontRegardless()
    }

    // MARK: Devices window

    /// Devices get their own window: resizing the menu bar panel for them would
    /// detach it from the menu bar.
    private func showDevices(scan: Bool) {
        close()
        monitor.scanWhenDevicesOpen = scan
        if devicesWindow == nil {
            let host = NSHostingController(rootView: DevicesWindow(monitor: monitor) { [weak self] in
                self?.devicesWindow?.close()
            })
            host.sizingOptions = [.minSize]   // resizable in height, like before
            let window = NSWindow(contentViewController: host)
            window.title = "WattBar Devices"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 400, height: 520))
            window.center()
            devicesWindow = window
        }
        NSApp.activate()
        devicesWindow?.makeKeyAndOrderFront(nil)
        devicesWindow?.orderFrontRegardless()   // also if macOS declines to activate a menu bar app
    }
}

/// A borderless panel that can take keys (for Escape and focus) and stays anchored
/// to the menu bar when its content changes height.
final class MenuPanel: NSPanel {
    static let cornerRadius: CGFloat = 16

    /// The screen y of the panel's top edge.
    var top: CGFloat = 0
    var onResignKey: () -> Void = {}
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        if top > 0 { frame.origin.y = top - frame.height }   // grow and shrink downwards
        super.setFrame(frame, display: flag)
        invalidateShadow()
    }

    /// SwiftUI resizes the panel through here when the content changes height.
    override func setContentSize(_ size: NSSize) {
        setFrame(NSRect(origin: frame.origin, size: size), display: true)
    }

    /// Placed by hand, right under the menu bar: AppKit would push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func resignKey() {
        super.resignKey()
        onResignKey()
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }
}

/// Opens the Devices window; `openDevices(true)` starts a scan.
struct OpenDevicesAction {
    var action: @MainActor (Bool) -> Void = { _ in }
    @MainActor func callAsFunction(_ scan: Bool) { action(scan) }
}

extension EnvironmentValues {
    @Entry var openDevices = OpenDevicesAction()
    /// The first-start window: scan, add, start recording.
    @Entry var openWelcome = OpenDevicesAction()
}
