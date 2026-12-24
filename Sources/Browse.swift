import SwiftUI

private let margin: CGFloat = 24

// MARK: home
struct HomePage: View {
    @ObservedObject var model: AppModel
    @State private var width: CGFloat = 600

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let hello = 5..<12 ~= h ? "Good morning" : 12..<18 ~= h ? "Good afternoon" : "Good evening"
        return model.userName.isEmpty ? hello : "\(hello), \(model.userName)"
    }
    private var quick: [Collection] {
        var seen = Set<String>()
        return Array((model.pinned + model.recents + model.playlists).filter { seen.insert($0.uri).inserted }.prefix(width < 320 ? 3 : 5))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 18) {
                    Text(greeting).font(.page).lineLimit(1).truncationMode(.tail).help(greeting).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: width >= 500 ? 3 : width >= 320 ? 2 : 1), spacing: 10) {
                        QuickTile(model: model, item: nil)
                        ForEach(quick) { QuickTile(model: model, item: $0) }
                    }
                    .readWidth($width)
                }
                .padding(.horizontal, margin)
                if let p = model.picks {
                    if !p.mixes.isEmpty { Shelf(model: model, title: "Made from your listening", items: p.mixes.map(\.cover)) }
                    if !model.recents.isEmpty { Shelf(model: model, title: "Recently played", items: model.recents) }
                    if !p.topSongs.isEmpty { songs(p.topSongs) }
                    if !p.latest.isEmpty { Shelf(model: model, title: "Latest from artists you play", items: p.latest) }
                } else {
                    if model.picksState == .loading { Text("Putting together picks from your listening").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, margin) }
                    if model.picksState == .failed {
                        HStack(spacing: 12) {
                            Text("Your picks didn't load.").font(.item).foregroundStyle(Ink.dim)
                            Button("Try again") { model.loadPicks(fresh: true) }.buttonStyle(PillButton())
                        }
                        .padding(.horizontal, margin)
                    }
                    if !model.recents.isEmpty { Shelf(model: model, title: "Recently played", items: model.recents) }
                }
                if !model.playlists.isEmpty { Shelf(model: model, title: "Your playlists", items: model.playlists) { model.open(.playlists) } }
                if let p = model.picks, !p.explore.isEmpty { Shelf(model: model, title: "More to explore", items: p.explore) }
                if !model.albums.isEmpty { Shelf(model: model, title: "Your albums", items: model.albums) { model.open(.albums) } }
                if model.playlists.isEmpty && model.albums.isEmpty { EmptyLibrary(model: model, what: "playlists or albums") }
            }
            .padding(.vertical, margin)
        }
    }
}

private extension HomePage {
    func songs(_ list: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your top songs right now").font(.section).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: width >= 560 ? 2 : 1), spacing: 2) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                    TrackRow(model: model, track: t, index: i + 1, showAlbum: false) { model.play(t, from: list) }
                }
            }
        }
        .padding(.horizontal, margin)
    }
}

/// Small wide tile. `item: nil` is Liked Songs.
private struct QuickTile: View {
    @ObservedObject var model: AppModel
    let item: Collection?
    @State private var hover = false
    @FocusState private var focused: Bool
    @FocusState private var playFocused: Bool

    private func open() { model.open(item.map { .collection($0) } ?? .liked) }
    var body: some View {
        let title = item?.title ?? "Liked Songs", playing = item != nil && model.now != nil && item == model.playingCollection
        Button(action: open) {
            HStack(spacing: 10) {
                if let item { Artwork(url: item.artworkURL, seed: item.title, side: 42, radius: Radius.small) } else {
                    Image(systemName: "heart.fill").font(.system(size: 17)).foregroundStyle(Ink.onAccent).frame(width: 42, height: 42).background(Ink.accent, in: RoundedRectangle(cornerRadius: Radius.small))
                }
                Text(title).font(.item).foregroundStyle(playing ? Ink.accent : Ink.text).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.leading, 7).padding(.trailing, 8).frame(height: 56).background(hover ? Ink.raised : Ink.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.art)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focused($focused).onKeyPress(.return) { open(); return .handled }
        .help(title).accessibilityLabel(playing ? "\(title), now playing" : title)
        .collectionActions(model, item)
        .overlay(alignment: .leading) {
            if let item, hover || focused || playFocused {
                PlayDot(size: 32, title: title) { model.play(item) }.focused($playFocused).padding(.leading, 12)
            }
        }
        .onHover { hover = $0 }
    }
}

// MARK: shelf
private struct Shelf: View {
    @ObservedObject var model: AppModel
    let title: String, items: [Collection]
    var showAll: (() -> Void)?
    @State private var width: CGFloat = 600
    @State private var first: String?
    @Environment(\.accessibilityReduceMotion) private var still
    private let side: CGFloat = 156, gap: CGFloat = 16

