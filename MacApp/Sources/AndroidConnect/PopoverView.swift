import SwiftUI
import UniformTypeIdentifiers
import BridgeCore

struct PopoverView: View {
    struct Actions { let browse: () -> Void, settings: () -> Void, sendFiles: () -> Void }
    @ObservedObject var model: AppModel
    @ObservedObject var transfers: TransferCenter
    @ObservedObject var settings: Settings
    @ObservedObject var updates: UpdateChecker
    let actions: Actions
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let p = model.pairing { PairingCard(pairing: p, cancel: model.cancelPairing) }
                else if model.phase == .connected { connected }
                else { waiting }
            }
            .padding(16)
            Divider()
            footer
        }
        .frame(width: 340)
        .overlay {
            if dropping {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 34))
                    Text("Drop to send to your phone").font(.headline)
                }
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.regularMaterial)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard model.phase == .connected, !files.isEmpty else { return false }
            model.send(files); return true
        } isTargeted: { dropping = $0 && model.phase == .connected }
    }

    // MARK: Connected

    private var connected: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                PhoneArt(lit: true, wallpaper: model.wallpaper)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.phoneName).font(.title3.weight(.semibold)).lineLimit(1)
                    Label(model.route == .usb ? "Connected by cable" : "Connected", systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundStyle(.green)
                    if let b = model.battery { BatteryLabel(level: b.level, charging: b.charging) }
                }
                Spacer(minLength: 0)
            }
            if let v = model.volumes.first { StorageBar(volume: v) }
            HStack(spacing: 8) {
                ActionTile("Browse", "folder.fill", action: actions.browse)
                ActionTile("Send files", "paperplane.fill", action: actions.sendFiles)
                ActionTile("Clipboard", settings.syncClipboard ? "doc.on.clipboard.fill" : "doc.on.clipboard", on: settings.syncClipboard) {
                    model.setClipboardSync(!settings.syncClipboard)
                }
                .help(settings.syncClipboard ? "Text you copy is sent to your phone" : "Clipboard sync is off")
            }
            if !transfers.all.isEmpty { TransferList(transfers: transfers, limit: 4) }
            if !model.recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent on phone").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) { ForEach(model.recents) { RecentTile(file: $0, model: model) } }
                    }
                }
            }
            Text("Drop files here or on the menu bar icon to send them.").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Not connected

    private var waiting: some View {
        VStack(spacing: 14) {
            PhoneArt(lit: false, searching: model.phase != .paused && !blocked).padding(.top, 6)
            VStack(spacing: 4) {
                Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                Text(hint).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.notice {
                Label(notice, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if blocked {
                Button("Open Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            if model.phase == .paused {
                Button("Connect", action: model.resume).buttonStyle(.borderedProminent).controlSize(.large)
            }
            ForEach(model.strangers) { phone in
                HStack {
                    Image(systemName: "iphone").foregroundStyle(.secondary)
                    Text(phone.name).lineLimit(1)
                    Spacer()
                    Button("Connect") { model.pair(phone) }.buttonStyle(.borderedProminent)
                }
                .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if !transfers.active.isEmpty { TransferList(transfers: transfers, limit: 3) }
        }
        .frame(maxWidth: .infinity)
    }
    private var blocked: Bool { model.blocked && model.phase == .looking }
    private var title: String {
        if blocked { return "Local network is off" }
        switch model.phase {
        case .connecting(let name): return "Connecting to \(name)…"
        case .paused: return "Disconnected"
        default: return model.strangers.isEmpty ? "Looking for your phone" : "Phone found"
        }
    }
    private var hint: String {
        if blocked { return "macOS is stopping this app from reaching your phone. Turn on Android Connect under Local Network. If it's already on, turn it off and on again." }
        switch model.phase {
        case .paused: return "Your phone won't connect until you say so."
        case .connecting: return "Just a moment"
        default:
            return model.strangers.isEmpty
                ? "Open Android Connect on your phone. Use the same Wi-Fi, or join this Mac to the phone's hotspot. Both apps need version 2 or newer."
                : "Your phone will ask you to allow this Mac. You only do this once."
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            if let r = updates.available {
                Button { Task { await updates.install() } } label: { Label(updates.busy ? "Updating…" : "Update to \(r.version)", systemImage: "arrow.down.circle.fill") }
                    .disabled(updates.busy)
            } else {
                Link("By Pericardium", destination: URL(string: "https://myself.pericardium.in")!)
                    .font(.system(size: 11)).foregroundStyle(.secondary).help("See what else Pericardium makes")
            }
            Spacer()
            if model.phase == .connected { Button("Disconnect", action: model.disconnect) }
            Button(action: actions.settings) { Image(systemName: "gearshape") }.help("Settings").accessibilityLabel("Settings")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit").accessibilityLabel("Quit Android Connect")
        }
        .buttonStyle(.borderless).font(.system(size: 13))
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}

private struct PairingCard: View {
    let pairing: AppModel.Pairing, cancel: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            if let error = pairing.error {
                Image(systemName: "xmark.circle.fill").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("Not connected").font(.title3.weight(.semibold))
                Text(error).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("OK", action: cancel).controlSize(.large).keyboardShortcut(.defaultAction)
            } else {
                Text("Check your phone").font(.title3.weight(.semibold))
                Group {
                    if let c = pairing.code { Text(c.prefix(3) + " " + c.suffix(3)) } else { ProgressView().controlSize(.small) }
                }
                .font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit().frame(height: 48)
                Text("Tap Allow on \(pairing.name) if it shows the same number.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Cancel", action: cancel).controlSize(.large).keyboardShortcut(.cancelAction)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
    }
}

// MARK: Pieces

/// A little drawn phone: when connected it shows the phone's own wallpaper, or the logo. Rings while searching.
struct PhoneArt: View {
    var lit: Bool
    var searching = false
    var wallpaper: NSImage?
    private static let logo = Bundle.main.image(forResource: "MenuIcon")
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if searching {
                ForEach(0..<2) { i in
                    Circle().stroke(Color.accentColor.opacity(pulse ? 0 : 0.5), lineWidth: 1.5)
                        .frame(width: 60, height: 60).scaleEffect(pulse ? 1.7 : 0.7)
                        .animation(still ? nil : .easeOut(duration: 2.2).repeatForever(autoreverses: false).delay(Double(i) * 1.1), value: pulse)
                }
            }
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(white: 0.13))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(lit ? AnyShapeStyle(LinearGradient(colors: [.blue, .cyan], startPoint: .bottomLeading, endPoint: .topTrailing)) : AnyShapeStyle(Color(white: 0.3)))
                        .overlay {
                            if lit, let wallpaper { Image(nsImage: wallpaper).resizable().scaledToFill() }
                            else if lit, let logo = Self.logo { Image(nsImage: logo).renderingMode(.template).resizable().scaledToFit().foregroundStyle(.white).frame(width: 22, height: 22) }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .padding(2.5)
                }
                .overlay(alignment: .top) { Circle().fill(.black).frame(width: 5, height: 5).padding(.top, 6) }
                .frame(width: 38, height: 72)
        }
        .frame(width: searching ? 104 : 38, height: searching ? 90 : 72)
        .onAppear { pulse = true }
        .accessibilityHidden(true)
    }
}

struct BatteryLabel: View {
    let level: Int, charging: Bool
    var body: some View {
        Label("\(level)%", systemImage: charging ? "battery.100.bolt" : level > 85 ? "battery.100" : level > 60 ? "battery.75" : level > 35 ? "battery.50" : level > 12 ? "battery.25" : "battery.0")
            .font(.subheadline).foregroundStyle(level <= 15 && !charging ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).monospacedDigit()
            .accessibilityLabel("Battery \(level) percent\(charging ? ", charging" : "")")
    }
}

struct StorageBar: View {
    let volume: Volume
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: Double(max(0, volume.total - volume.free)), total: Double(max(1, volume.total))).accessibilityLabel("Storage used")
            Text("\(bytes(volume.free)) free of \(bytes(volume.total))").font(.caption).foregroundStyle(.secondary)
        }
    }
}
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

