import AVFoundation
import MediaPlayer
import SwiftUI

// MARK: stations
struct Station: Identifiable, Hashable, Codable {
    let id: String, name: String, url: URL
    var logo: URL?, country = "", tags: [String] = []
    var uri: String { "radio:\(id)" }
    /// "Australia · Rock"
    func detail(away: Bool = true) -> String {
        let country = Locale.current.localizedString(forRegionCode: country) ?? "", place = away ? country : ""
        let kind = tags.first { $0.count > 2 && $0.count < 20 && !$0.lowercased().hasPrefix("iheart") && $0.lowercased() != country.lowercased() }.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        let both = [place, kind].filter { !$0.isEmpty }.joined(separator: " · ")
        return both.isEmpty ? "Live radio" : both
    }
}
extension Track {
    var isRadio: Bool { uri.hasPrefix("radio:") }
}

/// Finds stations in Radio Browser, a free public directory that anyone can add to.
@MainActor final class StationStore: ObservableObject {
    struct Kind: Hashable { let name: String, tag: String }
    static let kinds = [("Pop", "pop"), ("Hip-hop", "hip-hop"), ("Rock", "rock"), ("Metal", "metal"), ("Dance", "dance"), ("Electronic", "electronic"), ("Drum & bass", "drum and bass"), ("R&B", "rnb"), ("Alternative", "alternative"),
                        ("80s", "80s"), ("90s", "90s"), ("Chill", "chillout"), ("Jazz", "jazz"), ("Classical", "classical"), ("News", "news"), ("Talk", "talk"), ("Sport", "sports")].map { Kind(name: $0.0, tag: $0.1) }
    static let everywhere = "", iheart = "iheart"
    /// The Mac's own country first.
    static let nearby: [String] = { var seen = Set<String>(); return [Locale.current.region?.identifier ?? "", "US", "GB"].filter { !$0.isEmpty && seen.insert($0).inserted } }()
    static func name(_ place: String) -> String { place == everywhere ? "Everywhere" : place == iheart ? "iHeartRadio" : Locale.current.localizedString(forRegionCode: place) ?? place }

    enum State: Equatable { case loading, ready, failed }
    @Published private(set) var state = State.loading
    @Published private(set) var list: [Station] = []
    @Published private(set) var more = false            // the directory has further stations
    @Published private(set) var loadingMore = false
    @Published private(set) var place: String
    @Published private(set) var kind: Kind?
    @Published private(set) var query = ""
    @Published private(set) var countries: [String] = []
    @Published private(set) var favourites: [Station] = []

    private let keep: Bool, session: URLSession
    private var task: Task<Void, Never>?, loadedAt = Date.distantPast, asked = 0, sample: [Station]?
    private static let page = 60
    private var hosts = ["all.api.radio-browser.info", "de1.api.radio-browser.info", "fi1.api.radio-browser.info"]

    init(keep: Bool, session: URLSession? = nil) {
        self.keep = keep
        self.session = session ?? { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 10; return URLSession(configuration: c) }()
        let d = UserDefaults.standard
        place = (keep ? d.string(forKey: "radioPlace") : nil) ?? Self.nearby[0]
        kind = keep ? d.string(forKey: "radioKind").flatMap { t in Self.kinds.first { $0.tag == t } } : nil
        if keep, let data = d.data(forKey: "stations"), let f = try? JSONDecoder().decode([Station].self, from: data) { favourites = f }
    }
    /// For the demo and for tests.
    func show(_ s: [Station], favourites f: [Station] = []) { sample = s; list = s; favourites = f; state = .ready }

    func isFavourite(_ s: Station) -> Bool { favourites.contains { $0.id == s.id } }
    func toggleFavourite(_ s: Station) {
        if isFavourite(s) { favourites.removeAll { $0.id == s.id } } else { favourites.append(s) }
        if keep { UserDefaults.standard.set(try? JSONEncoder().encode(favourites), forKey: "stations") }
    }