    var body: some View {
        let fits = max(1, Int((width - 2 * margin + gap) / (side + gap))), last = max(0, items.count - fits)
        let at = min(last, items.firstIndex { $0.uri == first } ?? 0)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text(title).font(.section).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if last > 0 {
                    IconButton(symbol: "chevron.left", label: "Scroll \(title) back", size: 12, box: 28) { go(max(0, at - fits)) }.disabled(at == 0)
                    IconButton(symbol: "chevron.right", label: "Scroll \(title) forward", size: 12, box: 28) { go(min(last, at + fits)) }.disabled(at == last)
                }
                if let showAll { TextLink(text: "Show all", spoken: "Show all, \(title)", action: showAll) }
            }
            .frame(height: 28).padding(.horizontal, margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: gap) {
                    ForEach(items, id: \.uri) { CoverCard(model: model, item: $0).frame(width: side) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, margin, for: .scrollContent).scrollPosition(id: $first, anchor: .leading)
        }
        .readWidth($width)
    }
    private func go(_ i: Int) { withAnimation(still ? nil : .easeOut(duration: 0.25)) { first = items[i].uri } }
}

private struct TextLink: View {
    let text: String, spoken: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(hover ? Ink.text : Ink.dim)
                .padding(.leading, 8).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onKeyPress(.return) { action(); return .handled }.onHover { hover = $0 }.accessibilityLabel(spoken)
    }
}

// MARK: cover card
/// Fills the width offered. The play button is a sibling above the card's button, so a click reaches only one of them.
private struct CoverCard: View {
    @ObservedObject var model: AppModel
    let item: Collection
    @State private var hover = false
    @FocusState private var focused: Bool
    @FocusState private var playFocused: Bool

    private func open() { model.open(.collection(item)) }
    var body: some View {
        let playing = model.now != nil && model.playingCollection?.uri == item.uri, active = hover || focused || playFocused
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                Artwork(url: item.artworkURL, seed: item.title, px: 400)
                    .overlay { RoundedRectangle(cornerRadius: Radius.art).strokeBorder(playing ? Ink.accent : Ink.text.opacity(active ? 0.45 : 0), lineWidth: playing ? 2 : 1) }
                    .padding(.bottom, 6)
                HStack(spacing: 5) {
                    if playing { Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)) }
                    Text(item.title).font(.item).lineLimit(1)
                }
                .foregroundStyle(playing ? Ink.accent : Ink.text)
                Text(item.subtitle.isEmpty ? " " : item.subtitle).font(.note).foregroundStyle(Ink.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focused($focused).onKeyPress(.return) { open(); return .handled }
        .help(item.subtitle.isEmpty ? item.title : "\(item.title)\n\(item.subtitle)")
        .accessibilityLabel([item.title, item.kind.label.lowercased(), item.subtitle, playing ? "now playing" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .collectionActions(model, item)
        .overlay(alignment: .top) {
            Color.clear.aspectRatio(1, contentMode: .fit).allowsHitTesting(false).overlay(alignment: .bottomTrailing) {
                if active { PlayDot(size: 42, title: item.title) { model.play(item) }.focused($playFocused).padding(8) }
            }
        }
        .onHover { hover = $0 }
    }
}

private struct PlayDot: View {
    let size: CGFloat, title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill").font(.system(size: size * 0.38)).foregroundStyle(Ink.onAccent)
                .frame(width: size, height: size).background(Ink.accent, in: Circle())
                .overlay { Circle().strokeBorder(Ink.text.opacity(hover ? 0.9 : 0), lineWidth: 2) }.contentShape(Circle())
        }
        .buttonStyle(.plain).onKeyPress(.return) { action(); return .handled }.onHover { hover = $0 }
        .help("Play \(title)").accessibilityLabel("Play \(title)")
    }
}

