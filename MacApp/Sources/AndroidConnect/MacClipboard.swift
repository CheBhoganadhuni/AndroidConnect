import AppKit

/// Watches the Mac's clipboard and swaps text with the phone.
@MainActor final class MacClipboard {
    var onCopy: ((String) -> Void)?
    private var timer: Timer?
    private var count = NSPasteboard.general.changeCount
    private var last: String?
    /// Password managers mark what they copy with these, and it should stay on this Mac.
    private static let secret: Set<NSPasteboard.PasteboardType> = [.init("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType"), .init("com.agilebits.onepassword")]

    func start() {
        guard timer == nil else { return }
        count = NSPasteboard.general.changeCount
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func stop() { timer?.invalidate(); timer = nil }

    private func check() {
        let pb = NSPasteboard.general
        guard pb.changeCount != count else { return }
        count = pb.changeCount
        let types = pb.types ?? []
        // Files copied in Finder also carry their names as text, which isn't what anyone wants to send.
        guard Self.secret.isDisjoint(with: types), !types.contains(.fileURL),
              let text = pb.string(forType: .string), !text.isEmpty, text.count <= 200_000, text != last else { return }
        last = text
        onCopy?(text)
    }

    func set(_ text: String) {
        last = text
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(text, forType: .string)
        count = pb.changeCount
    }
}
