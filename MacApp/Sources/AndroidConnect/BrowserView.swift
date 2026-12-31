import SwiftUI
import BridgeCore

enum Place: Hashable {
    case recent, type(String), folder(String)
    var title: String {
        switch self {
        case .recent: return "Recents"
        case .type(let t): return t == "apks" ? "App files" : t == "images" ? "Photos" : t.prefix(1).uppercased() + t.dropFirst()
        case .folder(let p): return (p as NSString).lastPathComponent
        }
    }
}

@MainActor final class BrowserModel: ObservableObject {
    enum Sort: String, CaseIterable { case name = "Name", date = "Date", size = "Size" }
    @Published private(set) var place: Place = .recent
    @Published private(set) var items: [RemoteFile] = []
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    @Published private(set) var back: [Place] = []
    @Published private(set) var shortcuts: [(name: String, symbol: String, path: String)] = []
    @Published var selection = Set<String>()
    @Published var sort: Sort? { didSet { items = sorted(items) } }
    @Published var search = "" { didSet { if search != oldValue { load(after: 0.3) } } }
    let app: AppModel
    private var task: Task<Void, Never>?
    init(_ app: AppModel) { self.app = app }

    var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    var folder: String? { if !isSearching, case .folder(let p) = place { return p }; return nil }
    var chosen: [RemoteFile] { items.filter { selection.contains($0.id) } }

    func go(_ p: Place) {
        if p != place { back.append(place) }
        show(p)
    }
    func goBack() { if let p = back.popLast() { show(p) } }
    private func show(_ p: Place) { place = p; items = []; selection = []; if isSearching { search = "" } else { load() } }

    func load(after delay: Double = 0) {
        task?.cancel()
        guard let link = app.link else { items = []; loading = false; return }
        let place = place, query = search.trimmingCharacters(in: .whitespaces)
        loading = true; problem = nil
        task = Task {
            do {
                if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
                let found: [RemoteFile]
                if !query.isEmpty { found = try await link.search(query) } else {
                    switch place {
                    case .recent: found = try await link.recent(200)
                    case .type(let t): found = try await link.files(ofType: t)
                    case .folder(let p): found = try await link.list(p)
                    }
                }
                try Task.checkCancellation()
                items = sorted(found); selection.formIntersection(found.map(\.id))
            } catch {
                guard !Task.isCancelled else { return }
                items = []; problem = error.localizedDescription
            }
            loading = false
        }
    }

