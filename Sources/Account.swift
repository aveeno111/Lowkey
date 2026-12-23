import AppKit
import SwiftUI

// MARK: sidebar

struct Sidebar: View {
    @ObservedObject var model: AppModel
    @State private var filter: Filter = .all

    private enum Filter: String, CaseIterable { case all = "All", playlists = "Playlists", albums = "Albums" }

    private var pinned: [Collection] {
        model.pinned.filter { filter == .all || ($0.kind == .playlist) == (filter == .playlists) }
    }
    private var library: [Collection] {
        let away = Set(model.pins).union(model.folders.flatMap(\.items))
        return everything.filter { !away.contains($0.uri) }
    }
    private var everything: [Collection] {
        switch filter {
        case .all: return model.playlists + model.albums
        case .playlists: return model.playlists
        case .albums: return model.albums
        }
    }
    private var folders: [PlaylistFolder] { filter == .albums ? [] : model.folders }
    private var emptyText: String {
        switch filter {
        case .all: return "Playlists and albums from your Spotify library will show up here."
        case .playlists: return "Playlists you make or follow will show up here."
        case .albums: return "Albums you save will show up here."
        }
    }

    static let width: CGFloat = 218, folded: CGFloat = 60
    var body: some View { if model.sidebarFolded { rail } else { full } }

    /// Folded: the same places as icons, with names shown on hover.
    private var rail: some View {
        VStack(spacing: 0) {
            LowMark().frame(width: 24, height: 24).frame(height: 48)
            IconButton(symbol: "chevron.right", label: "Expand sidebar", size: 12, box: 30) { model.sidebarFolded = false }.padding(.bottom, 6)
            VStack(spacing: 2) {
                ForEach(Self.places, id: \.title) { p in
                    let on = model.screen == p.screen
                    HoverRow(selected: on, height: 36, label: p.title) { model.open(p.screen) } content: {
                        Image(systemName: p.symbol).symbolVariant(on ? .fill : .none).font(.system(size: 15, weight: .semibold)).foregroundStyle(on ? Ink.accent : Ink.dim)
                    }
                    .help(p.title)
                }
                RailHost(model: model, host: model.host).padding(.top, 6)
            }
            .padding(.horizontal, 8)
            Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 14).padding(.vertical, 10)
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(folders) { f in
                        HoverRow(selected: false, height: 40, label: "\(f.name), folder") { if !f.open { model.toggle(f) }; model.sidebarFolded = false } content: {
                            Image(systemName: "folder.fill").font(.system(size: 15)).foregroundStyle(Ink.dim)
                        }
                        .help(f.name)
                    }
                    ForEach(pinned + library, id: \.uri) { c in
                        HoverRow(selected: model.isShowing(c), height: 44, label: c.title) { model.open(.collection(c)) } content: {
                            Artwork(url: c.artworkURL, seed: c.title, side: 36, radius: Radius.small)
                        }
                        .help(c.title)
                        .contextMenu { Button("Play") { model.play(c) }; Button("Shuffle") { model.play(c, shuffled: true) }; Divider(); Button(model.isPinned(c) ? "Unpin" : "Pin to top") { model.togglePin(c) }; FolderMenu(model: model, item: c) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .frame(maxHeight: .infinity)
            Rectangle().fill(Ink.line).frame(height: 1)
            HoverRow(selected: inSettings, height: 40, label: "Settings") { model.open(.settings) } content: {
                Avatar(name: model.userName.isEmpty ? "Account" : model.userName, picture: model.userPicture, side: 28)
            }
            .help("Settings").padding(8)
        }
    }
    private static let places: [(title: String, symbol: String, screen: Screen)] = [("Home", "house", .home), ("Search", "magnifyingglass", .search), ("Liked Songs", "heart", .liked), ("Playlists", "music.note.list", .playlists), ("Charts", "chart.bar", .charts), ("Radio", "radio", .radio)]
    private var inSettings: Bool { model.screen == .settings || model.screen == .local }

    private var full: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LowMark().frame(width: 20, height: 20)
                Text("Lowkey").font(.system(size: 15, weight: .bold))
                Spacer(minLength: 0)
                IconButton(symbol: "chevron.left", label: "Collapse sidebar", size: 12, box: 28) { model.sidebarFolded = true }
            }
            .padding(.leading, 18).padding(.trailing, 10).frame(height: 48)

