import AppKit
import SwiftUI

// MARK: words and times
struct LyricWord: Equatable { var text: String, start: Int, end: Int }        // times in ms
struct LyricLine: Equatable {
    var start: Int, end: Int, words: [LyricWord]
    var text: String { words.map(\.text).joined().trimmingCharacters(in: .whitespaces) }
    /// A stretch without singing.
    var isBreak: Bool { words.isEmpty }
}
struct Lyrics: Equatable {
    var lines: [LyricLine] = [], plain: [String] = []
    var exact = false            // real times for every word, not worked out from the line

    /// When to move on to a line: a moment early, so it's in place when the singing starts, but never while the line before is still sung.
    func cue(_ i: Int) -> Int {
        let s = lines[i].start
        guard i > 0 else { return max(0, s - 250) }
        return lines[i].isBreak ? s : max(lines[i - 1].start + 1, min(s, max(s - 250, lines[i - 1].words.last?.end ?? 0)))
    }
    /// The line being sung. Nil before the first one.
    func index(at ms: Int) -> Int? {
        var lo = 0, hi = lines.count
        while lo < hi { let m = (lo + hi) / 2; if cue(m) <= ms { lo = m + 1 } else { hi = m } }
        return lo == 0 ? nil : lo - 1
    }

    /// "[01:23.45]words" on each line. Words share the line's time by length.
    static func timed(_ lrc: String) -> [LyricLine] { spread(stamps(lrc)) }
    static func stamps(_ lrc: String) -> [(Int, String)] {
        var found: [(Int, String)] = []
        for row in lrc.split(whereSeparator: \.isNewline) {
            var rest = Substring(row), times: [Int] = []
            while let m = rest.prefixMatch(of: #/\s*\[(\d+):(\d+)(?:[.:](\d+))?\]/#) {
                let f = m.3.map { Double("0.\($0)") ?? 0 } ?? 0
                times.append((Int(m.1) ?? 0) * 60_000 + Int(((Double(m.2) ?? 0) + f) * 1000)); rest = rest[m.range.upperBound...]
            }
            let words = String(rest).replacing(#/<\d+:\d+(?:\.\d+)?>/#, with: "").trimmingCharacters(in: .whitespaces)
            for t in times { found.append((t, words)) }
        }
        return found.sorted { $0.0 < $1.0 }
    }
    static func spread(_ found: [(Int, String)]) -> [LyricLine] {
        // How long this song takes over a letter, gaps included. Songs differ from under 40 to over 200 ms.
        let paces = zip(found, found.dropFirst()).filter { !$0.0.1.isEmpty && $0.1.0 > $0.0.0 }.map { Double($0.1.0 - $0.0.0) / Double($0.0.1.count + 1) }.sorted()
        let pace = paces.isEmpty ? 80 : paces[paces.count / 2]
        return found.enumerated().compactMap { i, x in
            guard !x.1.isEmpty else { return nil }
            let next = i + 1 < found.count ? found[i + 1].0 : x.0 + 6000
            return LyricLine(start: x.0, end: next, words: share(x.1, from: x.0, to: next, pace: pace))
        }
    }
    /// Spreads a line's words by length. The two shares were fitted to songs that have a real time for every word.
    static func share(_ text: String, from: Int, to: Int, pace: Double = 80) -> [LyricWord] {
        let parts = text.split(separator: " ").map(String.init), letters = parts.reduce(0) { $0 + $1.count + 1 }
        let span = min(Double(to - from) * 0.8, Double(letters) * min(130, max(35, pace * 0.75)))
        var at = 0
        return parts.enumerated().map { i, p in
            let a = at; at += p.count + 1
            return LyricWord(text: i == parts.count - 1 ? p : p + " ", start: from + Int(span * Double(a) / Double(max(1, letters))), end: from + Int(span * Double(at) / Double(max(1, letters))))
        }
    }

    /// The part of LRCLIB's word-by-word file that holds the words. It is YAML, always written in this one shape.
    static func worded(_ file: String) -> [LyricLine] {
        struct Item { var text = "", start: Int?, end: Int? }
        var lines: [(line: Item, words: [Item])] = [], base: Int?, inside = false
        func unquote(_ s: String) -> String {
            if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") { return s.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") }
            if s.hasPrefix("\""), let d = "[\(s)]".data(using: .utf8), let a = try? JSONDecoder().decode([String].self, from: d) { return a[0] }
            return s
        }
        for raw in file.split(whereSeparator: \.isNewline) {
            if raw.first != " ", raw.first != "-" { inside = raw.hasPrefix("lines:"); continue }
            guard inside, let m = raw.wholeMatch(of: #/( *)(- )?([a-z_]+):(?: (.*))?/#) else { continue }
            let indent = m.1.count, value = String(m.4 ?? "")
            if base == nil { base = indent }
            if m.2 != nil { if indent == base { lines.append((Item(), [])) } else if !lines.isEmpty { lines[lines.count - 1].words.append(Item()) } }
            guard let n = lines.indices.last else { continue }
            let ofLine = m.2 != nil ? indent == base : indent == base! + 2
            func set(_ i: inout Item) { switch m.3 { case "text": i.text = unquote(value); case "start_ms": i.start = Int(value); case "end_ms": i.end = Int(value); default: break } }
            if ofLine { set(&lines[n].line) } else if let w = lines[n].words.indices.last { set(&lines[n].words[w]) }
        }
        return lines.enumerated().compactMap { i, l in
            guard let start = l.line.start ?? l.words.first?.start else { return nil }
            let next = i + 1 < lines.count ? lines[i + 1].line.start : nil
            let end = max(start, l.line.end ?? l.words.last?.end ?? next ?? start + 4000)
            var words: [LyricWord] = []
            for (k, w) in l.words.enumerated() where !w.text.isEmpty {
                let a = max(words.last?.end ?? start, w.start ?? start), b = w.end ?? (k + 1 < l.words.count ? l.words[k + 1].start : nil) ?? end
                words.append(LyricWord(text: w.text, start: a, end: max(a, b)))
            }
            if words.isEmpty, !l.line.text.trimmingCharacters(in: .whitespaces).isEmpty { words = share(l.line.text, from: start, to: end) }
            return words.isEmpty ? nil : LyricLine(start: start, end: end, words: words)
        }.sorted { $0.start < $1.start }
    }
    // MARK: agreement
    // Everybody who times a song by hand does it a little differently: files for one recording are often 0.2 to 0.6 s apart, and now and
    // then several seconds. So all of them are compared, and the timing they agree on is used.
    typealias Stamp = (ms: Int, text: String)
    static func key(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
    static func middle(_ v: [Int]) -> Int { let s = v.sorted(), n = s.count; return n == 0 ? 0 : n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2 }
    private static func table(_ f: [Stamp]) -> [String: [Int]] { Dictionary(grouping: f.filter { !$0.text.isEmpty }, by: \.text).mapValues { $0.map(\.ms) } }
    private static func nearest(_ t: Int, _ l: [Int]?) -> Int? { l?.min { abs($0 - t) < abs($1 - t) } }
    /// How much later one file is than another, or nil when too little of the text matches.
    private static func gap(_ a: [Stamp], _ b: [String: [Int]]) -> Int? {
        let d = a.compactMap { x in x.text.isEmpty ? nil : nearest(x.ms, b[x.text]).map { x.ms - $0 } }
        return d.count >= 6 ? middle(d) : nil
    }
    /// Picks the file closest to all the others. `copies` settles a tie. `others` says how much later it is than each of them.
    static func agree(_ files: [[Stamp]], copies: [Int], among: [Int]) -> (best: Int, others: [(file: Int, gap: Int)])? {
        let tables = files.map(table)
        func gaps(_ i: Int) -> [(file: Int, gap: Int)] { files.indices.compactMap { j in j == i ? nil : gap(files[i], tables[j]).map { (j, $0) } } }
        let all = among.map { i -> (i: Int, off: Int, gaps: [(file: Int, gap: Int)]) in
            let g = gaps(i); return (i, middle(g.map { abs($0.gap) } + Array(repeating: 1500, count: files.count - 1 - g.count)), g)
        }
        guard let b = all.min(by: { ($0.off, -copies[$0.i], $0.i) < ($1.off, -copies[$1.i], $1.i) }) else { return nil }
        return (b.i, b.gaps)
    }
    /// One set of line times out of many.
    static func merged(_ files: [[(Int, String)]], copies: [Int]) -> [(Int, String)] {
        let f = files.map { $0.map { Stamp($0.0, key($0.1)) } }
        guard files.count > 1, let a = agree(f, copies: copies, among: Array(files.indices)) else { return files.first ?? [] }
        // Files that are very far away belong to another edit of the song.
        let near = a.others.filter { abs($0.gap) < 1500 }, shift = middle([0] + near.map(\.gap)), tables = f.map(table); var last = 0
        return zip(files[a.best], f[a.best]).map { line, s in
            var v = [s.ms - shift]
            if !s.text.isEmpty { for o in near { if let y = nearest(s.ms - o.gap, tables[o.file][s.text]), abs(y - s.ms + o.gap) < 700 { v.append(y + o.gap - shift) } } }
            last = max(last, middle(v)); return (last, line.1)
        }
    }
    /// Real word times are kept as they are, unless at least three other files agree with each other that they're badly off.
    static func settled(_ words: [[LyricLine]], copies: [Int], lines: [[(Int, String)]]) -> [LyricLine] {
        let f = words.map { $0.map { Stamp($0.start, key($0.text)) } } + lines.map { $0.map { Stamp($0.0, key($0.1)) } }
        guard let a = agree(f, copies: copies + lines.map { _ in 0 }, among: Array(words.indices)) else { return words.first ?? [] }
        let g = a.others.map(\.gap), m = middle(g)
        guard g.count >= 3, abs(m) > 500, g.filter({ abs($0 - m) < 250 }).count * 3 >= g.count * 2 else { return words[a.best] }
        return words[a.best].map { l in
            LyricLine(start: max(0, l.start - m), end: max(0, l.end - m), words: l.words.map { LyricWord(text: $0.text, start: max(0, $0.start - m), end: max(0, $0.end - m)) })
        }
    }

    /// Marks long stretches without singing, so the last line doesn't stay lit through them.
    static func withBreaks(_ lines: [LyricLine]) -> [LyricLine] {
        var out: [LyricLine] = [], sung = 0
        for l in lines {
            if l.start - sung > 6000 { out.append(LyricLine(start: sung, end: l.start, words: [])) }
            out.append(l); sung = max(sung, l.words.last?.end ?? l.end)
        }
        return out
    }
}

// MARK: finding lyrics
/// Lyrics from LRCLIB, an open library that needs no account. Asked only while lyrics are on screen.
@MainActor final class LyricsStore: ObservableObject {
    enum State: Equatable { case idle, loading, ready(Lyrics), instrumental, none, failed }
    @Published private(set) var state = State.idle
    private(set) var uri: String?
    private var kept: [(uri: String, state: State)] = [], task: Task<Void, Never>?
    private let session: URLSession
    init(session: URLSession? = nil) {
        self.session = session ?? { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 12; return URLSession(configuration: c) }()
    }
    func clear() { task?.cancel(); uri = nil; state = .idle; kept = [] }
    /// For the demo and for tests.
    func show(_ l: Lyrics, for t: Track) { task?.cancel(); uri = t.uri; state = .ready(l) }

