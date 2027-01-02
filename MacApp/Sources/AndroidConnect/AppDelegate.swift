import AppKit
import SwiftUI
import Combine

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private var model: AppModel!
    private let updates = UpdateChecker()
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var browser: NSWindow?, settings: NSWindow?
    private let banner = BannerPanel()
    private var dropArea: DropArea!
    private var watching = Set<AnyCancellable>()
    #if DEBUG
    private var driver: DebugDriver?
    #endif

    func applicationDidFinishLaunching(_ n: Notification) {
        // Two copies would fight over the phone, so hand over to the one already running.
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0 != .current }) {
            other.activate(); NSApp.terminate(nil); return
        }
        model = AppModel()
        NSApp.mainMenu = Self.menu()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let target = StatusDropView(frame: item.button!.bounds)
        target.autoresizingMask = [.width, .height]
        target.onClick = { [weak self] in self?.togglePopover() }
        target.onDrop = { [weak self] urls in
            guard let self, self.model.link != nil else { self?.showPopover(); return }
            self.model.send(urls); self.showPopover()
        }
        target.onHover = { [weak self] in self?.item.button?.highlight($0) }
        item.button!.addSubview(target)
        dropArea = DropArea(icon: { [weak self] in self?.item.button?.window },
                            ready: { [weak self] in self?.model.phase == .connected && self?.popover.isShown == false },
                            send: { [weak self] urls in self?.model.send(urls); self?.showPopover() })
        item.button!.target = self; item.button!.action = #selector(togglePopover)
        item.button!.setAccessibilityLabel("Android Connect")

        popover.behavior = .transient
        let host = NSHostingController(rootView: PopoverView(model: model, transfers: model.transfers, settings: model.settings, updates: updates, actions: .init(
            browse: { [weak self] in self?.showBrowser() },
            settings: { [weak self] in self?.showSettings() },
            sendFiles: { [weak self] in self?.chooseFiles() })))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        model.objectWillChange.merge(with: model.transfers.objectWillChange)
            .throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] in self?.drawIcon() }.store(in: &watching)
        drawIcon()
        model.onBanner = { [weak self] in self?.show($0) }

        #if DEBUG
        driver = DebugDriver(model: model, updates: updates) { [unowned self] what in
            switch what {
            case "browser": if browser?.isVisible != true { showBrowser() }; return browser?.contentView?.superview
            case "settings": if settings?.isVisible != true { showSettings() }; return settings?.contentView?.superview
            case "drop": dropArea.open(); return NSApp.windows.last { $0.level == .statusBar && $0.frame.width == 300 }?.contentView
            default: showPopover(); return popover.contentViewController?.view
            }
        }
        #endif

        Task {
            while true {
                if model.settings.checkForUpdates { await updates.check(quietly: true) }
                try? await Task.sleep(nanoseconds: 24 * 3600 * 1_000_000_000)
            }
        }
        // First run: there's nothing on screen otherwise, so show where the app lives.
        if model.paired.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.showPopover() } }
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showPopover(); return false }
    func applicationWillTerminate(_ n: Notification) { model?.link?.close() }

    // MARK: Menu bar

    private func drawIcon() {
        item.button?.image = Self.icon(connected: model.phase == .connected, busy: model.transfers.all.contains { $0.state == .running })
        item.button?.toolTip = model.phase == .connected ? "Connected to \(model.phoneName)" : "Android Connect: not connected"
    }
    private static let mark = Bundle.main.image(forResource: "MenuIcon")
    /// The logo, faded until a phone is linked. While files are moving it's a phone with an arrow.
    private static func icon(connected: Bool, busy: Bool) -> NSImage {
        if let mark, !busy {
            let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
                mark.draw(in: r, from: .zero, operation: .sourceOver, fraction: connected ? 1 : 0.45); return true
            }
            image.isTemplate = true
            return image
        }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let body = NSBezierPath(roundedRect: NSRect(x: 4.75, y: 1.75, width: 8.5, height: 14.5), xRadius: 2.2, yRadius: 2.2)
            body.lineWidth = 1.5
            connected ? body.fill() : body.stroke()
            body.stroke()
            if connected { NSGraphicsContext.current?.compositingOperation = .destinationOut }
            if busy {
                let arrow = NSBezierPath()
                arrow.move(to: .init(x: 9, y: 12.5)); arrow.line(to: .init(x: 9, y: 5.5))
                arrow.move(to: .init(x: 6.6, y: 8)); arrow.line(to: .init(x: 9, y: 5.5)); arrow.line(to: .init(x: 11.4, y: 8))
                arrow.lineWidth = 1.5; arrow.lineCapStyle = .round; arrow.stroke()
            } else {
                NSBezierPath(ovalIn: NSRect(x: 8.1, y: 13, width: 1.8, height: 1.8)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func togglePopover() { popover.isShown ? popover.performClose(nil) : showPopover() }
    private func showPopover() {
        guard let button = item.button, !popover.isShown else { return }
        if model.phase == .looking { model.resume() }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
        unfocus(popover.contentViewController?.view.window)
        model.refreshWallpaper()
    }
    /// macOS outlines the first control when a window opens, as if it were chosen. Tab still brings the outline back.
    private func unfocus(_ w: NSWindow?) { DispatchQueue.main.async { w?.makeFirstResponder(nil) } }

    private func show(_ b: AppModel.Banner) {
        guard !popover.isShown, let window = item.button?.window else { return }
        switch b {
        case .connected(let name): banner.show("Connected", name, symbol: "checkmark.circle.fill", tint: .green, under: window)
        case .disconnected(let name): banner.show("Disconnected", name, symbol: "wifi.slash", tint: .secondary, under: window)
        case .copied: banner.show("Copied from your phone", "Paste it anywhere", symbol: "doc.on.clipboard.fill", tint: .accentColor, under: window)
        }
    }

    // MARK: Windows

    private func chooseFiles() {
        popover.performClose(nil)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = true
        panel.prompt = "Send"; panel.message = "Choose files or folders to send to your phone"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { model.send(panel.urls) }
    }

    private func showBrowser() {
        popover.performClose(nil)
        if browser == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Android Connect"
            w.toolbarStyle = .unified
            w.contentViewController = NSHostingController(rootView: BrowserView(model: model, transfers: model.transfers))
            w.setContentSize(NSSize(width: 980, height: 640)); w.contentMinSize = NSSize(width: 700, height: 420)
            w.center(); w.setFrameAutosaveName("Browser")
            browser = w
        }
        present(browser!)
    }
    private func showSettings() {
        popover.performClose(nil)
        if settings == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model, settings: model.settings, updates: updates)))
            w.title = "Settings"; w.styleMask = [.titled, .closable]
            w.center()
            settings = w
        }
        present(settings!)
        unfocus(settings)
    }
    private func present(_ w: NSWindow) {
        w.isReleasedWhenClosed = false; w.delegate = self
        // Only sit in the Dock while there's a window to go back to.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ n: Notification) {
        let closing = n.object as? NSWindow
        if ![browser, settings].contains(where: { $0 !== closing && $0?.isVisible == true }) { NSApp.setActivationPolicy(.accessory) }
    }

    /// Without these, copy, paste and Command-W do nothing in the app's windows.
    private static func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let holder = NSMenuItem(), m = NSMenu(title: title)
            items.forEach { m.addItem(withTitle: $0.0, action: $0.1, keyEquivalent: $0.2) }
            holder.submenu = m; bar.addItem(holder)
        }
        add("Android Connect", [("Hide Android Connect", #selector(NSApplication.hide(_:)), "h"), ("Quit Android Connect", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return bar
    }
}

/// Sits over the menu bar icon so files can be dropped straight onto it.
private final class StatusDropView: FileDropView {
    var onClick: (() -> Void)?
    override func mouseDown(with e: NSEvent) { onClick?() }
}

/// A small message that drops down from the menu bar icon and leaves by itself.
@MainActor private final class BannerPanel {
    private var panel: NSPanel?
    private var hide: Task<Void, Never>?

    func show(_ title: String, _ detail: String, symbol: String, tint: Color, under anchor: NSWindow) {
        hide?.cancel(); panel?.orderOut(nil)
        let host = NSHostingView(rootView: HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.1))))
        let size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .statusBar; p.ignoresMouseEvents = true; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let area = anchor.screen?.visibleFrame ?? .zero
        p.setFrameOrigin(NSPoint(x: min(max(anchor.frame.midX - size.width / 2, area.minX + 8), area.maxX - size.width - 8), y: anchor.frame.minY - size.height - 6))
        p.alphaValue = 0; p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p.animator().alphaValue = 1 }
        panel = p
        hide = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            await NSAnimationContext.runAnimationGroup { $0.duration = 0.3; p.animator().alphaValue = 0 }
            p.orderOut(nil)
        }
    }
}
