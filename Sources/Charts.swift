import SwiftUI

/// A music chart from Deezer, which publishes them openly. Spotify doesn't share its own charts with other apps.
struct Chart: Hashable {
    let id: String, name: String, path: String, genre: Bool

    static let world = Chart(id: "world", name: "Worldwide", path: "playlist/3155776842/tracks", genre: false)
    private static let lists: [String: Int] = [
        "DZ": 1362501015, "AR": 1279119721, "AU": 1313616925, "AT": 1313615765, "BE": 1266968331, "BO": 1362495515, "BR": 1111141961, "BG": 1362494565, "CA": 1652248171,
        "CL": 1279119121, "CO": 1116188451, "CR": 1313618455, "HR": 1266971131, "CZ": 1266969571, "DK": 1313618905, "EC": 1362501235, "EG": 1362501615, "SV": 1362523615,
        "EE": 1221037201, "FI": 1221034071, "FR": 1109890291, "DE": 1111143121, "GT": 1279118671, "HN": 1116190301, "HU": 1362506695, "ID": 1116188761, "IE": 1313619455,
        "IL": 1362507345, "IT": 1116187241, "CI": 1362497945, "JM": 1362508575, "JP": 1362508955, "JO": 1362508765, "KE": 1362509215, "LV": 1221037511, "LB": 1362511155,
        "LT": 1221037371, "MY": 1362515675, "MX": 1111142361, "MA": 1362512715, "NL": 1266971851, "NG": 1362516565, "NO": 1313619885, "PY": 1362520135, "PE": 1362518525,
        "PH": 1362518895, "PL": 1266972311, "PT": 1362519755, "RO": 1279117071, "SA": 1362521285, "SN": 1362523075, "RS": 1266972981, "SG": 1313620765, "SK": 1266973701,
        "SI": 1362522355, "ZA": 1362528775, "KR": 1362510315, "ES": 1116190041, "SE": 1313620305, "CH": 1313617925, "TH": 1362524475, "TN": 1362525375, "TR": 1116189071,
        "GB": 1111142221, "UA": 1362526495, "AE": 1362491345, "US": 1313621735, "VE": 1362527605]
    static func country(_ code: String) -> Chart? {
        lists[code].map { Chart(id: code, name: Locale.current.localizedString(forRegionCode: code) ?? code, path: "playlist/\($0)/tracks", genre: false) }
    }
    static let countries = lists.keys.compactMap(country).sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    static let genres = [("Pop", 132), ("Hip-hop", 116), ("Rock", 152), ("Metal", 464), ("Dance", 113), ("Electronic", 106), ("R&B", 165), ("Alternative", 85), ("Latin", 197)]
        .map { Chart(id: "genre-\($0.1)", name: $0.0, path: "chart/\($0.1)/tracks", genre: true) }
    static func with(id: String) -> Chart? { id == world.id ? world : country(id) ?? genres.first { $0.id == id } }

    /// Worldwide, the Mac's own country, and two big ones.
    static let nearby: [Chart] = {
        var seen = Set<Chart>()
        return ([world] + [Locale.current.region?.identifier ?? "", "US", "GB"].compactMap(country)).filter { seen.insert($0).inserted }
    }()
}

struct ChartSong: Hashable { let id: String, isrc: String?, title: String, artist: String, album: String, seconds: Int, art: URL? }

extension Track {
    /// A chart song that hasn't been found on Spotify yet, so it can't be liked or queued.
    var isUnmatched: Bool { uri.hasPrefix("chart:") }
}

/// Loads a chart, then finds its songs on Spotify as they are looked at or played.
@MainActor final class ChartStore: ObservableObject {
    enum State: Equatable { case loading, ready, failed(String) }
    @Published private(set) var chart: Chart
    @Published private(set) var state = State.loading
    @Published private(set) var rows: [Track] = []
    @Published private(set) var missing = Set<String>()        // chart songs Spotify doesn't have
    @Published private(set) var preparing = false

    var lookUp: (ChartSong) async throws -> Track? = { _ in nil }
    var found: ([Track]) -> Void = { _ in }
    static let ahead = 30, maxAge: TimeInterval = 3 * 3600

    private let keep: Bool, file: URL, session: URLSession
    private var songs: [ChartSong] = [], matches: [String: Track] = [:]
    private var loaded: [Chart: (songs: [ChartSong], at: Date)] = [:]
    private var wanted: [String] = [], worker: Task<Void, Never>?, loading: Task<Void, Never>?, rest = Date.distantPast, listed: String?