    func load(_ t: Track?, again: Bool = false) {
        guard let t else { task?.cancel(); uri = nil; state = .idle; return }
        guard again || uri != t.uri else { return }
        task?.cancel(); uri = t.uri
        if let k = kept.first(where: { $0.uri == t.uri }) { state = k.state; return }
        state = .loading
        task = Task {
            var s = State.failed, whole = false
            do { (s, whole) = try await find(t) } catch {}
            guard !Task.isCancelled, uri == t.uri else { return }
            state = s
            if whole { kept.append((t.uri, s)); if kept.count > 12 { kept.removeFirst() } }
        }
    }

    struct Entry: Decodable {
        let trackName: String?, artistName: String?, duration: Double?, instrumental: Bool?, hasWordSync: Bool?, plainLyrics: String?, syncedLyrics: String?, lyricsfile: String?
    }
    private func get<T: Decodable>(_ path: String, _ q: [String: String]) async throws -> T? {
        var u = URLComponents(string: "https://lrclib.net/api/\(path)")!
        u.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
        u.percentEncodedQuery = u.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let (d, r) = try await session.data(from: u.url!)
        switch (r as? HTTPURLResponse)?.statusCode { case 200: return try JSONDecoder().decode(T.self, from: d); case 404: return nil; default: throw URLError(.badServerResponse) }
    }
    /// `whole` is false when something couldn't be looked up, so it is tried again the next time the song plays.
    private func find(_ t: Track) async throws -> (state: State, whole: Bool) {
        let artist = Programme.lead(t), title = Programme.say(t.title), length = Double(t.durationMs) / 1000
        async let exact: Entry? = get("get", ["track_name": t.title, "artist_name": artist, "duration": String(Int(length.rounded()))])
        // Every file for the song, to compare their timing.
        var more: [Entry]?
        for pause in [0.0, 1.5] where more == nil {
            if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1e9)) }
            more = try? await get("search", ["track_name": title, "artist_name": artist]) ?? []
        }
        let first: Entry?
        do { first = try await exact } catch { if (more ?? []).isEmpty { throw error }; first = nil }
        let same = (more ?? []).filter { Crate.plain($0.trackName ?? "") == Crate.plain(title) && Crate.plain($0.artistName ?? "").contains(Crate.plain(artist)) }
        // Another length means another version: its words are right but its times aren't.
        let close = [first].compactMap { $0 } + same.filter { abs(($0.duration ?? 0) - length) <= 2.5 }.sorted { abs(($0.duration ?? 0) - length) < abs(($1.duration ?? 0) - length) }
        let found = await Task.detached(priority: .userInitiated) { Self.settle(close) }.value
        if let found { return (.ready(found), more != nil) }
        if let any = (close + same).first(where: { !($0.plainLyrics ?? "").isEmpty }) { return (.ready(Lyrics(plain: Self.rows(any.plainLyrics))), more != nil) }
        if (close + same).contains(where: { $0.instrumental == true }) { return (.instrumental, true) }
        return (.none, more != nil)
    }
    /// The best timed lyrics from all the files for one recording. Nil if none is timed.
    nonisolated static func settle(_ all: [Entry]) -> Lyrics? {
        /// Many entries are copies of one file, which say nothing new.
        func distinct(_ v: [String]) -> (files: [String], copies: [Int]) {
            var files: [String] = [], copies: [Int] = []
            for x in v { if let i = files.firstIndex(of: x) { copies[i] += 1 } else { files.append(x); copies.append(1) } }
            return (files, copies)
        }
        let w = distinct(all.filter { $0.hasWordSync == true }.compactMap(\.lyricsfile)), l = distinct(all.filter { $0.hasWordSync != true }.compactMap(\.syncedLyrics))
        let words = zip(w.files.map(Lyrics.worded), w.copies).filter { $0.0.count > 2 }
        let lines = zip(l.files.map(Lyrics.stamps), l.copies).filter { $0.0.filter { !$0.1.isEmpty }.count > 2 }
        if !words.isEmpty { return Lyrics(lines: Lyrics.withBreaks(Lyrics.settled(words.map(\.0), copies: words.map(\.1), lines: lines.map(\.0))), exact: true) }
        if !lines.isEmpty { return Lyrics(lines: Lyrics.withBreaks(Lyrics.spread(Lyrics.merged(lines.map(\.0), copies: lines.map(\.1))))) }
        return nil
    }
    static func rows(_ s: String?) -> [String] { (s ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) } }
}