            VStack(spacing: 2) {
                ForEach(Self.places, id: \.title) { nav($0.title, $0.symbol, $0.screen) }
            }
            .padding(.horizontal, 8)
            HostRow(model: model, host: model.host).padding(.horizontal, 8).padding(.top, 8)

            Rectangle().fill(Ink.line).frame(height: 1).padding(.horizontal, 18).padding(.vertical, 10)

            HStack(spacing: 0) {
                Text("Your library").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                IconButton(symbol: "folder.badge.plus", label: "New folder", size: 13, box: 26) { model.editingFolder = PlaylistFolder() }
            }
            .padding(.leading, 18).padding(.trailing, 11)
            HStack(spacing: 4) { ForEach(Filter.allCases, id: \.self, content: filterButton) }
                .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 2) {
                    if !pinned.isEmpty {
                        group("Pinned")
                        ForEach(pinned, id: \.uri) { LibraryRow(model: model, item: $0) }
                        if !library.isEmpty || !folders.isEmpty { group("Everything else").padding(.top, 8) }
                    }
                    if everything.isEmpty {
                        Text(emptyText).font(.note).foregroundStyle(Ink.dim)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }
                    ForEach(folders) { f in
                        FolderRow(model: model, folder: f)
                        if f.open { ForEach(model.contents(of: f), id: \.uri) { LibraryRow(model: model, item: $0).padding(.leading, 14) } }
                    }
                    ForEach(library, id: \.uri) { LibraryRow(model: model, item: $0) }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            // Dropped on the list itself, a playlist comes out of its folder.
            .dropDestination(for: String.self) { uris, _ in uris.forEach { model.move($0, to: nil) }; return true }
            .frame(maxHeight: .infinity)

            Rectangle().fill(Ink.line).frame(height: 1)
            account.padding(8)
        }
    }

    private func group(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.dim)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 22).accessibilityAddTraits(.isHeader)
    }

    private func nav(_ title: String, _ symbol: String, _ screen: Screen) -> some View {
        let on = model.screen == screen
        return HoverRow(selected: on, height: 30, label: title) { model.open(screen) } content: {
            HStack(spacing: 10) {
                Image(systemName: symbol).symbolVariant(on ? .fill : .none).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(on ? Ink.accent : Ink.dim).frame(width: 20)
                Text(title).font(.item).foregroundStyle(on ? Ink.text : Ink.dim)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
        }
    }

    private func filterButton(_ f: Filter) -> some View {
        let on = filter == f
        return Button { filter = f } label: {
            Text(f.rawValue).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(on ? Ink.text : Ink.dim)
                .padding(.horizontal, 9).frame(height: 24)
                .background(on ? Ink.raised : .clear, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel("Show \(f.rawValue.lowercased())").accessibilityAddTraits(on ? .isSelected : [])
    }

    private var account: some View {
        let name = model.userName.isEmpty ? "Account" : model.userName
        return HoverRow(selected: inSettings, height: 38, label: "\(name), settings") { model.open(.settings) } content: {
            HStack(spacing: 10) {
                Avatar(name: name, picture: model.userPicture, side: 28)
                Text(name).font(.item).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "gearshape").font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.dim)
            }
            .padding(.horizontal, 8)
        }
        .help("Settings")
    }
}