    private func sorted(_ f: [RemoteFile]) -> [RemoteFile] {
        // Folders read best by name; everything else by what's newest.
        let by = sort ?? (folder == nil ? .date : .name)
        return f.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch by {
            case .date where a.modified != b.modified: return a.modified > b.modified
            case .size where a.size != b.size: return a.size > b.size
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    func open(_ f: RemoteFile) { f.isFolder ? go(.folder(f.path)) : app.open(f) }

    /// Only offers folders this phone really has.
    func findShortcuts() async {
        guard let link = app.link, let root = app.volumes.first?.path else { shortcuts = []; return }
        let wanted = [("Downloads", "arrow.down.circle", "/Download"), ("Camera", "camera", "/DCIM/Camera"), ("Screenshots", "camera.viewfinder", "/Pictures/Screenshots"),
                      ("Screenshots", "camera.viewfinder", "/DCIM/Screenshots"), ("WhatsApp", "message", "/Android/media/com.whatsapp/WhatsApp/Media"), ("From this Mac", "laptopcomputer", "/AndroidConnect")]
        var found: [(name: String, symbol: String, path: String)] = [], seen: [String: Set<String>] = [:]
        for (name, symbol, tail) in wanted {
            let path = root + tail, parent = (path as NSString).deletingLastPathComponent
            if seen[parent] == nil { seen[parent] = Set(((try? await link.list(parent)) ?? []).filter(\.isFolder).map(\.path)) }
            guard seen[parent]!.contains(path) else { continue }
            // Some phones keep screenshots in two places.
            let taken = found.contains { $0.name == name }
            found.append((taken ? "\(name) (\((parent as NSString).lastPathComponent))" : name, symbol, path))
        }
        if app.link === link { shortcuts = found }
    }
}

struct BrowserView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var transfers: TransferCenter
    @StateObject private var browser: BrowserModel
    @AppStorage("browserGrid") private var grid = true
    @State private var dropping = false
    @State private var naming = false
    @State private var folderName = ""
    @State private var showTransfers = false

    init(model: AppModel, transfers: TransferCenter) {
        self.model = model; self.transfers = transfers
        _browser = StateObject(wrappedValue: BrowserModel(model))
    }

    var body: some View {
        NavigationSplitView { sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 210) } detail: {
            detail.navigationTitle(browser.isSearching ? "Search" : title(browser.place)).toolbar { tools }
        }
        .searchable(text: $browser.search, prompt: "Search your phone")
        .onChange(of: model.link?.phone.id) { _ in reload() }
        .onChange(of: model.volumes) { _ in Task { await browser.findShortcuts() } }
        .onReceive(transfers.objectWillChange.debounce(for: 0.8, scheduler: RunLoop.main)) { _ in
            // Something just arrived on the phone; show it if we're looking at that folder.
            if browser.folder != nil, transfers.all.first(where: { $0.direction == .toPhone })?.state == .done, !browser.loading { browser.load() }
        }
        .onAppear { reload() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .init("debugGo"))) { n in
            let a = n.object as! String
            browser.go(a.hasPrefix("/") ? .folder(a) : a == "recent" ? .recent : .type(a))
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("debugSearch"))) { browser.search = $0.object as! String }
        #endif
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $folderName)
            Button("Create", action: createFolder)
            Button("Cancel", role: .cancel) {}
        }
    }
    private func reload() { browser.load(); Task { await browser.findShortcuts() } }
    private func title(_ p: Place) -> String {
        if case .folder(let path) = p, let v = model.volumes.first(where: { $0.path == path }) { return v.name }
        return p.title
    }

    private var sidebar: some View {
        List(selection: .init(get: { browser.isSearching ? nil : browser.place }, set: { if let p = $0 { browser.go(p) } })) {
            Label("Recents", systemImage: "clock").tag(Place.recent)
            Section("Library") {
                ForEach([("images", "photo.on.rectangle"), ("videos", "film"), ("audio", "music.note"), ("documents", "doc.text"), ("archives", "doc.zipper"), ("apks", "app.badge")], id: \.0) {
                    Label(Place.type($0.0).title, systemImage: $0.1).tag(Place.type($0.0))
                }
            }
            if !browser.shortcuts.isEmpty {
                Section("Folders") { ForEach(browser.shortcuts, id: \.path) { Label($0.name, systemImage: $0.symbol).tag(Place.folder($0.path)) } }
            }
            if !model.volumes.isEmpty {
                Section("Storage") {
                    ForEach(model.volumes) { v in
                        VStack(alignment: .leading, spacing: 6) { Label(v.name, systemImage: "internaldrive"); StorageBar(volume: v) }.padding(.vertical, 3).tag(Place.folder(v.path))
                    }
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if model.phase != .connected {
            Message(symbol: "wifi.slash", title: "Phone not connected", text: "Your files will show up here as soon as it's back.")
        } else {
            VStack(spacing: 0) {
                if let f = browser.folder { Crumbs(path: f, volumes: model.volumes) { browser.go(.folder($0)) }; Divider() }
                Group {
                    if let p = browser.problem { Message(symbol: "exclamationmark.triangle", title: "Couldn't open this", text: p, action: ("Try Again", { browser.load() })) }
                    else if browser.items.isEmpty {
                        if browser.loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                        else { Message(symbol: browser.isSearching ? "magnifyingglass" : "folder", title: browser.isSearching ? "Nothing found" : "Nothing here", text: browser.folder == nil ? "" : "Drop files here to put them on your phone.") }
                    }
                    else if grid { GridFiles(browser: browser, model: model, menu: menu) }
                    else { table }
                }
                Divider()
                HStack {
                    Text(browser.selection.isEmpty ? "\(browser.items.count) items" : "\(browser.selection.count) selected, \(bytes(browser.chosen.reduce(0) { $0 + $1.size }))")
                    if browser.loading && !browser.items.isEmpty { ProgressView().controlSize(.small) }
                    Spacer()
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 26)
            }
            .overlay { if dropping { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3).background(Color.accentColor.opacity(0.08)).padding(4).allowsHitTesting(false) } }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                transfers.send(files, to: browser.folder ?? model.inbox); showTransfers = true
                return true
            } isTargeted: { dropping = $0 }
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: browser.goBack) { Label("Back", systemImage: "chevron.left") }.disabled(browser.back.isEmpty).keyboardShortcut("[")
        }
        ToolbarItemGroup {
            Picker("View", selection: $grid) {
                Label("Grid", systemImage: "square.grid.2x2").tag(true)
                Label("List", systemImage: "list.bullet").tag(false)
            }.pickerStyle(.segmented)
            Menu {
                Picker("Sort by", selection: $browser.sort) {
                    Text("Automatic").tag(BrowserModel.Sort?.none)
                    ForEach(BrowserModel.Sort.allCases, id: \.self) { Text($0.rawValue).tag(BrowserModel.Sort?.some($0)) }
                }.pickerStyle(.inline)
            } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
            Button { folderName = ""; naming = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }.help("New folder").disabled(browser.folder == nil)
            Button { browser.load() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.help("Refresh").keyboardShortcut("r")
            Button { showTransfers = true } label: { Label("Transfers", systemImage: transfers.active.isEmpty ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill") }
                .help("Transfers")
                .popover(isPresented: $showTransfers, arrowEdge: .bottom) {
                    ScrollView {
                        if transfers.all.isEmpty { Text("Nothing has been transferred yet").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 20) }
                        else { TransferList(transfers: transfers, limit: 60) }
                    }.padding(14).frame(width: 330).frame(maxHeight: 400)
                }
            Button { save(browser.chosen) } label: { Label("Save to Mac", systemImage: "square.and.arrow.down") }.help("Save to Mac").disabled(browser.selection.isEmpty).keyboardShortcut("s")
        }
    }

    private var table: some View {
        Table(browser.items, selection: $browser.selection) {
            TableColumn("Name") { f in
                Label { Text(f.name).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: f.kind.symbol).foregroundStyle(f.isFolder ? Color.accentColor : .secondary) }.dragOut(f, model)
            }.width(min: 220, ideal: 420)
            TableColumn("Modified") { Text($0.modified, format: .dateTime.day().month().year().hour().minute()).foregroundStyle(.secondary) }.width(ideal: 160)
            TableColumn("Size") { Text($0.isFolder ? "" : $0.sizeText).foregroundStyle(.secondary).monospacedDigit() }.width(ideal: 80)
        }
        .contextMenu(forSelectionType: String.self) { ids in menu(browser.items.filter { ids.contains($0.id) }) } primaryAction: { ids in
            if let f = browser.items.first(where: { ids.contains($0.id) }) { browser.open(f) }
        }
    }

    @ViewBuilder private func menu(_ files: [RemoteFile]) -> some View {
        if files.count == 1 { Button("Open") { browser.open(files[0]) } }
        if !files.isEmpty {
            Button("Save to Mac") { save(files) }
            Button("Save to…") {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = "Save Here"
                if p.runModal() == .OK, let url = p.url { transfers.save(files, to: url); showTransfers = true }
            }
        }
    }
    private func save(_ files: [RemoteFile]) { transfers.save(files); showTransfers = true }
    private func createFolder() {
        let name = folderName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let dir = browser.folder, let link = model.link else { return }
        Task {
            do { _ = try await link.createFolder(name, in: dir); browser.load() }
            catch { NSAlert(error: error).runModal() }
        }
    }
}