    init(keep: Bool, session: URLSession? = nil, file: URL = URL.applicationSupportDirectory.appendingPathComponent("Lowkey/charts.json")) {
        self.keep = keep; self.file = file
        self.session = session ?? { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 15; return URLSession(configuration: c) }()
        chart = (keep ? UserDefaults.standard.string(forKey: "chart") : nil).flatMap(Chart.with) ?? .world
        if keep, let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: Track].self, from: d) { matches = m }
    }

    func choose(_ c: Chart) {
        guard c != chart else { return }
        chart = c; if keep { UserDefaults.standard.set(c.id, forKey: "chart") }
        songs = []; rows = []; load()
    }
    /// For the demo and for tests.
    func show(_ list: [Track]) { rows = list; state = .ready }

    func load() {
        loading?.cancel(); wanted = []
        if let l = loaded[chart], Date().timeIntervalSince(l.at) < Self.maxAge { put(l.songs); return }
        if rows.isEmpty { state = .loading }
        let c = chart
        loading = Task {
            do {
                let list = try await fetch(c)
                guard !Task.isCancelled, c == chart else { return }
                loaded[c] = (list, Date()); put(list)
            } catch { if !Task.isCancelled, c == chart, rows.isEmpty { state = .failed("Check your connection, then try again.") } }
        }
    }
    /// Any other list of songs, such as ones similar to another. `key` says which, so coming back to it doesn't load it again.
    func load(_ key: String, _ work: @escaping () async throws -> [ChartSong]) {
        if key == listed, state == .ready || state == .loading { return }
        loading?.cancel(); wanted = []; songs = []; rows = []; missing = []; listed = key; state = .loading
        loading = Task {
            do {
                let list = try await work()
                if !Task.isCancelled, listed == key { put(list) }
            } catch { if !Task.isCancelled, listed == key { state = .failed("Check your connection, then try again.") } }
        }
    }
    /// Another chart's songs, for the DJ.
    func songs(of c: Chart) async throws -> [ChartSong] {
        if let l = loaded[c], Date().timeIntervalSince(l.at) < Self.maxAge { return l.songs }
        let list = try await fetch(c); loaded[c] = (list, Date()); return list
    }
    private func put(_ list: [ChartSong]) { songs = list; rows = list.map(row); state = .ready }
    private func row(_ s: ChartSong) -> Track {
        guard let m = matches[s.id] else { return Track(uri: "chart:\(s.id)", title: s.title, artist: s.artist, album: s.album, durationMs: s.seconds * 1000, artworkURL: s.art) }
        return Track(uri: m.uri, title: m.title, artist: m.artist, album: m.album, durationMs: m.durationMs, artworkURL: s.art ?? m.artworkURL, albumID: m.albumID, artists: m.artists)
    }

    struct Reply: Decodable {
        struct Song: Decodable {
            struct Named: Decodable { let name: String }
            struct Album: Decodable { let title: String?, cover_medium: String? }
            let id: Int, title: String, isrc: String?, duration: Int?, artist: Named, album: Album?
        }
        let data: [Song]
        var songs: [ChartSong] {
            data.map { ChartSong(id: String($0.id), isrc: $0.isrc.flatMap { $0.isEmpty ? nil : $0 }, title: $0.title, artist: $0.artist.name, album: $0.album?.title ?? "", seconds: $0.duration ?? 0, art: $0.album?.cover_medium.flatMap(URL.init)) }
        }
    }
    private func fetch(_ c: Chart) async throws -> [ChartSong] {
        let (data, reply) = try await session.data(from: URL(string: "https://api.deezer.com/\(c.path)?limit=100")!)
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let list = try JSONDecoder().decode(Reply.self, from: data).songs
        guard !list.isEmpty else { throw URLError(.zeroByteResource) }
        return list
    }

    // MARK: finding on Spotify
    /// Called as rows come into view. Works through them a few at a time.
    func appeared(_ i: Int) {
        guard songs.indices.contains(i), needs(songs[i]), !wanted.contains(songs[i].id) else { return }
        wanted.append(songs[i].id)
        guard worker == nil, Date() > rest else { return }
        worker = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)            // rows scrolled straight past are dropped again
            while !wanted.isEmpty, !Task.isCancelled, Date() > rest {
                let ids = Set(wanted.prefix(5)); wanted.removeFirst(ids.count)
                try? await match(songs.filter { ids.contains($0.id) })
            }
            worker = nil
        }
    }
    func disappeared(_ i: Int) { if songs.indices.contains(i) { wanted.removeAll { $0 == songs[i].id } } }
    private func needs(_ s: ChartSong) -> Bool { matches[s.id] == nil && !missing.contains("chart:\(s.id)") }

    private func match(_ list: [ChartSong]) async throws {
        let look = lookUp
        var new: [Track] = [], problem: Error?
        await withTaskGroup(of: (ChartSong, Result<Track?, Error>).self) { g in
            for s in list where needs(s) { g.addTask { do { return (s, .success(try await look(s))) } catch { return (s, .failure(error)) } } }
            for await (s, r) in g {
                switch r {
                case .success(let t?): matches[s.id] = t; new.append(t)
                case .success(nil): missing.insert("chart:\(s.id)")
                case .failure(let e): problem = e
                }
            }
        }
        if !new.isEmpty {
            let at = Dictionary(songs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            for s in list { if let i = at[s.id], rows.indices.contains(i) { rows[i] = row(s) } }
            found(new); store()
        }
        if let problem { if !(problem is CancellationError) { rest = Date().addingTimeInterval(60) }; throw problem }
    }
    private func store() {
        guard keep else { return }
        if matches.count > 2000 { let now = Set(songs.map(\.id)); matches = matches.filter { now.contains($0.key) } }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(matches).write(to: file, options: .atomic)
    }

    /// Songs ready to play, starting at `i`, or in any order. The next 30 are looked up; later ones join in if they are already known.
    func playable(from i: Int, shuffled: Bool) async throws -> [Track] {
        preparing = true; defer { preparing = false }
        var list = Array(songs.dropFirst(i)); if shuffled { list.shuffle() }
        if songs.isEmpty { return shuffled ? rows.shuffled() : Array(rows.dropFirst(i)) }        // demo
        var start = 0, problem: Error?
        while start < min(Self.ahead, list.count) {
            do { try await match(Array(list[start..<min(start + 6, list.count)])) } catch { problem = error; break }
            try Task.checkCancellation(); start += 6
        }
        let ready = list.filter { matches[$0.id] != nil }.map(row)
        if ready.isEmpty, let problem { throw problem }
        return ready
    }
}