/// Starts the DJ from any page. While it is on: click for a different set, or the cross to stop.
private struct HostRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var host: Host
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var still
    private var ready: Bool { !(model.picks?.mixes.isEmpty ?? true) }
    var body: some View {
        let detail = !host.active ? nil : hover && !host.speaking ? "Click for a different set" : host.setTitle.isEmpty ? "Finding new music" : host.speaking ? "Up next" : host.setTitle
        Button { host.active ? model.changeSet() : model.startHost() } label: {
            HStack(spacing: 10) {
                SoundBars(moving: host.active && !still && (host.speaking || model.now?.paused == false), color: Ink.accent).frame(width: 18, height: 16).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text("DJ").font(.item).foregroundStyle(Ink.text)
                    if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(Ink.dim) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if host.active { Color.clear.frame(width: 22, height: 1) }     // room for the cross
            }
            .padding(.horizontal, 8).frame(height: host.active ? 46 : 36)
            .background(Ink.accent.opacity(host.active ? 0.2 : hover ? 0.16 : 0.1), in: RoundedRectangle(cornerRadius: Radius.art)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(host.active ? host.speaking : !ready).opacity(host.active || ready ? 1 : 0.5)
        .help(host.active ? "" : "Start the DJ").accessibilityLabel(host.active ? "DJ is on, \(detail ?? ""). Get a different set" : "Start the DJ")
        .overlay(alignment: .trailing) {
            if host.active { IconButton(symbol: "xmark", label: "Stop the DJ", size: 11, box: 26) { model.stopHost() }.padding(.trailing, 6) }
        }
        .onHover { hover = $0 }
    }
}

/// The host in the folded sidebar: click to start, click again to stop.
private struct RailHost: View {
    @ObservedObject var model: AppModel
    @ObservedObject var host: Host
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let ready = host.active || !(model.picks?.mixes.isEmpty ?? true), title = host.active ? "Stop the DJ" : "Start the DJ"
        Button { host.active ? model.stopHost() : model.startHost() } label: {
            SoundBars(moving: host.active && !still && (host.speaking || model.now?.paused == false), color: Ink.accent).frame(width: 18, height: 16)
                .frame(maxWidth: .infinity).frame(height: 40)
                .background(Ink.accent.opacity(host.active ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: Radius.art)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.5).help(title).accessibilityLabel(title)
    }
}

private struct LibraryRow: View {
    @ObservedObject var model: AppModel
    let item: Collection
    @State private var hover = false
    var body: some View {
        let playing = model.playingCollection?.uri == item.uri, pinned = model.isPinned(item)
        let kind = item.kind.label
        HoverRow(selected: model.isShowing(item), height: 46,
                 label: "\(item.title), \(kind), \(item.subtitle)\(pinned ? ", pinned" : "")\(playing ? ", playing from here" : "")", drag: item.kind == .playlist ? item : nil) { model.open(.collection(item)) } content: {
            HStack(spacing: 10) {
                Artwork(url: item.artworkURL, seed: item.title, side: 34, radius: Radius.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.item).foregroundStyle(playing ? Ink.accent : Ink.text)
                    Text(item.subtitle.isEmpty ? kind : item.subtitle).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if playing { Image(systemName: "speaker.wave.2.fill").font(.system(size: 11)).foregroundStyle(Ink.accent) }
                if hover || pinned { Color.clear.frame(width: 22, height: 1) }     // room for the pin
            }
            .padding(.horizontal, 6)
        }
        .help(item.subtitle.isEmpty ? item.title : "\(item.title)\n\(item.subtitle)")
        .overlay(alignment: .trailing) {
            if hover || pinned {
                IconButton(symbol: pinned ? "pin.fill" : "pin", label: pinned ? "Unpin \(item.title)" : "Pin \(item.title) to top", size: 11, box: 26, on: pinned) { model.togglePin(item) }.padding(.trailing, 4)
            }
        }
        .onHover { hover = $0 }
        .contextMenu {
            Button("Play") { model.play(item) }
            Button("Shuffle") { model.play(item, shuffled: true) }
            Divider()
            Button(pinned ? "Unpin" : "Pin to top") { model.togglePin(item) }
            if pinned {
                Button("Move up") { model.movePin(item, by: -1) }.disabled(model.pinned.first == item)
                Button("Move down") { model.movePin(item, by: 1) }.disabled(model.pinned.last == item)
            }
            FolderMenu(model: model, item: item)
        }
        .accessibilityAction(named: pinned ? "Unpin" : "Pin to top") { model.togglePin(item) }
        .accessibilityAction(named: "Play") { model.play(item) }
        .accessibilityAction(named: "Shuffle") { model.play(item, shuffled: true) }
    }
}

/// Click to open or close. Playlists can be dropped on it.
private struct FolderRow: View {
    @ObservedObject var model: AppModel
    let folder: PlaylistFolder
    @State private var over = false
    @State private var deleting = false
    var body: some View {
        let inside = model.contents(of: folder), n = inside.count
        let playing = !folder.open && inside.contains { $0.uri == model.playingCollection?.uri }
        HoverRow(selected: false, height: 42, label: "\(folder.name), folder, \(n) \(n == 1 ? "playlist" : "playlists"), \(folder.open ? "open" : "closed")") { model.toggle(folder) } content: {
            HStack(spacing: 10) {
                Image(systemName: folder.open ? "folder" : "folder.fill").font(.system(size: 15)).foregroundStyle(playing ? Ink.accent : Ink.dim)
                    .frame(width: 34, height: 34).background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.small))
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name).font(.item).foregroundStyle(playing ? Ink.accent : Ink.text)
                    Text("\(n) \(n == 1 ? "playlist" : "playlists")").font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.dim).rotationEffect(.degrees(folder.open ? 90 : 0)).padding(.trailing, 6)
            }
            .padding(.horizontal, 6)
        }
        .help(folder.name)
        .overlay { RoundedRectangle(cornerRadius: Radius.art).strokeBorder(Ink.accent, lineWidth: over ? 2 : 0).allowsHitTesting(false) }
        .dropDestination(for: String.self) { uris, _ in uris.forEach { model.move($0, to: folder) }; return true } isTargeted: { over = $0 }
        .contextMenu {
            Button("Rename or choose playlists") { model.editingFolder = folder }
            Button("Move up") { model.shift(folder, by: -1) }.disabled(model.folders.first?.id == folder.id)
            Button("Move down") { model.shift(folder, by: 1) }.disabled(model.folders.last?.id == folder.id)
            Divider()
            Button("Delete folder") { deleting = true }
        }
        .confirmationDialog("Delete \(folder.name)?", isPresented: $deleting) {
            Button("Delete folder", role: .destructive) { model.delete(folder) }
        } message: { Text("Its playlists stay in your library.") }
    }
}

