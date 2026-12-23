import SwiftUI

/// Column widths, worked out once from the width a row is given, so headings and rows line up.
private struct Columns {
    static let plays: CGFloat = 104
    static let gap: CGFloat = 12, inset: CGFloat = 8, slot: CGFloat = 28, art: CGFloat = 38, heart: CGFloat = 28, time: CGFloat = 46
    let album: CGFloat?, showsTime: Bool, showsPlays: Bool
    init(width: CGFloat, showAlbum: Bool, plays: Bool = false) {
        album = showAlbum && width >= (plays ? 600 : 520) ? (width * (plays ? 0.17 : 0.27)).rounded() : nil
        showsPlays = plays && width >= 320
        showsTime = width >= (plays ? 430 : 320)          // streams matter more on an artist's page
    }
}

// MARK: row
/// One song. `index` is the number to show (count from 1); without it, the play button sits on the artwork.
/// One click selects, a double-click or Return plays.
struct TrackRow: View {
    @ObservedObject var model: AppModel
    let track: Track
    var index: Int?
    var showAlbum = true
    var showArt = true
    /// On an artist's page: a column for how often each song has been streamed.
    var showStreams = false
    var streams: Int?
    let play: () -> Void
    @State private var hover = false
    @FocusState private var focused: Bool

    var body: some View {
        let current = model.now?.track.uri == track.uri
        let playing = current && model.now?.paused == false
        let saved = model.savedURIs.contains(track.uri)
        GeometryReader { g in
            let cols = Columns(width: g.size.width, showAlbum: showAlbum, plays: showStreams)
            HStack(spacing: Columns.gap) {
                if let index {
                    lead(current: current, playing: playing) {
                        Text(verbatim: String(index)).font(.note).monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(width: Columns.slot)
                }
                if showArt || index == nil {
                    Artwork(url: track.artworkURL, seed: track.album, side: Columns.art, radius: Radius.small)
                        .overlay {
                            if index == nil, hover || focused || current {
                                RoundedRectangle(cornerRadius: Radius.small).fill(.black.opacity(0.6))
                                lead(current: current, playing: playing) { EmptyView() }
                            }
                        }
                        .environment(\.colorScheme, .dark)      // the artwork is darkened, so its symbols stay light
                }
                VStack(alignment: .leading, spacing: 2) {
                    LongText(text: track.title, size: 13.5, color: current ? Ink.accent : Ink.text, moves: hover || focused, weight: .medium).help(track.title)
                    ArtistLine(model: model, track: track, size: 12, color: Ink.dim, moves: hover || focused)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if let w = cols.album {
                    Text(track.album).font(showStreams ? .system(size: 11) : .note).foregroundStyle(Ink.dim).lineLimit(1).help(track.album).frame(width: w, alignment: .leading)
                }
                if cols.showsPlays {
                    Text(streams.map { $0.formatted(.number) } ?? "–").font(.system(size: 13)).monospacedDigit().foregroundStyle(streams == nil ? Ink.dim : Ink.text.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.8)
                        .help(streams == nil ? "No stream count for this song" : "Streams on Spotify").frame(width: Columns.plays, alignment: .trailing)
                }
                SaveButton(model: model, track: track).frame(width: Columns.heart)
                if cols.showsTime {
                    Text(track.durationMs > 0 ? clock(track.durationMs) : "").font(.note).monospacedDigit().foregroundStyle(Ink.dim).lineLimit(1).frame(width: Columns.time, alignment: .trailing)
                }
            }
            .padding(.horizontal, Columns.inset).frame(width: g.size.width, height: g.size.height)
        }
        .frame(height: 52)
        .background(focused ? Ink.raised : hover ? Ink.card : .clear, in: RoundedRectangle(cornerRadius: Radius.art))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .focusable(interactions: .edit).focused($focused).focusEffectDisabled()
        .onKeyPress(.return) { play(); return .handled }
        // One gesture, so selecting never waits to see whether a second click follows.
        .onTapGesture { focused = true; if NSApp.currentEvent?.clickCount == 2 { play() } }
        .contextMenu { SongMenu(model: model, track: track, play: play) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(track.title), \(track.artist), \(track.album), \(clock(track.durationMs))\(streams.map { ", \($0.formatted(.number)) streams" } ?? "")")
        .accessibilityValue([current ? (playing ? "Playing" : "Paused") : nil, saved ? "Saved" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { current ? model.togglePlay() : play() }
        .accessibilityAction(named: saved ? "Remove from Liked Songs" : "Save to Liked Songs") { model.toggleSaved(track) }
        .artistAction(model, track)
    }

    /// Play or pause while the row is pointed at or selected, a still mark on the current song, otherwise `rest`.
    @ViewBuilder private func lead<Rest: View>(current: Bool, playing: Bool, @ViewBuilder rest: () -> Rest) -> some View {
        if hover || focused {
            Button { current ? model.togglePlay() : play() } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(current ? Ink.accent : Ink.text).frame(width: Columns.slot, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(playing ? "Pause" : "Play \(track.title)")
        } else if current {
            Image(systemName: "waveform").font(.system(size: 13, weight: .semibold)).foregroundStyle(playing ? Ink.accent : Ink.dim)
        } else { rest() }
    }
}

/// Names the columns above an artist's songs.
struct StreamHeadings: View {
    var body: some View {
        GeometryReader { g in
            let cols = Columns(width: g.size.width, showAlbum: true, plays: true)
            HStack(spacing: Columns.gap) {
                Text("#").frame(width: Columns.slot)
                Text("Title").frame(maxWidth: .infinity, alignment: .leading)
                if let w = cols.album { Text("Album").frame(width: w, alignment: .leading) }
                if cols.showsPlays { Text("Streams").frame(width: Columns.plays, alignment: .trailing) }
                Color.clear.frame(width: Columns.heart, height: 1)
                if cols.showsTime { Text("Length").frame(width: Columns.time, alignment: .trailing) }
            }
            .font(.note).foregroundStyle(Ink.dim).lineLimit(1).padding(.horizontal, Columns.inset).frame(width: g.size.width, height: g.size.height)
        }
        .frame(height: 30).overlay(alignment: .bottom) { Ink.line.frame(height: 1).padding(.horizontal, Columns.inset) }
        .padding(.bottom, 6).accessibilityHidden(true)
    }
}

// MARK: page
/// A playlist, an album, or Liked Songs when `collection` is nil.
struct TracksPage: View {
    @ObservedObject var model: AppModel
    let collection: Collection?
    @State private var tint: Color
    @State private var failed = false      // outlives the message, which can be dismissed

    init(model: AppModel, collection: Collection?) {
        self.model = model; self.collection = collection
        _tint = State(initialValue: collection.map { $0.artworkURL == nil ? ArtStore.header(Cover.angle($0.title), 0.55, 0.36) : Ink.raised } ?? Ink.both(Color(red: 0.40, green: 0.20, blue: 0.11), Color(red: 0.99, green: 0.83, blue: 0.72)))
    }

    private var title: String { collection?.title ?? "Liked Songs" }
    private var isAlbum: Bool { collection?.kind == .album }

    var body: some View {
        GeometryReader { g in
            let roomy = g.size.height > 520
            ScrollView {
                LazyVStack(spacing: 0) {
                    header(compact: g.size.width < 480)
                    if !model.tracks.isEmpty {
                        headings.padding(.horizontal, 16)
                        // Identified by position: a playlist may hold the same song twice.
                        ForEach(Array(model.tracks.enumerated()), id: \.offset) { i, track in
                            TrackRow(model: model, track: track, index: i + 1, showAlbum: !isAlbum, showArt: !isAlbum) { model.play(track, from: model.tracks) }
                                .padding(.horizontal, 16)
                                .onAppear { if i == model.tracks.count - 1 { model.loadMore() } }
                        }
                    } else if model.busy {
                        loading
                    } else if model.error != nil || failed {
                        message(roomy, "wifi.exclamationmark", "These songs did not load", "Check your connection, then try again.", "Try again") { model.error = nil; model.reload() }
                    } else if collection == nil {
                        message(roomy, "heart", "No liked songs yet", "Select the heart beside a song to keep it here.", "Find songs") { model.open(.search) }
                    } else {
                        message(roomy, "music.note.list", "Nothing here yet", isAlbum ? "This album has no songs to play." : "Songs added to this playlist will show up here.", nil) {}
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.card))
        .task(id: collection?.artworkURL) {
            guard let c = collection else { return }
            let t = await ArtStore.tint(c.artworkURL, seed: c.title)
            if !Task.isCancelled { tint = t }
        }
        .onChange(of: model.busy) { _, busy in failed = !busy && model.tracks.isEmpty && model.error != nil }
    }

    // MARK: header
    private func header(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            BackLink(model: model)
            HStack(alignment: compact ? .center : .bottom, spacing: compact ? 14 : 24) {
                Group {
                    if let c = collection { Artwork(url: c.artworkURL, seed: c.title, side: 184, radius: Radius.card) } else { LikedCover() }
                }
                .frame(width: 184, height: 184).scaleEffect(compact ? 0.5 : 1).frame(width: compact ? 92 : 184, height: compact ? 92 : 184)
                VStack(alignment: .leading, spacing: 6) {
                    Text(collection.map { $0.kind == .mix ? "Made by Lowkey for you" : $0.kind.label } ?? "Your collection").font(.system(size: 12, weight: .semibold))
                    Text(title).font(compact ? .section : .hero).lineLimit(2).minimumScaleFactor(0.7).help(title).accessibilityAddTraits(.isHeader)
                    let subtitle = collection?.subtitle ?? "Songs you have saved"
                    if !subtitle.isEmpty { Text(subtitle).font(.note).lineLimit(compact ? 1 : 2).help(subtitle) }
                    if !compact { buttons.padding(.top, 10) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if compact { buttons }
        }
        .padding(24)
        .background(LinearGradient(colors: [tint, Ink.base], startPoint: .top, endPoint: .bottom))
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button { start(shuffled: false) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(PillButton(primary: true))
            Button { start(shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(PillButton())
            if let c = collection, model.canPin(c) {
                IconButton(symbol: model.isPinned(c) ? "pin.fill" : "pin", label: model.isPinned(c) ? "Unpin from sidebar" : "Pin to top of sidebar", on: model.isPinned(c)) { model.togglePin(c) }
            }
        }
        .fixedSize().disabled(model.tracks.isEmpty)
    }
    private func start(shuffled: Bool) {
        if let c = collection { model.play(c, shuffled: shuffled) } else { model.playLiked(shuffled: shuffled) }
    }

    private var headings: some View {
        GeometryReader { g in
            let cols = Columns(width: g.size.width, showAlbum: !isAlbum)
            HStack(spacing: Columns.gap) {
                Text("#").frame(width: Columns.slot)
                Text("Title").frame(maxWidth: .infinity, alignment: .leading)
                if let w = cols.album { Text("Album").frame(width: w, alignment: .leading) }
                Color.clear.frame(width: Columns.heart, height: 1)
                if cols.showsTime { Text("Length").frame(width: Columns.time, alignment: .trailing) }
            }
            .font(.note).foregroundStyle(Ink.dim).lineLimit(1)
            .padding(.horizontal, Columns.inset).frame(width: g.size.width, height: g.size.height)
        }
        .frame(height: 30).overlay(alignment: .bottom) { Ink.line.frame(height: 1).padding(.horizontal, Columns.inset) }
        .padding(.bottom, 6).accessibilityHidden(true)
    }

    // MARK: states
    /// Still placeholders, so waiting costs nothing.
    private var loading: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Loading songs").font(.note).foregroundStyle(Ink.dim).frame(height: 36)
            ForEach(0..<6, id: \.self) { i in
                HStack(spacing: Columns.gap) {
                    RoundedRectangle(cornerRadius: Radius.small).frame(width: Columns.art, height: Columns.art)
                    VStack(alignment: .leading, spacing: 7) {
                        Capsule().frame(width: CGFloat(110 + i * 37 % 60), height: 9)
                        Capsule().frame(width: CGFloat(70 + i * 23 % 40), height: 7)
                    }
                }
                .foregroundStyle(Ink.raised).frame(height: 52).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24)
    }

    private func message(_ roomy: Bool, _ symbol: String, _ head: String, _ detail: String, _ button: String?, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            // Short windows skip the symbol, which keeps the button clear of the error message along the bottom.
            if roomy { Image(systemName: symbol).font(.system(size: 26, weight: .medium)).foregroundStyle(Ink.dim).padding(.bottom, 4).accessibilityHidden(true) }
            Text(head).font(.section)
            Text(detail).font(.item).foregroundStyle(Ink.dim)
            if let button { Button(button, action: action).buttonStyle(PillButton()).padding(.top, 8) }
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.vertical, roomy ? 36 : 12)
    }
}

/// Liked Songs' own cover: a heart on overlapping tangerine blocks.
private struct LikedCover: View {
    var body: some View {
        Canvas { g, size in
            let w = size.width
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Ink.brand))
            g.fill(Path(ellipseIn: CGRect(x: w * 0.42, y: -w * 0.32, width: w * 0.9, height: w * 0.9)), with: .color(.white.opacity(0.20)))
            g.fill(Path { p in p.move(to: CGPoint(x: 0, y: w * 0.45)); p.addLine(to: CGPoint(x: w * 0.55, y: w)); p.addLine(to: CGPoint(x: 0, y: w)) }, with: .color(Ink.onBrand.opacity(0.28)))
            g.fill(Path(CGRect(x: w * 0.72, y: w * 0.72, width: w * 0.28, height: w * 0.28)), with: .color(Ink.onBrand.opacity(0.16)))
        }
        .overlay { Image(systemName: "heart.fill").font(.system(size: 68, weight: .bold)).foregroundStyle(Ink.onBrand) }
        .clipShape(RoundedRectangle(cornerRadius: Radius.card)).accessibilityHidden(true)
    }
}
