import AppKit
import SwiftUI

/// The menu bar icon is a tiny target. So when a file is dragged near it, a large drop area opens underneath.
@MainActor final class DropArea {
    private static let size = NSSize(width: 300, height: 130)
    /// How close to the icon a dragged file has to come, to either side and down from the top of the screen.
    private static let reach = NSSize(width: 340, height: 170)

    private let icon: () -> NSWindow?, ready: () -> Bool, send: ([URL]) -> Void
    private let look = Look()
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var before = NSPasteboard(name: .drag).changeCount
    private var watch: Timer?

    init(icon: @escaping () -> NSWindow?, ready: @escaping () -> Bool, send: @escaping ([URL]) -> Void) {
        self.icon = icon; self.ready = ready; self.send = send
        // The drag pasteboard keeps the last drag's files, so only a change since the button went down is a real one.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                MainActor.assumeIsolated { self?.before = NSPasteboard(name: .drag).changeCount }
            },
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
                MainActor.assumeIsolated { self?.dragged() }
            },
        ].compactMap { $0 }
    }

    private func dragged() {
        guard panel == nil, isNear, ready() else { return }
        let board = NSPasteboard(name: .drag)
        guard board.changeCount != before, board.types?.contains(.fileURL) == true else { return }
        open()
    }

    private var isNear: Bool {
        guard let icon = icon(), let screen = icon.screen else { return false }
        let m = NSEvent.mouseLocation
        return screen.frame.insetBy(dx: -1, dy: -1).contains(m) && abs(m.x - icon.frame.midX) < Self.reach.width && m.y > screen.frame.maxY - Self.reach.height
    }

    func open() {
        guard panel == nil, let icon = icon(), let area = icon.screen?.visibleFrame else { return }
        look.over = false
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: DropAreaView(look: look))
        host.frame = NSRect(origin: .zero, size: Self.size)
        let target = FileDropView(frame: host.frame)
        target.onHover = { [weak self] in self?.look.over = $0 }
        target.onDrop = { [weak self] in self?.send($0); self?.close() }
        host.addSubview(target)
        p.contentView = host; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.setFrameOrigin(NSPoint(x: min(max(icon.frame.midX - Self.size.width / 2, area.minX + 8), area.maxX - Self.size.width - 8), y: icon.frame.minY - Self.size.height - 6))
        p.alphaValue = 0; p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        panel = p
        // Goes away when the file is let go anywhere, or carried off somewhere else.
        var gone = 0
        watch = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A drop lands just after the button comes up, so give it a moment.
                gone = NSEvent.pressedMouseButtons & 1 == 0 || !self.isNear ? gone + 1 : 0
                if gone > 2 { self.close() }
            }
        }
    }

    func close() {
        watch?.invalidate(); watch = nil
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.15; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }

    final class Look: ObservableObject { @Published var over = false }
}

private struct DropAreaView: View {
    @ObservedObject var look: DropArea.Look
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 8) {
            Image(systemName: look.over ? "arrow.down.circle.fill" : "arrow.down.circle").font(.system(size: 34))
            Text(look.over ? "Let go to send" : "Drop here to send to your phone").font(.headline)
        }
        .foregroundStyle(look.over ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(look.over ? Color.accentColor.opacity(0.18) : .clear, in: shape)
        .background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(look.over ? Color.accentColor : .primary.opacity(0.25), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
    }
}

/// Takes files dropped on it.
class FileDropView: NSView {
    var onDrop: (([URL]) -> Void)?, onHover: ((Bool) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { nil }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { onHover?(true); return .copy }
    override func draggingExited(_ s: NSDraggingInfo?) { onHover?(false) }
    override func draggingEnded(_ s: NSDraggingInfo) { onHover?(false) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls); return true
    }
}