private struct HoverRow<Content: View>: View {
    let selected: Bool, height: CGFloat, label: String
    var drag: Collection? = nil
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hover = false
    var body: some View {
        Group {
            // A button keeps the mouse to itself, so rows that can be dragged use a tap instead.
            if let drag {
                row.onTapGesture(perform: action)
                    .draggable(drag.uri) { Text(drag.title).font(.item).foregroundStyle(Ink.text).padding(.horizontal, 12).frame(height: 30).background(Ink.raised, in: Capsule()) }
                    .focusable(interactions: .activate).onKeyPress(.return) { action(); return .handled }
                    .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityAction { action() }
            } else { Button(action: action) { row }.buttonStyle(.plain) }
        }
        .onHover { hover = $0 }
        .accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var row: some View {
        content.frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(selected ? Ink.raised : hover ? Ink.raised.opacity(0.5) : .clear, in: RoundedRectangle(cornerRadius: Radius.art))
            .contentShape(Rectangle())
    }
}

/// The Spotify profile picture, or the first letter of the name when there isn't one.
private struct Avatar: View {
    let name: String, picture: URL?, side: CGFloat
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 2).resizable().scaledToFill().frame(width: side, height: side).clipShape(Circle()) } else { initial }
        }
        .accessibilityHidden(true)
        .task(id: picture) {
            guard let picture else { image = nil; return }
            let loaded = await ArtStore.load(picture, Int(side * 2))
            if !Task.isCancelled { image = loaded }
        }
    }
    private var initial: some View {
        Text(String(name.prefix(1)).uppercased()).font(.system(size: side * 0.46, weight: .bold)).foregroundStyle(.white)
            .frame(width: side, height: side).background(Cover.hue(name, 0.45, 0.38), in: Circle()).accessibilityHidden(true)
    }
}

/// Lowkey's mark, the same as the app icon: a sun with three waves across it.
struct LowMark: View {
    var body: some View {
        Canvas { g, s in
            let u = s.width / 20
            g.fill(Path(ellipseIn: CGRect(x: 0.5 * u, y: 0.5 * u, width: 19 * u, height: 19 * u)), with: .color(Ink.brand))
            for w in Self.waves { g.stroke(Path(Self.wave(w, u)), with: .color(.black), style: StrokeStyle(lineWidth: 1.7 * u, lineCap: .round)) }
        }
        .accessibilityHidden(true)
    }