// MARK: grid page
struct GridPage: View {
    @ObservedObject var model: AppModel
    let title: String
    let items: [Collection]
    var back = false
    @State private var filter = ""

    var body: some View {
        let q = filter.trimmingCharacters(in: .whitespaces), noun = title.lowercased()
        let shown = q.isEmpty ? items : items.filter { $0.title.localizedStandardContains(q) || $0.subtitle.localizedStandardContains(q) }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if back { BackLink(model: model) }
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.page).lineLimit(1).accessibilityAddTraits(.isHeader)
                        if !items.isEmpty {
                            Text(q.isEmpty ? "\(items.count) \(items.count == 1 ? String(noun.dropLast()) : noun)" : "\(shown.count) of \(items.count) \(noun)")
                                .font(.note).foregroundStyle(Ink.dim).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if !items.isEmpty { SearchField(text: $filter, prompt: "Filter \(noun)", symbol: "line.3.horizontal.decrease", height: 34).frame(minWidth: 110, maxWidth: 220) }
                }
                if items.isEmpty { EmptyLibrary(model: model, what: noun).padding(.horizontal, -margin) } else if shown.isEmpty {
                    Notice(symbol: "line.3.horizontal.decrease", title: "No matching \(noun)", text: "Nothing here matches \"\(q)\".") {
                        Button("Clear filter") { filter = "" }.buttonStyle(PillButton())
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)], alignment: .leading, spacing: 24) {
                        ForEach(shown, id: \.uri) { CoverCard(model: model, item: $0) }
                    }
                }
            }
            .padding(margin)
        }
    }
}