// MARK: page
struct LyricsPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: LyricsStore
    let visible: Bool, wash: [Color]
    @State private var at: Int?
    @State private var touched = Date.distantPast        // when the listener last scrolled by hand
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Beat: Equatable { let stamp: Date?, ms: Int?, paused: Bool?, uri: String?, state: LyricsStore.State, visible: Bool }

    var body: some View {
        let n = model.now
        ZStack(alignment: .topTrailing) {
            Group {
                if n?.track.isRadio == true { note("No lyrics on the radio", "Live stations don't say where in the song they are.") } else { switch store.state {
                case .ready(let l) where !l.lines.isEmpty: singing(l)
                case .ready(let l): reading(l)
                case .loading: note("Finding the lyrics", nil)
                case .instrumental: note("No words in this one", "It's an instrumental.")
                case .none: note("No lyrics for this song yet", "They come from an open library that anyone can add to.")
                case .failed: note("The lyrics did not load", "Check your connection, then try again.") { Button("Try again") { store.load(model.now?.track, again: true) }.buttonStyle(PillButton()) }
                case .idle: note("Nothing playing", "Start a song to see its lyrics.")
                } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            IconButton(symbol: "xmark", label: "Close lyrics", size: 13, box: 32) { model.lyricsOpen = false }.background(.black.opacity(0.25), in: Circle()).padding(16)
        }
        .background { LinearGradient(colors: wash.count > 1 ? wash : [Ink.raised, Ink.card], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(.black.opacity(0.35)) }
        .clipShape(RoundedRectangle(cornerRadius: Radius.card))
        .foregroundStyle(Ink.text).environment(\.colorScheme, .dark)          // words glow on a dark stage, in light mode too
        .task(id: Beat(stamp: n?.stamp, ms: n?.positionMs, paused: n?.paused, uri: n?.track.uri, state: store.state, visible: visible)) { await follow() }
        .task(id: visible) {
            while visible, !Task.isCancelled { await model.checkPosition(); try? await Task.sleep(nanoseconds: 4_000_000_000) }
        }
    }

    /// Wakes only when the next line starts.
    private func follow() async {
        guard case .ready(let l) = store.state, let n = model.now, n.track.uri == store.uri else { at = nil; return }
        while !Task.isCancelled {
            let ms = n.position(at: Date()), i = l.index(at: ms), next = (i ?? -1) + 1
            if at != i { at = i }
            guard visible, !n.paused, next < l.lines.count else { return }
            try? await Task.sleep(nanoseconds: UInt64(max(20, l.cue(next) - ms + 5)) * 1_000_000)
        }
    }

    private func singing(_ l: Lyrics) -> some View {
        GeometryReader { g in
            ScrollViewReader { reader in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(l.lines.indices, id: \.self) { i in
                            LineRow(line: l.lines[i], now: i == at ? model.now : nil, past: i < (at ?? 0), moving: visible && !still, size: g.size.width > 640 ? 32 : 25) {
                                touched = .distantPast; model.seek(toMs: l.lines[i].start)
                            }
                            .id(i)
                        }
                        Text("Lyrics from LRCLIB").font(.note).foregroundStyle(Ink.text.opacity(0.5)).padding(.top, 20)
                    }
                    .frame(maxWidth: 820, alignment: .leading).frame(maxWidth: .infinity)
                    .padding(.horizontal, 44).padding(.top, g.size.height * 0.36).padding(.bottom, g.size.height * 0.5)
                }
                .background(ScrollWatch { touched = Date() })
                .onAppear { if let at { reader.scrollTo(at, anchor: .center) } }
                .onChange(of: at) { old, new in
                    guard Date().timeIntervalSince(touched) > 4 else { return }
                    withAnimation(still || old == nil ? nil : .easeInOut(duration: 0.4)) { reader.scrollTo(new ?? 0, anchor: .center) }
                }
            }
        }
        .id(store.uri)
    }
    private func reading(_ l: Lyrics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("These lyrics have no timing, so they can't follow the song.").font(.note).foregroundStyle(Ink.text.opacity(0.6)).padding(.bottom, 14)
                ForEach(l.plain.indices, id: \.self) { Text(l.plain[$0].isEmpty ? " " : l.plain[$0]).font(.system(size: 20, weight: .semibold)) }
                Text("Lyrics from LRCLIB").font(.note).foregroundStyle(Ink.text.opacity(0.5)).padding(.top, 20)
            }
            .frame(maxWidth: 820, alignment: .leading).frame(maxWidth: .infinity).padding(44)
        }
        .id(store.uri)
    }
    private func note(_ title: String, _ text: String?) -> some View { note(title, text) { EmptyView() } }
    private func note<A: View>(_ title: String, _ text: String?, @ViewBuilder action: () -> A) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.page).multilineTextAlignment(.center)
            if let text { Text(text).font(.item).foregroundStyle(Ink.text.opacity(0.65)).multilineTextAlignment(.center) }
            action().padding(.top, 8)
        }
        .padding(40)
    }
}