    /// Lowkey's logo on a 20-point grid: a sun with three waves. Half width, height on the grid, swell.
    static let waves: [(half: CGFloat, y: CGFloat, swell: CGFloat)] = [(6.1, 6.6, 2.2), (4.9, 10.3, 1.8), (3.6, 13.8, 1.4)]
    static func wave(_ w: (half: CGFloat, y: CGFloat, swell: CGFloat), _ u: CGFloat) -> CGPath {
        let p = CGMutablePath(), h = w.half, y = w.y
        p.move(to: CGPoint(x: (10 - h) * u, y: y * u))
        p.addQuadCurve(to: CGPoint(x: 10 * u, y: y * u), control: CGPoint(x: (10 - h / 2) * u, y: (y - w.swell) * u))
        p.addQuadCurve(to: CGPoint(x: (10 + h) * u, y: y * u), control: CGPoint(x: (10 + h / 2) * u, y: (y + w.swell) * u))
        return p
    }
    /// Just the logo's waves in one colour, which macOS tints to match the other menu bar icons.
    static let menuIcon: NSImage = {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.setStrokeColor(NSColor.black.cgColor); c.setLineCap(.round); c.setLineWidth(1.8)
            for (h, y, s) in [(7.1, 4.75, 2.3), (5.7, 9.25, 2.0), (4.1, 13.5, 1.7)] as [(CGFloat, CGFloat, CGFloat)] {
                c.move(to: CGPoint(x: 9 - h, y: y))
                c.addCurve(to: CGPoint(x: 9, y: y), control1: CGPoint(x: 9 - h * 0.66, y: y - s), control2: CGPoint(x: 9 - h * 0.34, y: y - s))
                c.addCurve(to: CGPoint(x: 9 + h, y: y), control1: CGPoint(x: 9 + h * 0.34, y: y + s), control2: CGPoint(x: 9 + h * 0.66, y: y + s))
                c.strokePath()
            }
            return true
        }
        i.isTemplate = true; i.accessibilityDescription = "Lowkey"
        return i
    }()
}

// MARK: shared pieces

private struct Field: View {
    let label: String, prompt: String
    @Binding var text: String
    var submit: () -> Void = {}
    @FocusState private var focused: Bool
    var body: some View {
        TextField(label, text: $text, prompt: Text(prompt).foregroundColor(Ink.dim))
            .textFieldStyle(.plain).labelsHidden().font(.system(size: 13, design: .monospaced)).focused($focused)
            .autocorrectionDisabled().onSubmit(submit)
            .padding(.horizontal, 12).frame(height: 34)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.art))
            .overlay(RoundedRectangle(cornerRadius: Radius.art).strokeBorder(focused ? Ink.accent : Ink.line))
            .accessibilityLabel(label)
    }
}

private struct CopyRow: View {
    let value: String
    @State private var copies = 0
    @State private var copied = false
    var body: some View {
        HStack(spacing: 8) {
            Text(value).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled).lineLimit(1)
            Spacer(minLength: 0)
            Button {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(value, forType: .string); copies += 1
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(copied ? Ink.accent : Ink.text)
                    .frame(width: 78, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(copied ? "Copied" : "Copy redirect URI")
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(height: 34)
        .background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.art))
        .task(id: copies) {
            guard copied, (try? await Task.sleep(nanoseconds: 2_000_000_000)) != nil else { return }
            copied = false
        }
    }
}

private struct Step<Content: View>: View {
    let number: Int, title: String
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.system(size: 12, weight: .bold)).foregroundStyle(Ink.text).frame(width: 24, height: 24)
                .background(Ink.raised, in: Circle()).accessibilityLabel("Step \(number)")
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.item).foregroundStyle(Ink.text)
                content.font(.note).foregroundStyle(Ink.dim)
            }
            .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private func webLink(_ address: String) -> some View {
    Link(destination: URL(string: "https://" + address)!) {
        HStack(spacing: 4) { Text(address).underline(); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold)) }
            .foregroundStyle(Ink.accent).contentShape(Rectangle())
    }
    .help("Open in your browser").accessibilityLabel("Open \(address) in your browser")
}

// MARK: sign in

struct SignInPage: View {
    @ObservedObject var model: AppModel
    @State private var clientID = Prefs.spotifyClientID