// MARK: artist
struct ArtistPage: View {
    @ObservedObject var model: AppModel
    let artist: Artist
    @State private var full: Artist?
    @State private var songs: [Track] = []
    @State private var releases: [Collection] = []
    @State private var problem: String?
    @State private var tries = 0
    @State private var streams: [String: Int]?          // nil until they arrive
    private var ready: Bool { full != nil }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                BackLink(model: model).padding(.horizontal, margin).padding(.top, 20)
                HStack(spacing: 22) {
                    Artwork(url: full?.artworkURL, seed: artist.name, side: 132, radius: 66)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Artist").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim)
                        Text(artist.name).font(.hero).lineLimit(2).minimumScaleFactor(0.6).help(artist.name).accessibilityAddTraits(.isHeader)
                        Button { if let t = songs.first { model.play(t, from: songs) } } label: { Label("Play", systemImage: "play.fill") }
                            .buttonStyle(PillButton(primary: true)).disabled(songs.isEmpty).padding(.top, 6)
                    }
                }
                .padding(margin)
                if let problem {
                    Notice(symbol: "wifi.exclamationmark", title: "This artist did not load", text: problem) { Button("Try again") { self.problem = nil; tries += 1 }.buttonStyle(PillButton()) }
                } else if !ready {
                    Text("Loading").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, margin)
                } else if songs.isEmpty && releases.isEmpty {
                    Text("Spotify didn't list anything for this artist.").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, margin)
                }
                if !songs.isEmpty {
                    Text("Songs").font(.section).accessibilityAddTraits(.isHeader).padding(.horizontal, margin).padding(.bottom, 4)
                    StreamHeadings().padding(.horizontal, 16)
                    ForEach(Array(songs.enumerated()), id: \.element.uri) { i, t in TrackRow(model: model, track: t, index: i + 1, showStreams: true, streams: streams?[t.uri]) { model.play(t, from: songs) }.padding(.horizontal, 16) }
                    if let streams {
                        Text(streams.isEmpty ? "Stream counts aren't available for this artist." : "Total Spotify streams, from kworb.net. Updated daily.").font(.system(size: 11)).foregroundStyle(Ink.dim).padding(.horizontal, margin).padding(.top, 8)
                    }
                }
                if !releases.isEmpty {
                    Text("Albums and singles").font(.section).accessibilityAddTraits(.isHeader).padding(.horizontal, margin).padding(.top, 28).padding(.bottom, 14)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)], alignment: .leading, spacing: 24) {
                        ForEach(releases, id: \.uri) { CoverCard(model: model, item: $0) }
                    }
                    .padding(.horizontal, margin)
                }
            }
            .padding(.bottom, 24)
        }
        .task(id: tries) {
            do {
                let d = try await model.details(of: artist)
                if !Task.isCancelled { (full, songs, releases) = (d.artist, d.songs, d.releases) }
                if let n = await model.streams(of: d.songs, by: artist), !Task.isCancelled { streams = n }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

// MARK: search
/// The query that `model.results` belongs to, so coming back from an album shows the same search.
@MainActor private enum LastSearch { static var query = "" }

struct SearchPage: View {
    @ObservedObject var model: AppModel
    @State private var query: String
    @State private var pending = false
    @State private var failed = false
    @State private var allSongs = false
    @FocusState private var focused: Bool

    init(model: AppModel) {
        self.model = model
        let r = model.results
        _query = State(initialValue: r.tracks.isEmpty && r.albums.isEmpty && r.playlists.isEmpty ? "" : LastSearch.query)
    }
    private var term: String { query.trimmingCharacters(in: .whitespaces) }
    private func run() {
        failed = false; allSongs = false
        pending = !term.isEmpty && !model.demo
        if model.demo { LastSearch.query = query }
        model.search(query)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                SearchField(text: $query, prompt: "Songs, artists, albums or playlists", symbol: "magnifyingglass", height: 42).focused($focused).frame(maxWidth: 480)
                if pending && !isEmpty { Text("Searching").font(.note).foregroundStyle(Ink.dim).fixedSize() }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, margin).padding(.top, margin).padding(.bottom, 16)
            ScrollView { content.padding(.bottom, margin).padding(.top, 6) }
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onChange(of: query) { run() }
        .onReceive(model.$results.dropFirst()) { _ in pending = false; failed = false; LastSearch.query = query }
        .onReceive(model.$error.dropFirst()) { if $0 != nil, pending { pending = false; failed = true } }
    }

    private var isEmpty: Bool { model.results.tracks.isEmpty && model.results.albums.isEmpty && model.results.playlists.isEmpty }

    @ViewBuilder private var content: some View {
        if term.isEmpty {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Find something to play").font(.page).accessibilityAddTraits(.isHeader)
                    Text("Type a title, an artist or a few words you remember.").font(.item).foregroundStyle(Ink.dim)
                }
                .padding(.horizontal, margin)
                if !model.recents.isEmpty { Shelf(model: model, title: "Recently played", items: model.recents) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if failed {
            Notice(symbol: "wifi.exclamationmark", title: "Search did not finish", text: "Check your connection, then try again.") {
                Button("Try again") { run() }.buttonStyle(PillButton())
            }
        } else if isEmpty {
            if pending { Notice(symbol: "magnifyingglass", title: "Searching", text: "Looking for \"\(term)\".") { EmptyView() } } else {
                Notice(symbol: "magnifyingglass", title: "No results for \"\(term)\"", text: "Check the spelling or try fewer words.") {
                    Button("Clear search") { query = ""; focused = true }.buttonStyle(PillButton())
                }
            }
        } else {
            let songs = model.results.tracks
            LazyVStack(alignment: .leading, spacing: 30) {
                if !songs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Songs").font(.section).accessibilityAddTraits(.isHeader)
                            Spacer()
                            if songs.count > 5 { TextLink(text: allSongs ? "Show fewer" : "Show all", spoken: allSongs ? "Show fewer songs" : "Show all songs") { allSongs.toggle() } }
                        }
                        LazyVStack(spacing: 2) {
                            ForEach(allSongs ? songs : Array(songs.prefix(5))) { t in
                                TrackRow(model: model, track: t) { model.play(t, from: model.results.tracks) }
                            }
                        }
                    }
                    .padding(.horizontal, margin)
                }
                if !model.results.albums.isEmpty { Shelf(model: model, title: "Albums", items: model.results.albums) }
                if !model.results.playlists.isEmpty { Shelf(model: model, title: "Playlists", items: model.results.playlists) }
            }
        }
    }
}