/// One line. Click it to jump there. `now` is given only to the line being sung.
private struct LineRow: View {
    let line: LyricLine, now: NowPlaying?, past: Bool, moving: Bool, size: CGFloat
    let jump: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: jump) {
            Group {
                if line.isBreak { Image(systemName: "music.note").font(.system(size: size * 0.8, weight: .bold)).foregroundStyle(Ink.text.opacity(now == nil ? 0.25 : 1)) } else {
                    SungLine(line: line, now: now, moving: moving, size: size).opacity(now != nil || hover ? 1 : past ? 0.55 : 0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .accessibilityLabel(line.isBreak ? "Music" : line.text).accessibilityAddTraits(now != nil ? .isSelected : []).accessibilityHint("Plays from here")
    }
}

/// Karaoke text: bright letters uncovered over dim ones. The system's compositor moves the edge, so the app does no work per frame.
struct SungLine: NSViewRepresentable {
    let line: LyricLine, now: NowPlaying?, moving: Bool, size: CGFloat
    func makeNSView(context: Context) -> Sung { Sung() }
    func updateNSView(_ v: Sung, context: Context) { v.set(line, size: size, now: now, moving: moving) }
    func sizeThatFits(_ p: ProposedViewSize, nsView v: Sung, context: Context) -> CGSize? {
        let w = p.width.map { $0.isFinite ? max(40, $0) : 700 } ?? 700
        return CGSize(width: w, height: v.height(line, size: size, width: w))
    }

    final class Sung: NSView {
        private let text = NSTextStorage(), layout = NSLayoutManager(), box = NSTextContainer(size: .zero)
        private let bright = CALayer(), cover = CALayer()
        private var line: LyricLine?, size: CGFloat = 0, now: NowPlaying?, moving = false
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay
            box.lineFragmentPadding = 0; layout.addTextContainer(box); text.addLayoutManager(layout)
            bright.isHidden = true; bright.mask = cover; bright.contentsGravity = .resize
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }       // clicks belong to the row

        private func fill(_ l: LyricLine, _ s: CGFloat) {
            guard l != line || s != size else { return }
            line = l; size = s
            text.setAttributedString(NSAttributedString(string: l.words.map(\.text).joined(), attributes: [.font: NSFont.systemFont(ofSize: s, weight: .bold), .foregroundColor: NSColor.white]))
            needsDisplay = true
        }
        func height(_ l: LyricLine, size: CGFloat, width: CGFloat) -> CGFloat {
            fill(l, size); box.size = CGSize(width: width, height: 10_000); layout.ensureLayout(for: box)
            return ceil(layout.usedRect(for: box).height)
        }
        func set(_ l: LyricLine, size: CGFloat, now: NowPlaying?, moving: Bool) {
            let new = l != line || size != self.size || now != self.now || moving != self.moving
            fill(l, size); self.now = now; self.moving = moving
            if new { sing() }
        }
        override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { box.size = CGSize(width: s.width, height: 10_000); needsDisplay = true; sing() } }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sing() }
        private func write(_ alpha: CGFloat) {
            text.addAttribute(.foregroundColor, value: NSColor.white.withAlphaComponent(alpha), range: NSRange(location: 0, length: text.length))
            layout.drawGlyphs(forGlyphRange: layout.glyphRange(for: box), at: .zero)
        }
        override func draw(_ r: NSRect) { write(0.38) }

        /// Where the edge is within each row of the wrapped line, as (time, distance).
        func edges() -> [(rect: CGRect, points: [(ms: Int, x: CGFloat)])] {
            guard let line else { return [] }
            layout.ensureLayout(for: box)
            var rows: [(rect: CGRect, points: [(ms: Int, x: CGFloat)])] = [], at = 0
            for w in line.words {
                let n = (w.text as NSString).length, glyphs = layout.glyphRange(forCharacterRange: NSRange(location: at, length: n), actualCharacterRange: nil); at += n
                var pieces: [(CGRect, CGRect)] = []
                layout.enumerateLineFragments(forGlyphRange: glyphs) { row, _, _, range, _ in
                    guard let part = range.intersection(glyphs), part.length > 0 else { return }
                    pieces.append((row, self.layout.boundingRect(forGlyphRange: part, in: self.box)))
                }
                let all = max(1, pieces.reduce(0) { $0 + $1.1.width }); var done: CGFloat = 0
                for (row, r) in pieces {
                    if rows.last?.rect != row { rows.append((row, [])) }
                    func t(_ d: CGFloat) -> Int { w.start + Int(CGFloat(w.end - w.start) * d / all) }
                    rows[rows.count - 1].points += [(t(done), r.minX), (t(done + r.width), r.maxX)]; done += r.width
                }
            }
            return rows
        }
        static func reach(_ p: [(ms: Int, x: CGFloat)], at ms: Int) -> CGFloat {
            guard let first = p.first, ms >= first.ms else { return 0 }
            for (a, b) in zip(p, p.dropFirst()) where ms < b.ms { return b.ms == a.ms ? b.x : a.x + (b.x - a.x) * CGFloat(max(0, ms - a.ms)) / CGFloat(b.ms - a.ms) }
            return p.last!.x
        }

        private func sing() {
            guard let now, let line, let host = layer, bounds.width > 0, window != nil else { bright.isHidden = true; bright.contents = nil; cover.sublayers = nil; return }
            CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
            if bright.superlayer == nil { host.addSublayer(bright) }
            let scale = window?.backingScaleFactor ?? 2
            bright.frame = bounds; cover.frame = bounds; bright.isHidden = false; bright.contentsScale = scale
            // The view is flipped, so the layer's own rows run from the top as well.
            bright.contents = picture(scale)
            cover.sublayers = nil
            let ms = now.position(at: Date()), rows = edges(), end = max(line.start + 1, rows.last?.points.last?.ms ?? line.end)
            for (rect, points) in rows {
                let c = CALayer(); c.backgroundColor = .white; c.anchorPoint = .zero
                c.position = CGPoint(x: 0, y: rect.minY); c.bounds = CGRect(x: 0, y: 0, width: Self.reach(points, at: ms), height: rect.height)
                cover.addSublayer(c)
                guard moving, !now.paused, ms < end, let last = points.last else { continue }
                let span = Double(end - line.start), a = CAKeyframeAnimation(keyPath: "bounds.size.width")
                var times = [0.0], widths: [CGFloat] = [0]
                for p in points { let k = min(1, max(times.last!, Double(p.ms - line.start) / span)); if p.x == points[0].x, widths.count == 1 { times.append(k); widths.append(0) }; times.append(k); widths.append(p.x) }
                times.append(1); widths.append(last.x)
                a.values = widths; a.keyTimes = times.map { NSNumber(value: $0) }; a.calculationMode = .linear
                a.duration = span / 1000; a.beginTime = c.convertTime(CACurrentMediaTime(), from: nil) - Double(ms - line.start) / 1000
                a.fillMode = .both; a.isRemovedOnCompletion = false
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
                c.add(a, forKey: "sing")
            }
        }
        private func picture(_ scale: CGFloat) -> CGImage? {
            guard let c = CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.scaleBy(x: scale, y: -scale); c.translateBy(x: 0, y: -bounds.height)
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true); write(1); NSGraphicsContext.restoreGraphicsState()
            return c.makeImage()
        }
    }
}

/// Notices scrolling by hand, so the page doesn't pull away from what is being read.
private struct ScrollWatch: NSViewRepresentable {
    let scrolled: () -> Void
    func makeNSView(context: Context) -> Watch { Watch() }
    func updateNSView(_ v: Watch, context: Context) { v.scrolled = scrolled }
    final class Watch: NSView {
        var scrolled: () -> Void = {}
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                if let self, e.window === window, bounds.contains(convert(e.locationInWindow, from: nil)) { scrolled() }
                return e
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