// MARK: page
struct ChartsPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: ChartStore

    private var places: [Chart] { Chart.nearby + (store.chart.genre || Chart.nearby.contains(store.chart) ? [] : [store.chart]) }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Charts").font(.page).accessibilityAddTraits(.isHeader).padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
                chips(places) { countryMenu }
                chips(Chart.genres) { EmptyView() }.padding(.top, 8)
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.chart.genre ? "Popular: \(store.chart.name)" : store.chart == .world ? "Top 100: Worldwide" : "Top 100: \(store.chart.name)").font(.section).lineLimit(1).accessibilityAddTraits(.isHeader)
                        Text("From Deezer, updated daily").font(.note).foregroundStyle(Ink.dim)
                    }
                    Spacer(minLength: 0)
                    if store.preparing { Text("Finding songs").font(.note).foregroundStyle(Ink.dim) }
                    Button { model.playChart(0) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(PillButton(primary: true)).disabled(store.rows.isEmpty || store.preparing)
                    Button { model.playChart(0, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(PillButton()).disabled(store.rows.isEmpty || store.preparing)
                }
                .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 12)
                switch store.state {
                case .loading: Text("Loading the chart").font(.item).foregroundStyle(Ink.dim).padding(.horizontal, 24)
                case .failed(let why):
                    VStack(alignment: .leading, spacing: 10) {
                        Text("This chart did not load").font(.section)
                        Text(why).font(.item).foregroundStyle(Ink.dim)
                        Button("Try again") { store.load() }.buttonStyle(PillButton())
                    }
                    .padding(.horizontal, 24)
                case .ready:
                    ForEach(Array(store.rows.enumerated()), id: \.offset) { i, t in
                        let gone = store.missing.contains(t.uri)
                        TrackRow(model: model, track: t, index: i + 1) { if gone { model.error = "\(t.title) isn't on Spotify." } else { model.playChart(i) } }
                            .opacity(gone ? 0.4 : 1).padding(.horizontal, 16)
                            .onAppear { store.appeared(i) }.onDisappear { store.disappeared(i) }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .onAppear { if !model.demo { store.load() } }
    }

    private func chips<More: View>(_ list: [Chart], @ViewBuilder more: () -> More) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(list, id: \.id) { c in
                    let on = c == store.chart
                    Button { store.choose(c) } label: {
                        Text(c.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(on ? Ink.onAccent : Ink.text)
                            .padding(.horizontal, 13).frame(height: 30).background(on ? Ink.accent : Ink.raised, in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
                more()
            }
            .padding(.horizontal, 24)
        }
    }
    private var countryMenu: some View {
        Menu {
            ForEach(Chart.countries, id: \.id) { c in Button(c.name) { store.choose(c) } }
        } label: {
            HStack(spacing: 5) { Text("More countries"); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Ink.dim).padding(.horizontal, 13).frame(height: 30).background(Ink.card, in: Capsule()).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}