// MARK: pieces
struct SearchField: View {
    @Binding var text: String
    let prompt: String, symbol: String, height: CGFloat
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: height * 0.35, weight: .semibold)).foregroundStyle(Ink.dim).accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Ink.dim)).textFieldStyle(.plain)
                .font(.system(size: height > 38 ? 15 : 13)).focused($focused).onExitCommand { text = "" }.accessibilityLabel(prompt)
            if !text.isEmpty { IconButton(symbol: "xmark.circle.fill", label: "Clear text", size: 13, box: 24) { text = ""; focused = true } }
        }
        .padding(.leading, height * 0.36).padding(.trailing, 8).frame(height: height)
        .background(Ink.raised, in: Capsule(style: .circular)).overlay { Capsule(style: .circular).strokeBorder(focused ? Ink.dim : Ink.line).allowsHitTesting(false) }
        .contentShape(Capsule()).onTapGesture { focused = true }
    }
}

struct Notice<Actions: View>: View {
    let symbol: String, title: String, text: String
    @ViewBuilder let actions: Actions
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .medium)).foregroundStyle(Ink.dim)
                .frame(width: 64, height: 64).background(Ink.raised, in: Circle()).padding(.bottom, 6).accessibilityHidden(true)
            Text(title).font(.section).lineLimit(2)
            Text(text).font(.item).foregroundStyle(Ink.dim).lineLimit(3)
            HStack(spacing: 10) { actions }.padding(.top, 8)
        }
        .multilineTextAlignment(.center).frame(maxWidth: 380).padding(.horizontal, margin).padding(.vertical, 36).frame(maxWidth: .infinity)
    }
}

/// The library arrives a moment after launch and the model has no loading flag, so wait briefly before calling it empty.
private struct EmptyLibrary: View {
    @ObservedObject var model: AppModel
    let what: String
    var body: some View {
        Group {
            if model.library == .loaded {
                Notice(symbol: "square.stack", title: "No \(what) yet", text: "Music you save to your account appears here. Search for something to get started.") {
                    Button("Search for music") { model.open(.search) }.buttonStyle(PillButton(primary: true))
                }
            } else if model.library == .failed {
                Notice(symbol: "wifi.exclamationmark", title: "Couldn't load your library", text: "Spotify or your connection may be down. Lowkey will keep trying.") {
                    Button("Try again") { model.loadLibrary() }.buttonStyle(PillButton(primary: true))
                }
            } else { Text("Loading your library").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, margin) }
        }
    }
}

private extension View {
    func readWidth(_ w: Binding<CGFloat>) -> some View {
        background(GeometryReader { g in Color.clear.onAppear { w.wrappedValue = g.size.width }.onChange(of: g.size.width) { w.wrappedValue = $1 } })
    }
    /// Right-click menu, and the same actions for VoiceOver.
    @ViewBuilder func collectionActions(_ model: AppModel, _ item: Collection?) -> some View {
        if let item {
            contextMenu {
                Button("Play") { model.play(item) }
                Button("Shuffle") { model.play(item, shuffled: true) }
                Divider()
                Button("Open") { model.open(.collection(item)) }
                if model.canPin(item) { Button(model.isPinned(item) ? "Unpin from sidebar" : "Pin to top of sidebar") { model.togglePin(item) } }
                FolderMenu(model: model, item: item)
            }
            .accessibilityAction(named: "Play") { model.play(item) }
            .accessibilityAction(named: "Shuffle") { model.play(item, shuffled: true) }
        } else { self }
    }
}
