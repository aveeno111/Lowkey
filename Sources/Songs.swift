import AppKit
import SwiftUI

extension Track {
    var spotifyID: String { uri.split(separator: ":").last.map(String.init) ?? uri }
    var link: String { "https://open.spotify.com/track/\(spotifyID)" }
}

// MARK: right-click menu
/// The same menu wherever a song appears. `play` is left out where the song is already the one playing.
struct SongMenu: View {
    @ObservedObject var model: AppModel
    let track: Track
    var play: (() -> Void)?

    var body: some View {
        if track.isRadio { RadioMenu(model: model) } else if track.isUnmatched { if let play { Button("Play", action: play) }; Button("Similar songs") { model.showSimilar(to: track) } } else { full }
    }
    @ViewBuilder private var full: some View {
        let current = model.now?.track.uri == track.uri, playing = current && model.now?.paused == false
        if current { Button(playing ? "Pause" : "Play") { model.togglePlay() } } else if let play { Button("Play", action: play) }
        Button("Add to queue") { model.addToQueue(track) }.disabled(!model.canQueue(track))
        Button("Similar songs") { model.showSimilar(to: track) }
        if track.isLocal {
            if let u = track.fileURL {
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                if let s = model.local.source(of: track) { Button("Remove from Lowkey, keep the file") { model.local.remove(s) } }
            }
        } else {
            Divider()
            Menu("Add to playlist") {
                Button("New playlist") { model.naming = track }
                let mine = model.editablePlaylists
                if !mine.isEmpty { Divider() }
                ForEach(mine, id: \.uri) { c in Button(c.title) { model.add(track, to: c) } }
            }
            if let c = model.openPlaylist, model.tracks.contains(where: { $0.uri == track.uri }) { Button("Remove from this playlist") { model.remove(track, from: c) } }
            Button(model.savedURIs.contains(track.uri) ? "Remove from Liked Songs" : "Save to Liked Songs") { model.toggleSaved(track) }
            Divider()
            if let many = track.artists, many.count > 1 {
                Menu("Go to artist") { ForEach(many, id: \.id) { a in Button(a.name) { model.goToArtist(track, a) } } }
            } else { Button("Go to artist") { model.goToArtist(track) } }
            if !onItsAlbum { Button("Go to album") { model.goToAlbum(track) } }
            Divider()
            Button("Copy song link") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(track.link, forType: .string); model.tell("Link copied")
            }
        }
    }
    private var onItsAlbum: Bool { if case .collection(let c) = model.screen { return c.kind == .album && c.id == track.albumID }; return false }
}

/// Goes to the page before this one.
struct BackLink: View {
    @ObservedObject var model: AppModel
    @State private var hover = false
    var body: some View {
        if model.canGoBack {
            Button { model.goBack() } label: {
                Label("Back", systemImage: "chevron.left").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.text.opacity(hover ? 1 : 0.8))
                    .padding(.horizontal, 11).frame(height: 28).background(hover ? Ink.raised : Ink.chip, in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).onHover { hover = $0 }.help("Back")
        }
    }
}

// MARK: long titles
/// One line that slides along when it doesn't fit. The system's compositor moves it, so the app does no work per frame,
/// and it rests while another app is in use, the window can't be seen or Reduce Motion is on.
struct ScrollingText: NSViewRepresentable {
    let text: String, font: NSFont, color: Color
    var wait = 2.5, held = false
    var onHold: (CGFloat) -> Void = { _ in }       // how far along it was when it was held