    func choose(place p: String) { guard p != place else { return }; place = p; if keep { UserDefaults.standard.set(p, forKey: "radioPlace") }; load(fresh: true) }
    func choose(kind k: Kind?) { guard k != kind else { return }; kind = k; if keep { UserDefaults.standard.set(k?.tag, forKey: "radioKind") }; load(fresh: true) }
    func search(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard q != query else { return }
        query = q; load(fresh: true, after: q.isEmpty ? 0 : 0.4)
    }

    func load(fresh: Bool = false, after wait: Double = 0) {
        if let sample { list = query.isEmpty ? sample : sample.filter { $0.name.localizedCaseInsensitiveContains(query) }; return }
        guard fresh || state == .failed || Date().timeIntervalSince(loadedAt) > 3600 else { return }
        task?.cancel(); list = []; more = false; loadingMore = false; state = .loading; asked = 0
        task = Task {
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            guard !Task.isCancelled else { return }
            do { try await next(); state = .ready; loadedAt = Date() } catch { if !Task.isCancelled { state = .failed } }
            if !Task.isCancelled, countries.isEmpty { countries = await everyCountry() }
        }
    }
    func loadMore() {
        guard more, !loadingMore, state == .ready else { return }
        loadingMore = true
        task = Task { try? await next(); if !Task.isCancelled { loadingMore = false } }
    }
    private func next() async throws {
        var q = ["hidebroken": "true", "order": "clickcount", "reverse": "true", "limit": String(Self.page), "offset": String(asked)]
        if !query.isEmpty { q["name"] = query } else {
            if place == Self.iheart { q["name"] = "iheart" } else if place != Self.everywhere { q["countrycode"] = place }
            if let kind { q["tag"] = kind.tag }
        }
        let raw = try JSONDecoder().decode([Raw].self, from: try await get("stations/search", q))
        try Task.checkCancellation()
        asked += raw.count; more = raw.count == Self.page
        list = Self.tidy(list + raw.compactMap(\.station))
    }
    private func everyCountry() async -> [String] {
        struct C: Decodable { let iso_3166_1: String, stationcount: Int }
        guard let d = try? await get("countries", [:]), let c = try? JSONDecoder().decode([C].self, from: d) else { return [] }
        return c.filter { $0.stationcount >= 5 && Locale.current.localizedString(forRegionCode: $0.iso_3166_1) != nil }.map(\.iso_3166_1)
            .sorted { Self.name($0).localizedCompare(Self.name($1)) == .orderedAscending }
    }
    /// The directory asks apps to count each listen, which is how it knows what's popular. Nothing about the listener is sent.
    func played(_ s: Station) { if keep { Task { _ = try? await get("url/\(s.id)", [:]) } } }

    struct Raw: Decodable {
        let stationuuid: String, name: String, url: String?, url_resolved: String?, favicon: String?, countrycode: String?, tags: String?
        var station: Station? {
            let n = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " #*-_|~"))
            guard !n.isEmpty, var link = [url_resolved, url].compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
            if link.hasPrefix("http://"), link.contains(".ihrhls.com/") { link = "https" + link.dropFirst(4) }          // iHeart's streams are also there encrypted
            guard let u = URL(string: link), ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return nil }
            var art = (favicon ?? "").trimmingCharacters(in: .whitespaces)
            if art.hasPrefix("http://") { art = "https" + art.dropFirst(4) }
            return Station(id: stationuuid, name: n, url: u, logo: art.hasPrefix("https://") ? URL(string: art) : nil, country: countrycode ?? "",
                           tags: (tags ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
    }
    /// The same station is often listed several times. The most played one comes first and is kept.
    static func tidy(_ l: [Station]) -> [Station] {
        var seen = Set<String>()
        return l.filter { s in
            let name = s.name.lowercased().filter { $0.isLetter || $0.isNumber }
            return seen.insert(s.id).inserted && seen.insert(s.url.absoluteString).inserted && seen.insert("\(name.isEmpty ? s.id : name) \(s.country)").inserted
        }
    }
    private func get(_ path: String, _ q: [String: String]) async throws -> Data {
        var last: Error = URLError(.cannotFindHost)
        for h in hosts {
            var u = URLComponents(string: "https://\(h)/json/\(path)")!
            if !q.isEmpty {
                u.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
                u.percentEncodedQuery = u.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            }
            do {
                let (d, r) = try await session.data(from: u.url!)
                guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                if h != hosts[0] { hosts.removeAll { $0 == h }; hosts.insert(h, at: 0) }          // stay with one that works
                return d
            } catch { try Task.checkCancellation(); last = error }
        }
        throw last
    }
}