private struct ActionTile: View {
    let title: String, symbol: String, on: Bool, action: () -> Void
    @State private var hover = false
    init(_ title: String, _ symbol: String, on: Bool = false, action: @escaping () -> Void) { self.title = title; self.symbol = symbol; self.on = on; self.action = action }
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17)).frame(height: 20).foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(on ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(hover ? 1 : 0.5)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct RecentTile: View {
    let file: RemoteFile
    @ObservedObject var model: AppModel
    var body: some View {
        Button { model.open(file) } label: {
            Thumb(file: file, model: model).frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain).help(file.name).accessibilityLabel("Open \(file.name)")
        .dragOut(file, model)
        .contextMenu {
            Button("Open") { model.open(file) }
            Button("Save to Mac") { model.transfers.save([file]) }
        }
    }
}

/// A preview of the file if the phone has one, or an icon for its type.
struct Thumb: View {
    let file: RemoteFile
    @ObservedObject var model: AppModel
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary.opacity(file.isFolder ? 0 : 0.5))
            if let image = image ?? model.previews.cached(file) {
                Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }.clipped()
                if file.kind == .video { Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white).shadow(radius: 3) }
            } else {
                Image(systemName: file.kind.symbol).resizable().scaledToFit().padding(file.isFolder ? 10 : 0).frame(maxWidth: file.isFolder ? 76 : 24, maxHeight: file.isFolder ? 64 : 24)
                    .foregroundStyle(file.isFolder ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
        }
        .task(id: file) { image = nil; image = await model.previews.load(file, from: model.link) }
    }
}