    static func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) + 1 }
    func makeNSView(context: Context) -> Strip { Strip() }
    func updateNSView(_ v: Strip, context: Context) { v.show(text, font, color.solid(context.environment), wait); v.hold(held, onHold) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: Strip, context: Context) -> CGSize? {
        let w = Self.width(text, font)
        return CGSize(width: max(0, min(w, p.width ?? w)), height: ceil(font.ascender - font.descender + font.leading) + 1)
    }

    final class Strip: NSView {
        static let gap: CGFloat = 44, speed: CGFloat = 32         // points, and points a second
        private let belt = CALayer(), copies = [CATextLayer(), CATextLayer()], fade = CAGradientLayer()
        private var text = "", natural: CGFloat = 0, wait = 2.5, state = "", watch: [NSObjectProtocol] = []
        override init(frame: NSRect) {
            super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true
            layer?.addSublayer(belt); copies.forEach { belt.addSublayer($0) }
            fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]; fade.startPoint = CGPoint(x: 0, y: 0.5); fade.endPoint = CGPoint(x: 1, y: 0.5)
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { watch.forEach(NotificationCenter.default.removeObserver) }
        /// Whether Lowkey is the app in use.
        static var inUse: () -> Bool = { NSApp.isActive }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }      // clicks belong to what's around it
        var sliding: Bool { belt.animation(forKey: "slide") != nil }

        func show(_ t: String, _ f: NSFont, _ c: NSColor, _ wait: Double) {
            text = t; self.wait = wait; natural = ScrollingText.width(t, f)
            look = [.font: f, .foregroundColor: c]; write(); refresh()
        }
        /// A text layer that shortens its own text draws it out of place, so a title at rest is shortened here.
        private var look: [NSAttributedString.Key: Any] = [:], room: CGFloat?
        private func write() {
            var t = text
            if let room, let f = look[.font] as? NSFont {
                var low = 0, high = text.count          // the most letters that fit with the dots
                while low < high { let mid = (low + high + 1) / 2; if ScrollingText.width(Self.cut(text, mid), f) <= room { low = mid } else { high = mid - 1 } }
                t = Self.cut(text, low)
            }
            let s = NSAttributedString(string: t, attributes: look)
            still { copies.forEach { $0.string = s } }
        }
        private static func cut(_ t: String, _ n: Int) -> String { t.prefix(n).trimmingCharacters(in: .whitespaces) + "…" }
        /// Stops where it is while the pointer is on it, so a name can be clicked, then carries on from there.
        private var held = false, onHold: (CGFloat) -> Void = { _ in }
        func hold(_ h: Bool, _ told: @escaping (CGFloat) -> Void) {
            onHold = told
            guard h != held else { return }
            held = h
            if h { freeze(); return }
            let at = belt.timeOffset
            belt.speed = 1; belt.timeOffset = 0; belt.beginTime = 0
            belt.beginTime = belt.convertTime(CACurrentMediaTime(), from: nil) - at
        }
        var offset: CGFloat { sliding ? -((belt.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat) ?? 0) : 0 }
        private func freeze(fresh: Bool = false) {
            let at = belt.convertTime(CACurrentMediaTime(), from: nil), x = fresh ? 0 : offset
            belt.speed = 0; belt.timeOffset = at
            DispatchQueue.main.async { [onHold] in onHold(x) }
        }
        private func still(_ work: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); work(); CATransaction.commit() }
        override func layout() { super.layout(); refresh() }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refresh() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch.forEach(NotificationCenter.default.removeObserver); watch = []
            if let window {
                for (name, from) in [(NSWindow.didChangeOcclusionStateNotification, window as AnyObject), (NSApplication.didBecomeActiveNotification, NSApp), (NSApplication.didResignActiveNotification, NSApp)] {
                    watch.append(NotificationCenter.default.addObserver(forName: name, object: from, queue: .main) { [weak self] _ in self?.refresh() })
                }
            }
            refresh()
        }
        private func refresh() {
            let long = natural > bounds.width + 1 && bounds.width > 0
            let used = Self.inUse() || window is NSPanel          // the menu bar player opens without making Lowkey the app in use
            let go = long && used && window?.occlusionState.contains(.visible) == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let scale = window?.backingScaleFactor ?? 2, now = "\(text)|\(bounds.size)|\(go)|\(scale)|\(natural)"
            guard now != state || (go && !sliding) else { return }
            state = now; room = long && !go ? bounds.width : nil; write()
            still {
                belt.removeAnimation(forKey: "slide"); belt.speed = 1; belt.timeOffset = 0; belt.beginTime = 0; belt.frame = bounds
                for (i, c) in copies.enumerated() {
                    c.contentsScale = scale; c.isHidden = i == 1 && !go
                    c.frame = CGRect(x: CGFloat(i) * (natural + Self.gap), y: 0, width: go ? natural : bounds.width, height: bounds.height)
                }
                fade.frame = bounds; fade.locations = [0, NSNumber(value: Double(max(0, 1 - 16 / max(1, bounds.width)))), 1]
                layer?.mask = go ? fade : nil
            }
            defer { if held { freeze(fresh: true) } }
            guard go else { return }
            let far = natural + Self.gap, move = Double(far / Self.speed), all = wait + move
            let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
            a.values = [0, 0, -far]; a.keyTimes = [0, NSNumber(value: wait / all), 1]; a.calculationMode = .linear
            a.duration = all; a.repeatCount = .infinity; a.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
            belt.add(a, forKey: "slide")
        }
    }
}