// MARK: player
/// Plays one live station. Pausing disconnects, and playing again joins the broadcast where it is now.
@MainActor final class RadioPlayer: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    struct Song: Equatable { let artist: String, title: String }
    var onState: () -> Void = {}
    var onSong: (Song?) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    private(set) var station: Station?
    private(set) var started = Date.distantPast
    private(set) var on = false, connected = false      // on: the listener wants sound. connected: there is some
    private(set) var song: Song?, note: String?
    var active: Bool { station != nil }

    private let player = AVPlayer()
    private var list: [Station] = [], tries = 0, worked = false, since = Date()
    private var watches: [NSKeyValueObservation] = [], ends: [NSObjectProtocol] = [], patience: Task<Void, Never>?
    private var commands: [(MPRemoteCommand, Any)] = [], activity: NSObjectProtocol?
    var limit = 15.0                                    // seconds without sound before trying again
    var pace = 1.0

    init(volume: Double) {
        super.init()
        player.volume = Float(volume); player.allowsExternalPlayback = false
    }
    func setVolume(_ v: Double) { player.volume = Float(v) }

    func play(_ s: Station, from l: [Station]) {
        station = s; list = l; started = Date(); tries = 0; worked = false; takeKeys(); connect()
    }
    func toggle() { if on { disconnect(); report() } else if station != nil { tries = 0; connect() } }
    /// The next station in the list this one was picked from.
    func step(_ by: Int) {
        guard let s = station, list.count > 1, let i = list.firstIndex(where: { $0.id == s.id }) else { return }
        play(list[(i + by + list.count) % list.count], from: list)
    }
    func stop() {
        guard active else { return }
        disconnect(); station = nil; list = []
        for (c, target) in commands { c.removeTarget(target) }
        commands = []; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func connect() {
        guard let s = station else { return }
        disconnect(); on = true
        let item = AVPlayerItem(url: s.url), out = AVPlayerItemMetadataOutput(identifiers: nil)
        out.setDelegate(self, queue: .main); item.add(out)
        watches = [
            player.observe(\.timeControlStatus) { [weak self] _, _ in Task { @MainActor in self?.changed(item) } },
            item.observe(\.status) { [weak self] i, _ in if i.status == .failed { Task { @MainActor in self?.lost(item) } } },
        ]
        // A station that ends has dropped the connection.
        ends = [Notification.Name.AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime].map { n in
            NotificationCenter.default.addObserver(forName: n, object: item, queue: .main) { [weak self] _ in Task { @MainActor in self?.lost(item) } }
        }
        player.replaceCurrentItem(with: item); player.play()
        awake(true); wait(item); report()
    }
    private func disconnect() {
        patience?.cancel(); watches = []; ends.forEach(NotificationCenter.default.removeObserver); ends = []
        on = false; connected = false; note = nil
        if song != nil { song = nil; onSong(nil) }
        player.pause(); player.replaceCurrentItem(with: nil); awake(false)
    }
    private func changed(_ item: AVPlayerItem) {
        guard on, player.currentItem === item else { return }
        let sound = player.timeControlStatus == .playing
        if sound { patience?.cancel() } else { wait(item) }
        guard sound != connected else { return }
        connected = sound; if sound { worked = true; since = Date() }; report()
    }
    private func wait(_ item: AVPlayerItem) {
        patience?.cancel()
        patience = Task { [weak self, limit] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1e9))
            if !Task.isCancelled { self?.lost(item) }
        }
    }
    private func lost(_ item: AVPlayerItem) {
        guard on, player.currentItem === item, let s = station else { return }
        // A station that has played gets several tries, further and further apart. One that never started gets one more.
        if connected, Date().timeIntervalSince(since) > 20 { tries = 0 }
        tries += 1
        guard tries <= (worked ? 5 : 1) else {
            disconnect(); report(); onError("\(s.name) isn't answering right now. Try another station."); return
        }
        let pause = worked ? Double(tries * tries) * pace : 0
        disconnect(); on = true; awake(true); report()
        patience = Task { [weak self] in
            if pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause * 1e9)) }
            if !Task.isCancelled, self?.on == true { self?.connect() }
        }
    }

    // MARK: what's on
    nonisolated func metadataOutput(_ o: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup], from: AVPlayerItemTrack?) {
        let items = groups.last?.items ?? []
        Task { @MainActor in
            var f: [String: String] = [:]
            for i in items { if let k = i.identifier?.rawValue, let v = try? await i.load(.stringValue) { f[k] = v } }
            guard on, player.currentItem?.outputs.contains(o) == true, let said = Self.read(f, station: station?.name ?? "") else { return }
            guard said.song != song || said.note != note else { return }
            let new = said.song != song
            song = said.song; note = said.note
            if new { onSong(song) }
            report()
        }
    }
    /// Stations name songs in a few ways, and announce adverts the same way. Nil when it says nothing about what's on.
    nonisolated static func read(_ f: [String: String], station: String) -> (song: Song?, note: String?)? {
        func clean(_ s: String) -> String {
            var s = s
            // UTF-8 read as Latin-1 is common.
            if s.contains("Ã") || s.contains("Â"), let d = s.data(using: .isoLatin1), let t = String(data: d, encoding: .utf8) { s = t }
            s = s.replacing(#/\s*§\d+\s*$/#, with: "").replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'")
            return s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"-")))
        }
        func music(_ s: String) -> Bool {               // iHeart marks music with M or F and everything else with other letters
            guard let m = (s.removingPercentEncoding ?? s).firstMatch(of: #/song_spot="(\w)"/#) else { return true }
            return m.1 == "M" || m.1 == "F"
        }
        func song(_ a: String, _ t: String) -> Song? {
            let a = clean(a), t = clean(t), own = station.lowercased()
            guard !a.isEmpty, !t.isEmpty, a.count < 100, t.count < 120, a.lowercased() != own, t.lowercased() != own, a.rangeOfCharacter(from: .letters) != nil || a.count < 5 else { return nil }
            return Song(artist: a, title: t)
        }
        if let t = f["id3/TIT2"] {
            guard f.values.allSatisfy(music) else { return (nil, nil) }
            return (song(f["id3/TPE1"] ?? "", t), nil)
        }
        guard let line = f["icy/StreamTitle"] else { return nil }
        guard music(line) else { return (nil, nil) }
        if let m = line.firstMatch(of: #/^(.*?)\s+-\s+text="(.*?)"/#) { return (song(String(m.1), String(m.2)), nil) }
        let parts = line.components(separatedBy: " - ")
        if parts.count > 1, let s = song(parts[0], parts.dropFirst().joined(separator: " - ")) { return (s, nil) }
        let n = clean(line); return (nil, n.isEmpty || n.count > 120 || n.contains("=") || n.lowercased() == station.lowercased() ? nil : n)
    }

    // MARK: system
    private func report() {
        guard let s = station else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: song?.title ?? s.name, MPMediaItemPropertyArtist: song?.artist ?? note ?? "Live radio", MPMediaItemPropertyAlbumTitle: s.name,
            MPNowPlayingInfoPropertyIsLiveStream: true, MPNowPlayingInfoPropertyPlaybackRate: on ? 1.0 : 0.0]
        MPNowPlayingInfoCenter.default().playbackState = on ? .playing : .paused
        onState()
    }
    private func takeKeys() {
        guard commands.isEmpty else { return }
        let c = MPRemoteCommandCenter.shared()
        func key(_ k: MPRemoteCommand, _ f: @escaping @MainActor (RadioPlayer) -> Void) {
            commands.append((k, k.addTarget { [weak self] _ in Task { @MainActor in if let self { f(self) } }; return .success }))
        }
        key(c.togglePlayPauseCommand) { $0.toggle() }
        key(c.playCommand) { if !$0.on { $0.toggle() } }
        key(c.pauseCommand) { if $0.on { $0.toggle() } }
        key(c.nextTrackCommand) { $0.step(1) }
        key(c.previousTrackCommand) { $0.step(-1) }
    }
    private func awake(_ on: Bool) {
        if on, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Playing radio") }
        else if !on, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }
}