    private var ready: Bool { !model.busy && !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func submit() { if ready { model.signIn(clientID: clientID) } }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                welcome.frame(width: max(300, geo.size.width * 0.4)).frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card)).padding(8)
                ScrollView {
                    setup.frame(maxWidth: 440).padding(24)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
            }
        }
    }

    private var welcome: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Cover.hue("Lowkey dusk", 0.35, 0.26), Ink.card], startPoint: .top, endPoint: .bottom)
            Horizon()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { LowMark().frame(width: 22, height: 22); Text("Lowkey").font(.section) }
                Text("Your music,\nkept light.").font(.hero).fixedSize(horizontal: false, vertical: true)
                Text("A small player that stays out of the way of your game.").font(.system(size: 13.5)).foregroundStyle(Ink.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
        }
        .foregroundStyle(Ink.text).environment(\.colorScheme, .dark)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Connect your account").font(.page).accessibilityAddTraits(.isHeader)
                Text("A one-time setup. You need Spotify Premium.").font(.system(size: 13.5)).foregroundStyle(Ink.dim)
            }
            Step(number: 1, title: "Create an app on Spotify's developer site") {
                webLink("developer.spotify.com/dashboard")
                Text("Any name and description will do.")
            }
            Step(number: 2, title: "Add this redirect URI to the app") {
                CopyRow(value: SpotifyAuth.redirectURI).foregroundStyle(Ink.text)
                Text("Also tick Web API and Web Playback SDK, then save.")
            }
            Step(number: 3, title: "Paste the app's Client ID") {
                Field(label: "Spotify Client ID", prompt: "Client ID", text: $clientID, submit: submit)
                    .foregroundStyle(Ink.text).disabled(model.busy)
            }
            VStack(alignment: .leading, spacing: 10) {
                if let e = model.error {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Ink.accent).accessibilityHidden(true)
                        Text(e).font(.note).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                Button(action: submit) {
                    Text(model.busy ? "Waiting for Spotify" : "Sign in with Spotify").frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButton(primary: ready)).disabled(!ready)
                Text(model.busy ? "Finish signing in on the Spotify page that opened. Close that page to cancel."
                                : "You enter your password only on Spotify's own page. Lowkey never sees it.")
                    .font(.note).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 36)
        }
    }
}

/// Covers rising and setting along a low arc, with ripples beneath.
private struct Horizon: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, y = h * 0.40
            Canvas { g, _ in
                for i in 0..<4 {
                    let r = w * (0.30 + 0.17 * CGFloat(i))
                    g.stroke(Path { $0.addArc(center: CGPoint(x: w / 2, y: y), radius: r, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false) },
                             with: .color(.white.opacity(0.16 - 0.035 * Double(i))), lineWidth: 1.5)
                }
                g.fill(Path { p in
                    p.addArc(center: CGPoint(x: w / 2, y: y), radius: w * 0.17, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                    p.closeSubpath()
                }, with: .color(Ink.accent))
                for i in 0..<4 {
                    let half = w * (0.36 - 0.085 * CGFloat(i))
                    g.fill(Path(roundedRect: CGRect(x: w / 2 - half, y: y + 14 + CGFloat(i) * 13, width: half * 2, height: 4), cornerRadius: 2),
                           with: .color(Ink.accent.opacity(0.7 - 0.17 * Double(i))))
                }
            }
            tile("Afterglow", 0.17, 158, 0.40, w, y)
            tile("Orchid", 0.21, 118, 0.47, w, y)
            tile("Tide", 0.19, 62, 0.47, w, y)
            tile("Quiet Lantern", 0.15, 20, 0.40, w, y)
        }
        .accessibilityHidden(true)
    }
    private func tile(_ seed: String, _ size: CGFloat, _ degrees: Double, _ reach: CGFloat, _ w: CGFloat, _ y: CGFloat) -> some View {
        let a = degrees * .pi / 180
        return Cover(seed: seed).frame(width: w * size, height: w * size).clipShape(RoundedRectangle(cornerRadius: Radius.art))
            .rotationEffect(.degrees((90 - degrees) * 0.18))
            .position(x: w / 2 + cos(a) * w * reach * 0.86, y: y - sin(a) * w * reach)
    }
}