private struct GridFiles<Menu: View>: View {
    @ObservedObject var browser: BrowserModel
    @ObservedObject var model: AppModel
    let menu: ([RemoteFile]) -> Menu
    @State private var anchor: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 150), spacing: 10)], spacing: 10) {
                ForEach(browser.items) { f in
                    let picked = browser.selection.contains(f.id)
                    VStack(spacing: 6) {
                        Thumb(file: f, model: model).frame(height: 96).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text(f.name).font(.caption).lineLimit(2, reservesSpace: true).truncationMode(.middle).multilineTextAlignment(.center)
                    }
                    .padding(6)
                    .background(picked ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .contentShape(Rectangle())
                    .dragOut(f, model)
                    .gesture(TapGesture(count: 2).onEnded { browser.open(f) })
                    .simultaneousGesture(TapGesture().onEnded { pick(f) })
                    .contextMenu { menu(picked ? browser.chosen : [f]) }
                    .accessibilityElement(children: .ignore).accessibilityLabel(f.name).accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { browser.open(f) }
                }
            }.padding(12)
        }
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { browser.selection = [] })
    }
    private func pick(_ f: RemoteFile) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.command) { browser.selection.formSymmetricDifference([f.id]); anchor = f.id }
        else if keys.contains(.shift), let a = browser.items.firstIndex(where: { $0.id == anchor }), let b = browser.items.firstIndex(of: f) {
            browser.selection = Set(browser.items[min(a, b)...max(a, b)].map(\.id))
        } else { browser.selection = [f.id]; anchor = f.id }
    }
}

private struct Crumbs: View {
    let path: String, volumes: [Volume], go: (String) -> Void
    var body: some View {
        let root = volumes.first { path == $0.path || path.hasPrefix($0.path + "/") }
        let base = root?.path ?? ""
        let parts = path.dropFirst(base.count).split(separator: "/").map(String.init)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if let root { Button(root.name) { go(root.path) } }
                ForEach(parts.indices, id: \.self) { i in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Button(parts[i]) { go(base + "/" + parts[0...i].joined(separator: "/")) }
                }
            }.buttonStyle(.borderless).padding(.horizontal, 12)
        }.frame(height: 30)
    }
}

private struct Message: View {
    let symbol: String, title: String, text: String
    var action: (String, () -> Void)?
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.tertiary)
            Text(title).font(.title3.weight(.medium))
            if !text.isEmpty { Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if let action { Button(action.0, action: action.1).padding(.top, 4) }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