// MARK: page
struct RadioPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: StationStore
    @State private var text = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Radio").font(.page).accessibilityAddTraits(.isHeader).padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 14)
                SearchField(text: $text, prompt: "Search stations", symbol: "magnifyingglass", height: 40).frame(maxWidth: 420).padding(.horizontal, 24)
                    .onChange(of: text) { store.search(text) }
                if store.query.isEmpty {
                    if !store.favourites.isEmpty {
                        heading("Your stations", nil); grid(store.favourites)
                    }
                    chips { ForEach([StationStore.everywhere] + places, id: \.self) { p in chip(StationStore.name(p), store.place == p) { store.choose(place: p) } }; countryMenu }.padding(.top, 24)
                    chips { chip("All", store.kind == nil) { store.choose(kind: nil) }; ForEach(StationStore.kinds, id: \.self) { k in chip(k.name, store.kind == k) { store.choose(kind: k) } } }.padding(.top, 8)
                }
                heading(!store.query.isEmpty ? "Results" : [store.kind?.name ?? "Popular", place].joined(separator: " "), "Stations from Radio Browser, a free directory")
                switch store.state {
                case .loading: Text("Finding stations").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, 24)
                case .failed:
                    VStack(alignment: .leading, spacing: 10) {
                        Text("The stations did not load").font(.section)
                        Text("Check your connection, then try again.").font(.item).foregroundStyle(Ink.dim)
                        Button("Try again") { store.load(fresh: true) }.buttonStyle(PillButton())
                    }
                    .padding(.horizontal, 24)
                case .ready where store.list.isEmpty: Text("No stations found. Try another name, country or genre.").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, 24)
                case .ready:
                    grid(store.list)
                    if store.more { Button(store.loadingMore ? "Loading" : "Show more") { store.loadMore() }.buttonStyle(PillButton()).disabled(store.loadingMore).padding(.horizontal, 24).padding(.top, 20) }
                }
            }
            .padding(.bottom, 24)
        }
        .onAppear { text = store.query; store.load() }
    }
    private var place: String { store.place == StationStore.everywhere ? "everywhere" : store.place == StationStore.iheart ? "on iHeartRadio" : "in \(StationStore.name(store.place))" }
    private var places: [String] {
        let near = StationStore.nearby + [StationStore.iheart]
        return near + (store.place == StationStore.everywhere || near.contains(store.place) ? [] : [store.place])
    }
    private func heading(_ title: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.section).lineLimit(1).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.note).foregroundStyle(Ink.dim) }
        }
        .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 12)
    }
    private func grid(_ list: [Station]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
            ForEach(list) { StationCard(model: model, store: store, station: $0, list: list) }
        }
        .padding(.horizontal, 24)
    }
    private func chips<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) { c() }.padding(.horizontal, 24) }
    }
    private func chip(_ name: String, _ on: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            Text(name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(on ? Ink.onAccent : Ink.text)
                .padding(.horizontal, 13).frame(height: 30).background(on ? Ink.accent : Ink.raised, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    @ViewBuilder private var countryMenu: some View {
        if !store.countries.isEmpty {
            Menu { ForEach(store.countries, id: \.self) { c in Button(StationStore.name(c)) { store.choose(place: c) } } } label: {
                HStack(spacing: 5) { Text("More countries"); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
                    .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.dim).padding(.horizontal, 13).frame(height: 30).background(Ink.card, in: Capsule()).contentShape(Capsule())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
    }
}

private struct StationCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: StationStore
    let station: Station, list: [Station]
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let current = model.now?.track.uri == station.uri, playing = current && model.now?.paused == false, starred = store.isFavourite(station)
        Button { model.play(station, from: list) } label: {
            HStack(spacing: 12) {
                StationArt(station: station, side: 56, radius: Radius.small).overlay {
                    if hover || playing {
                        ZStack {
                            RoundedRectangle(cornerRadius: Radius.small).fill(.black.opacity(0.55))
                            if playing, !hover { SoundBars(moving: !still, color: Ink.brand).frame(width: 20, height: 18) }
                            else { Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 18)).foregroundStyle(.white) }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    LongText(text: station.name, size: 13.5, color: current ? Ink.accent : Ink.text, moves: hover, weight: .semibold)
                    Text(station.detail()).font(.note).foregroundStyle(Ink.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                Color.clear.frame(width: 28, height: 1)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(hover ? Ink.raised : Ink.card, in: RoundedRectangle(cornerRadius: Radius.art)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("\(station.name), \(station.detail())\(playing ? ", now playing" : "")")
        .overlay(alignment: .trailing) {
            if hover || starred {
                IconButton(symbol: starred ? "star.fill" : "star", label: starred ? "Remove \(station.name) from your stations" : "Add \(station.name) to your stations", size: 13, box: 28, on: starred) { store.toggleFavourite(station) }.padding(.trailing, 8)
            }
        }
        .contextMenu {
            Button(playing ? "Pause" : "Play") { model.play(station, from: list) }
            Button(starred ? "Remove from your stations" : "Add to your stations") { store.toggleFavourite(station) }
        }
        .onHover { hover = $0 }
    }
}

/// A station's logo, whole and on a plain tile, since logos come in every shape. Without a usable one, its name's own pattern.
struct StationArt: View {
    let station: Station, side: CGFloat
    var radius: CGFloat = 0
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            if let image {
                Color(white: 0.94)
                Image(decorative: image, scale: 2).resizable().scaledToFit().padding(abs(image.width - image.height) <= image.width / 12 ? 0 : side * 0.08)
            } else {
                Cover(seed: station.name)
                Image(systemName: "radio.fill").font(.system(size: side * 0.36)).foregroundStyle(.white.opacity(0.9)).shadow(color: .black.opacity(0.35), radius: 3)
            }
        }
        .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: radius)).accessibilityHidden(true)
        .task(id: station.logo) {
            image = nil
            guard let u = station.logo, let i = await ArtStore.load(u, Int(side * 2)), !Task.isCancelled, min(i.width, i.height) >= 24, max(i.width, i.height) >= 48 else { return }
            image = i
        }
    }
}

/// Takes the place of the song position while radio plays.
struct LiveRow: View {
    let on: Bool, connected: Bool
    @Environment(\.accent) private var accent
    var body: some View {
        HStack(spacing: 10) {
            line
            HStack(spacing: 6) {
                Circle().fill(connected ? accent : Ink.dim).frame(width: 7, height: 7)
                Text(connected ? "Live" : on ? "Connecting" : "Paused").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.text.opacity(0.85))
            }
            .fixedSize()
            line
        }
        .frame(height: 20).accessibilityElement(children: .combine)
    }
    private var line: some View { Capsule().fill(connected ? accent.opacity(0.6) : Ink.track).frame(height: 3) }
}

/// Right-click menu for the player bar while radio plays: the station, and the song that's on if Spotify has it.
struct RadioMenu: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let s = model.radio.station {
            Button(model.now?.paused == false ? "Pause" : "Play") { model.togglePlay() }
            Button(model.stations.isFavourite(s) ? "Remove \(s.name) from your stations" : "Add \(s.name) to your stations") { model.stations.toggleFavourite(s) }
            if let t = model.radioSong { Divider(); SongMenu(model: model, track: t) { model.playAlone(t) } }
        }
    }
}