// MARK: settings

struct SettingsPage: View {
    @ObservedObject var model: AppModel
    @State private var discordID = Prefs.discordClientID
    @State private var saved = Prefs.discordClientID

    private var trimmed: String { discordID.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { trimmed.allSatisfy { ("0"..."9").contains($0) } }
    private var canSave: Bool { valid && trimmed != saved }
    private func save() {
        guard canSave else { return }
        model.setDiscordClientID(trimmed); saved = trimmed; discordID = trimmed
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings").font(.page).accessibilityAddTraits(.isHeader)
                panel("Appearance") {
                    HStack(spacing: 10) { look("Dark", "moon.fill", false); look("Light", "sun.max.fill", true) }
                }
                panel("Audio") { AudioSettings(audio: model.audio) }
                panel("On this Mac") { LocalSettings(model: model, library: model.local) }
                discord
                panel("DJ voice") { HostVoiceRow(model: model, eleven: model.eleven) }
                panel("While gaming") {
                    Text("Close the window to free up its memory. Music and Discord activity keep running.")
                    Text("Use the menu bar icon or your keyboard's media keys to control playback. Choose Open Lowkey from the menu bar icon to bring the window back.")
                }
                account
            }
            .frame(maxWidth: 640, alignment: .leading).padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func look(_ name: String, _ symbol: String, _ light: Bool) -> some View {
        let on = model.light == light
        return Button { model.light = light } label: { Label(name, systemImage: symbol).frame(minWidth: 84) }
            .buttonStyle(PillButton(primary: on)).accessibilityAddTraits(on ? .isSelected : [])
    }
    private var discord: some View {
        panel("Discord activity") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                statusMark
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.discordStatus).font(.item).foregroundStyle(Ink.text)
                    Text(statusHint)
                }
            }
            .accessibilityElement(children: .combine)
            Rectangle().fill(Ink.line).frame(height: 1)
            Step(number: 1, title: "Create an app on Discord's developer site") {
                webLink("discord.com/developers/applications")
                Text("The name you give it is the name shown on your activity card.")
            }
            Step(number: 2, title: "Paste its Application ID") {
                HStack(spacing: 8) {
                    Field(label: "Discord Application ID", prompt: "Application ID", text: $discordID, submit: save).foregroundStyle(Ink.text)
                    Button(trimmed.isEmpty && !saved.isEmpty ? "Turn off" : !trimmed.isEmpty && trimmed == saved ? "Saved" : "Save", action: save)
                        .buttonStyle(PillButton(primary: canSave)).disabled(!canSave)
                }
                if !valid { Text("An Application ID contains only numbers.").foregroundStyle(Ink.accent) }
            }
            Step(number: 3, title: "Keep the Discord desktop app open") {
                Text("Activity sharing also needs to be on in Discord's own settings.")
            }
        }
    }

    @ViewBuilder private var statusMark: some View {
        switch model.discordStatus {
        case "Connected": Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(Ink.accent)
        case "Off": Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(Ink.dim)
        case "Waiting for Discord": Image(systemName: "circle").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.accent)
        default: Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11)).foregroundStyle(Ink.accent)
        }
    }
    private var statusHint: String {
        switch model.discordStatus {
        case "Connected": return "Friends can see what you play while a song is on."
        case "Off": return "Add an Application ID to show what you play."
        case "Waiting for Discord": return "Open the Discord desktop app, then play a song."
        default: return "Copy the Application ID from Discord again, then save the new one."
        }
    }

    private var account: some View {
        let name = model.userName.isEmpty ? "Spotify account" : model.userName
        return panel("Account") {
            HStack(spacing: 12) {
                Avatar(name: name, picture: model.userPicture, side: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.item).foregroundStyle(Ink.text).lineLimit(1).help(name)
                    Text("Signed in with Spotify")
                }
                Spacer(minLength: 12)
                Button("Sign out") { model.signOut() }.buttonStyle(PillButton())
            }
        }
    }

    private func panel<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.section).foregroundStyle(Ink.text).accessibilityAddTraits(.isHeader)
            content().fixedSize(horizontal: false, vertical: true)
        }
        .font(.note).foregroundStyle(Ink.dim)
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}