extension View {
    /// Lets a file be dragged to Finder; it downloads when dropped.
    @ViewBuilder func dragOut(_ file: RemoteFile, _ model: AppModel) -> some View {
        if file.isFolder { self } else {
            onDrag {
                let p = NSItemProvider()
                p.suggestedName = file.name
                let type = UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
                p.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
                    Task { @MainActor in model.fetch(file) { done($0, false, $0 == nil ? BridgeError.disconnected : nil) } }
                    return nil
                }
                return p
            }
        }
    }
}

// MARK: Transfers

struct TransferList: View {
    @ObservedObject var transfers: TransferCenter
    let limit: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Transfers").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if transfers.all.contains(where: { !$0.isActive }) { Button("Clear", action: transfers.clearFinished).buttonStyle(.borderless).font(.caption) }
            }
            // Anything still moving comes first, so it can't be hidden by finished ones.
            let shown = transfers.active + transfers.all.filter { !$0.isActive }
            ForEach(shown.prefix(limit)) { TransferRow(transfer: $0, transfers: transfers) }
            if shown.count > limit { Text("and \(shown.count - limit) more").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct TransferRow: View {
    @ObservedObject var transfer: Transfer
    let transfers: TransferCenter
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(transfer.title).font(.callout).lineLimit(1).truncationMode(.middle)
                if transfer.state == .running || transfer.state == .waitingForPhone { ProgressView(value: transfer.fraction).controlSize(.small) }
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(2)
            }
            Spacer(minLength: 0)
            if transfer.isActive { button("xmark.circle.fill", "Cancel") { transfers.cancel(transfer) } }
            else if case .failed = transfer.state { button("arrow.clockwise.circle.fill", "Try again") { transfers.retry(transfer) } }
            else if transfer.state == .cancelled { button("arrow.clockwise.circle.fill", "Start again") { transfers.retry(transfer) } }
            else if !transfer.results.isEmpty { button("magnifyingglass.circle.fill", "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(transfer.results) } }
        }
    }
    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 16)) }.buttonStyle(.borderless).help(label).accessibilityLabel("\(label) \(transfer.title)")
    }
    private var symbol: String {
        switch transfer.state {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return transfer.direction == .toMac ? "arrow.down.circle" : "arrow.up.circle"
        }
    }
    private var tint: Color {
        switch transfer.state { case .done: return .green; case .failed: return .orange; case .cancelled: return .secondary; default: return .accentColor }
    }
    private var detail: String {
        switch transfer.state {
        case .queued: return "Waiting"
        case .waitingForPhone: return "Paused until your phone is back"
        case .cancelled: return "Cancelled"
        case .failed(let why): return why
        case .done: return (transfer.direction == .toMac ? "Saved, " : "Sent, ") + bytes(transfer.total)
        case .running:
            var s = "\(bytes(transfer.done)) of \(bytes(transfer.total))"
            if transfer.bytesPerSecond > 0 {
                s += ", \(bytes(Int64(transfer.bytesPerSecond)))/s"
                let left = Double(transfer.total - transfer.done) / transfer.bytesPerSecond
                if left > 3, let t = Self.time.string(from: left) { s += ", \(t) left" }
            }
            return s
        }
    }
    private static let time: DateComponentsFormatter = { let f = DateComponentsFormatter(); f.unitsStyle = .abbreviated; f.maximumUnitCount = 1; return f }()
}
