import SwiftUI

/// Finds songs like another one. Spotify doesn't offer this to other apps, so ListenBrainz says what people play alongside it,
/// and Deezer's mix for the artist fills in for songs too new or too small to be there.
struct SimilarSongs {
    static let most = 50, enough = 20, perArtist = 4
    private static let listens = "https://labs.api.listenbrainz.org", way = "session_based_days_9000_session_300_contribution_5_threshold_15_limit_50_skip_30"
    private let session: URLSession
    init(session: URLSession? = nil) {
        self.session = session ?? { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 12; return URLSession(configuration: c) }()
    }

    /// Throws when nothing was found and a source couldn't be reached.
    func find(_ t: Track) async throws -> [ChartSong] {
        for name in Self.names(t).dropLast() {
            let l = try await find(t, by: name)
            if !l.isEmpty { return l }
        }
        return try await find(t, by: Self.names(t).last!)
    }
    /// Who to look for. Some songs only have one line of names, such as "Kanye West, Kid Cudi", so names come off the end one at a time: "Tyler, The Creator, Kali Uchis" has a comma in the first.
    static func names(_ t: Track) -> [String] {
        if let a = t.artists?.first?.name { return [a] }
        let parts = t.artist.components(separatedBy: ", ")
        var list = [t.artist] + stride(from: parts.count - 1, to: 0, by: -1).map { parts.prefix($0).joined(separator: ", ") }.suffix(2)
        let first = lead(t.artist, several: true)
        if !first.isEmpty, !list.contains(first) { list.append(first) }
        return list
    }
    private func find(_ t: Track, by artist: String) async throws -> [ChartSong] {
        async let a = Self.result { try await together(t.title, artist) }
        async let b = Self.result { try await mix(artist) }
        let (close, wide) = await (a, b)
        let first = (try? close.get()) ?? [], rest = (try? wide.get()) ?? []
        if first.isEmpty, rest.isEmpty { _ = try close.get(); _ = try wide.get() }
        return Self.pick(first.count >= Self.enough ? first : first + rest, not: t, by: artist)
    }
    private static func result<T>(_ work: () async throws -> T) async -> Result<T, Error> { do { return .success(try await work()) } catch { return .failure(error) } }

    /// Leaves out the song itself, repeats, and too much of one artist.
    static func pick(_ list: [ChartSong], not t: Track, by artist: String) -> [ChartSong] {
        var seen: Set<String> = [], count: [String: Int] = [:]
        let own = Crate.plain(artist), title = Crate.plain(t.title)
        return Array(list.filter { s in
            let who = Crate.plain(s.artist), what = Crate.plain(s.title)
            guard !what.isEmpty, !(what == title && who == own), seen.insert("\(what)|\(who)").inserted, count[who, default: 0] < perArtist else { return false }
            count[who, default: 0] += 1; return true
        }.prefix(most))
    }

    private struct Recording: Decodable { let recording_mbid: String }
    private struct Close: Decodable { let recording_mbid: String, recording_name: String?, artist_credit_name: String?, artist_credit_mbids: [String]?, release_name: String?, score: Int? }
    private func together(_ title: String, _ artist: String) async throws -> [ChartSong] {
        let bare = title.components(separatedBy: " - ")[0].components(separatedBy: " (")[0]
        guard let r: [Recording] = try await get(Self.listens + "/acr-lookup/json", ["artist_credit_name": artist, "recording_name": bare]), let id = r.first?.recording_mbid else { return [] }
        let list: [Close] = try await get(Self.listens + "/similar-recordings/json", ["recording_mbids": id, "algorithm": Self.way]) ?? []
        return list.sorted { ($0.score ?? 0) > ($1.score ?? 0) }.compactMap { s in
            guard let name = s.recording_name, let who = s.artist_credit_name else { return nil }
            return ChartSong(id: "lb\(s.recording_mbid)", isrc: nil, title: Self.straight(name), artist: Self.lead(who, several: (s.artist_credit_mbids?.count ?? 1) > 1), album: Self.straight(s.release_name ?? ""), seconds: 0, art: nil)
        }
    }

    private struct Artists: Decodable { struct One: Decodable { let id: Int, name: String }; let data: [One] }
    private func mix(_ artist: String) async throws -> [ChartSong] {
        guard let found: Artists = try await get("https://api.deezer.com/search/artist", ["q": artist, "limit": "5"]),
              let a = found.data.first(where: { Crate.plain($0.name) == Crate.plain(artist) }) else { return [] }
        guard let r: ChartStore.Reply = try await get("https://api.deezer.com/artist/\(a.id)/radio", ["limit": "40"]) else { return [] }
        return r.songs
    }

    private func get<T: Decodable>(_ s: String, _ q: [String: String]) async throws -> T? {
        var c = URLComponents(string: s)!; c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let (d, r) = try await session.data(from: c.url!)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    /// ListenBrainz uses printers' quotes and dashes; Spotify doesn't.
    static func straight(_ s: String) -> String {
        [("’", "'"), ("‘", "'"), ("“", "\""), ("”", "\""), ("‐", "-"), ("‑", "-"), ("…", "...")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    static func lead(_ s: String, several: Bool) -> String {
        guard several else { return straight(s) }
        return straight(s).replacingOccurrences(of: #"\s+(feat\.?|ft\.?|featuring|with|&|x|and|vs\.?)\s.*$|\s*[,/;]\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
}

struct SimilarPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: ChartStore
    let track: Track

    var body: some View {
        let shown = store.rows.indices.filter { !store.missing.contains(store.rows[$0].uri) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                BackLink(model: model).padding(.bottom, 16)
                HStack(spacing: 18) {
                    Artwork(url: track.artworkURL, seed: track.title, side: 104)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Similar songs to").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim)
                        Text(track.title).font(.page).lineLimit(2).minimumScaleFactor(0.7).help(track.title).accessibilityAddTraits(.isHeader)
                        ArtistLine(model: model, track: track, size: 13.5, color: Ink.dim, weight: .medium)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Button { model.playChart(0, in: store) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(PillButton(primary: true))
                    Button { model.playChart(0, shuffled: true, in: store) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(PillButton())
                    if store.preparing { Text("Finding songs").font(.note).foregroundStyle(Ink.dim) }
                }
                .disabled(shown.isEmpty || store.preparing).padding(.top, 18).padding(.bottom, 14)
                switch store.state {
                case .loading: Text("Looking for similar songs").font(.item).foregroundStyle(Ink.dim)
                case .failed(let why):
                    Notice(symbol: "wifi.exclamationmark", title: "Similar songs did not load", text: why) { Button("Try again") { model.loadSimilar(track) }.buttonStyle(PillButton()) }
                case .ready:
                    if shown.isEmpty {
                        Text("Nothing similar turned up for this song.").font(.item).foregroundStyle(Ink.dim)
                    } else {
                        ForEach(shown, id: \.self) { i in
                            TrackRow(model: model, track: store.rows[i]) { model.playChart(i, in: store) }
                                .padding(.horizontal, -8).onAppear { store.appeared(i) }.onDisappear { store.disappeared(i) }
                        }
                        Text("Suggestions from ListenBrainz and Deezer.").font(.system(size: 11)).foregroundStyle(Ink.dim).padding(.top, 10)
                    }
                }
            }
            .padding(24)
        }
        .onAppear { model.loadSimilar(track) }
    }
}