/// Ordinary text that starts sliding only while `moves` is true, for long lists.
struct LongText: View {
    let text: String, size: CGFloat, color: Color, moves: Bool
    var weight = NSFont.Weight.regular, held = false
    var onHold: (CGFloat) -> Void = { _ in }
    @State private var long = false
    var body: some View {
        let font = NSFont.systemFont(ofSize: size, weight: weight), slide = moves && long
        ZStack(alignment: .leading) {
            Text(text).font(Font(font)).foregroundStyle(color).lineLimit(1).opacity(slide ? 0 : 1)
            if slide { ScrollingText(text: text, font: font, color: color, wait: 0.5, held: held, onHold: onHold) }
        }
        .background {
            if moves {
                GeometryReader { g in
                    let tooLong = ScrollingText.width(text, font) > g.size.width + 2
                    Color.clear.onAppear { long = tooLong }.onChange(of: tooLong) { long = $1 }
                }
            }
        }
    }
}

// MARK: artist names
/// The artists under a song's title. Each name opens that artist's page.
struct ArtistLine: View {
    let model: AppModel, track: Track, size: CGFloat, color: Color
    var weight = NSFont.Weight.regular
    /// In a list: whether the row is pointed at. Nil where the line always slides, such as the player bar.
    var moves: Bool?
    @State private var over = false
    @State private var shift: CGFloat = 0
    @State private var lit: Int?

    struct Name: Equatable { let text: String, ref: ArtistRef?, x: CGFloat, width: CGFloat }
    /// Where each name sits in the line. `song` is who to open, which on the radio is the song found on Spotify.
    static func names(in line: String, of song: Track?, font: NSFont) -> [Name] {
        guard let song, !song.isLocal, !song.isRadio, !line.isEmpty else { return [] }
        func name(_ r: Range<String.Index>, _ ref: ArtistRef?) -> Name {
            let x = r.lowerBound == line.startIndex ? 0 : ScrollingText.width(String(line[..<r.lowerBound]), font) - 1
            return Name(text: String(line[r]), ref: ref, x: x, width: ScrollingText.width(String(line[r]), font))
        }
        var from = line.startIndex, found: [Name] = []
        for a in song.artists ?? [] where !a.name.isEmpty {
            guard let r = line.range(of: a.name, options: [.caseInsensitive, .diacriticInsensitive], range: from..<line.endIndex) else { continue }
            found.append(name(r, a)); from = r.upperBound
        }
        if !found.isEmpty { return found }
        let end = line.range(of: " · ")?.lowerBound ?? line.endIndex          // the station's name follows
        return [name(line.startIndex..<end, song.artists?.first)]
    }

    var body: some View {
        let font = NSFont.systemFont(ofSize: size, weight: weight), song = track.isRadio ? model.radioSong : track
        let names = moves == false ? [] : Self.names(in: track.artist, of: song, font: font)
        Group {
            if let moves { LongText(text: track.artist, size: size, color: color, moves: moves, weight: weight, held: over && !names.isEmpty) { shift = $0 } }
            else { ScrollingText(text: track.artist, font: font, color: color, held: over && !names.isEmpty) { shift = $0 } }
        }
        .overlay {
            if let song, !names.isEmpty {
                GeometryReader { g in
                    let all = ScrollingText.width(track.artist, font), lap = all > g.size.width + 1 ? all + ScrollingText.Strip.gap : 0
                    ForEach(0..<(lap > 0 ? names.count * 2 : names.count), id: \.self) { i in
                        let n = names[i % names.count], x = n.x - shift + (i >= names.count ? lap : 0)
                        let left = max(0, x), right = min(g.size.width, x + n.width)
                        if right - left > 3 {
                            Button { model.goToArtist(song, n.ref) } label: {
                                Color.clear.overlay(alignment: .bottom) { if lit == i { color.frame(height: 1) } }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).modifier(LinkPointer())
                            .onHover { if $0 { lit = i } else if lit == i { lit = nil } }
                            .help("Go to \(n.text)")
                            .frame(width: right - left, height: g.size.height).offset(x: left)
                        }
                    }
                }
            }
        }
        .onHover { over = $0; if !$0 { shift = 0; lit = nil } }
    }
}

private struct LinkPointer: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 15, *) { content.pointerStyle(.link) } else { content }
    }
}

extension View {
    /// For places VoiceOver reads as one item.
    @ViewBuilder func artistAction(_ model: AppModel, _ track: Track) -> some View {
        let song = track.isRadio ? model.radioSong : track
        if let song, !song.isLocal { accessibilityAction(named: "Go to artist") { model.goToArtist(song) } } else { self }
    }
}
