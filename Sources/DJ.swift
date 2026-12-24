import Foundation

/// A song by an artist the listener doesn't have, and the favourite artist who led to it.
struct Find: Codable, Hashable { let track: Track, artist: ArtistRef, because: ArtistRef }

/// One stretch of the DJ's programme: a few songs in order, and what is said before them.
struct DJSet { let title: String, songs: [Track], line: String }

// MARK: finding new artists
/// The DJ's record crate. Spotify no longer recommends music to apps like this one, so Lowkey looks at the records favourite artists
/// share with other people (compilations, soundtracks, guest spots) and keeps the artists who are nowhere in the listener's library.
@MainActor final class Crate {
    struct Contents: Codable {
        var finds: [Find] = [], releases: [Track] = []
        var used: [String] = []                       // artists already introduced, oldest first
        var artists = Set<String>(), names = Set<String>(), titles = Set<String>()      // what the listener already has
        var learned = Date.distantPast, filled = Date.distantPast
        var charting: [Find]?, charted: Date?         // chart songs by new artists; `because` is the genre
    }
    private(set) var contents = Contents()
    private let keep: Bool, file: URL
    static let plenty = 14, enough = 6

    init(keep: Bool, file: URL = URL.applicationSupportDirectory.appendingPathComponent("Lowkey/dj.json")) {
        self.keep = keep; self.file = file
        if keep, let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode(Contents.self, from: d) { contents = c }
    }
    /// For the demo and for tests.
    func stock(_ finds: [Find], releases: [Track] = []) { contents.finds = finds; contents.releases = releases }

    var fresh: [Find] { let u = Set(contents.used); return contents.finds.filter { !u.contains($0.artist.id) } }
    var charting: [Find] { let u = Set(contents.used); return (contents.charting ?? []).filter { !u.contains($0.artist.id) } }
    func stockCharts(_ f: [Find]) { contents.charting = f }
    var releases: [Track] { contents.releases }
    private var askedCharts = Date.distantPast
    /// Once a day, or an hour after a try that didn't work.
    var chartsOld: Bool { Date().timeIntervalSince(contents.charted ?? .distantPast) > 86400 && Date().timeIntervalSince(askedCharts) > 3600 }
    var low: Bool { fresh.count < Self.plenty || Date().timeIntervalSince(contents.filled) > 3 * 86400 }

    func introduced(_ songs: [Track]) {
        let uris = Set(songs.map(\.uri))
        contents.used += (contents.finds + (contents.charting ?? [])).filter { uris.contains($0.track.uri) }.map(\.artist.id)
        contents.used = Array(contents.used.suffix(600)); store()
    }
    func forget() { contents = Contents(); if keep { try? FileManager.default.removeItem(at: file) } }
    private func store() {
        guard keep else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(contents).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    nonisolated static func plain(_ s: String) -> String {
        s.components(separatedBy: " - ")[0].components(separatedBy: " (")[0].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }
    /// Imitations and background noise turn up on compilations all the time.
    static func junk(_ s: String) -> Bool {
        s.range(of: #"karaoke|tribute|made famous|in the style of|originally performed|cover version|\bcovers?\b|lullab|white noise|rain sounds|sleep (music|sounds)|(music|sounds) for |meditation music|workout|ringtone|8.?bit|christmas|xmas|instrumental version|sped up|slowed|nightcore|various artists"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// The song's main artist, if this is a real song by someone the listener doesn't have.
    func newcomer(_ t: Track, on record: String) -> ArtistRef? {
        guard let a = t.artists?.first, (75_000...540_000).contains(t.durationMs), !contents.artists.contains(a.id), !contents.names.contains(Self.plain(a.name)),
              !contents.titles.contains(Self.plain(t.title)), !Self.junk("\(t.title) \(a.name) \(record)") else { return nil }
        return a
    }
    private func learn(_ tracks: [Track]) {
        for t in tracks { contents.titles.insert(Self.plain(t.title)); for a in t.artists ?? [] { contents.artists.insert(a.id); contents.names.insert(Self.plain(a.name)) } }
    }

    /// `playlists` are the listener's own; `latest` are recent albums by artists they play.
    func fill(api: SpotifyAPI, playlists: [Collection], latest: [Collection]) async throws {
        var favourites: [Artist] = []
        for range in ["short_term", "medium_term", "long_term"] { favourites += try await api.topArtists(range, limit: 50) }
        // What the listener already has is read once a week. If that fails part way, nothing is called new.
        if Date().timeIntervalSince(contents.learned) > 7 * 86400 {
            for range in ["short_term", "medium_term", "long_term"] { learn(try await api.topTracks(range)) }
            var next: Int? = 0
            while let at = next, at < 1500 { let p = try await api.likedTracks(offset: at); learn(p.items); next = p.nextOffset; try Task.checkCancellation() }
            // One playlist that can't be read is skipped; several means something is wrong.
            var unread = 0
            for c in playlists.prefix(25) {
                next = 0
                do { while let at = next, at < 200 { let p = try await api.tracks(in: c, offset: at); learn(p.items); next = p.nextOffset } }
                catch { unread += 1; if unread > 2 { throw error } }
                try Task.checkCancellation()
            }
            contents.learned = Date()
        }
        for a in favourites { contents.artists.insert(a.id); contents.names.insert(Self.plain(a.name)) }
        // Songs saved since the last look may have made someone familiar.
        contents.finds = fresh.filter { !contents.artists.contains($0.artist.id) }
        store()

        if Date().timeIntervalSince(contents.filled) > 86400 {
            var new: [Track] = []
            for c in latest.prefix(6) { if let t = try? await api.tracks(in: c, offset: 0).items.first(where: { !Self.junk($0.title) }) { new.append(t) } }
            contents.releases = new
        }
        var seen = Set<String>(), met = Set(contents.finds.map(\.artist.id)).union(contents.used)
        let seeds = Array(favourites.filter { seen.insert($0.id).inserted }.prefix(40).shuffled().prefix(10))
        for seed in seeds where contents.finds.count < 40 {
            try Task.checkCancellation()
            let first = try await api.sharedRecords(seed.id, offset: 0)
            var records = first.items
            if first.total > 10 { records += try await api.sharedRecords(seed.id, offset: Int.random(in: 1...min(10, (first.total - 1) / 10)) * 10).items }
            var added = 0
            for r in records.shuffled().filter({ !Self.junk($0.title) }).prefix(4) where added < 8 {
                let songs = (try? await api.tracks(in: r, offset: 0).items) ?? []
                // At most three from one record, so a set isn't one compilation.
                var here: [Find] = []
                for t in songs.shuffled() where here.count < 3 {
                    if let a = newcomer(t, on: r.title), met.insert(a.id).inserted { here.append(Find(track: t, artist: a, because: ArtistRef(id: seed.id, name: seed.name))) }
                }
                contents.finds += here; added += here.count
            }
        }
        try Task.checkCancellation()
        contents.filled = Date(); store()
    }

    /// Christmas songs fill every chart in December.
    static func seasonal(_ s: String) -> Bool { s.range(of: #"christmas|xmas|santa|snowman|jingle|sleigh|merry|navidad|noel|mistletoe|winter wonderland|let it snow|holiday|reindeer|drummer boy|silent night"#, options: [.regularExpression, .caseInsensitive]) != nil }
    /// Picks the genre charts that share most artists with the listener, and keeps the songs there by artists they don't have.
    func follow(_ shelf: ChartStore, api: SpotifyAPI) async {
        guard chartsOld, contents.learned != .distantPast else { return }
        askedCharts = Date()
        var charts: [(chart: Chart, songs: [ChartSong], shared: Int)] = []
        for c in Chart.genres {
            guard let songs = try? await shelf.songs(of: c) else { continue }
            charts.append((c, songs, Set(songs.map { Self.plain($0.artist) }).intersection(contents.names).count))
        }
        guard !charts.isEmpty, !Task.isCancelled else { return }
        var new: [Find] = [], met = Set(contents.finds.map(\.artist.id)).union(contents.used), tried = Set<String>()
        for (c, songs, _) in charts.sorted(by: { $0.shared > $1.shared }).prefix(3) {
            var here = 0, looks = 0
            for s in songs.shuffled() where here < 6 && looks < 12 {
                let name = Self.plain(s.artist)
                guard !contents.names.contains(name), !contents.titles.contains(Self.plain(s.title)), !Self.junk("\(s.title) \(s.artist)"), !Self.seasonal("\(s.title) \(s.album)"), tried.insert(name).inserted else { continue }
                looks += 1
                do {
                    if let t = try await api.find(s), let a = newcomer(t, on: ""), met.insert(a.id).inserted { new.append(Find(track: t, artist: a, because: ArtistRef(id: c.id, name: c.name))); here += 1 }
                } catch { return }              // Spotify wants a rest; yesterday's picks still stand
            }
        }
        guard !Task.isCancelled else { return }
        contents.charting = new; contents.charted = Date(); self.store()
    }
}

// MARK: programme
/// Decides what the DJ plays next: six kinds of show, always a blend of the listener's music and artists new to them.
@MainActor final class Programme {
    enum Show: String, CaseIterable { case door = "Door to Door", strangers = "Strangers", side = "Side by Side", home = "Homecoming", ink = "Fresh Ink", chart = "Chart Watch" }
    var mixes: () -> [Mix] = { [] }
    let crate: Crate
    private var heard = Set<String>(), order: [Show] = []
    init(crate: Crate) { self.crate = crate }

    func reset() { heard = []; order = [] }
    /// Call once a set really starts.
    func started(_ s: DJSet) { heard.formUnion(s.songs.map(\.uri)); crate.introduced(s.songs) }

    /// Songs from a set that was on before Lowkey was closed.
    func remember(_ songs: [Track]) { heard.formUnion(songs.map(\.uri)) }

    /// Songs the listener has, forgotten ones first when asked for.
    private func yours(_ ids: [String] = ["lately", "years", "dusted"]) -> [Track] {
        let all = mixes().filter { ids.contains($0.cover.id) }.flatMap(\.tracks)
        var seen = Set<String>(); let unique = all.filter { seen.insert($0.uri).inserted }
        let free = unique.filter { !taken.contains($0.uri) }, left = free.filter { !heard.contains($0.uri) }
        return (left.count >= 5 ? left : free).shuffled()
    }

    /// A set of about `length` songs. A long one runs through several shows, and only the first is introduced.
    func next(opening: Bool, length: Int) -> DJSet? {
        taken = []
        guard let first = one(opening) else { return nil }
        var songs = first.songs
        while songs.count < length {
            taken = Set(songs.map(\.uri)); met = Set(songs.map(Self.lead))
            guard let more = one(false)?.songs.filter({ !taken.contains($0.uri) }), !more.isEmpty else { break }
            songs += more.prefix(length - songs.count)
        }
        taken = []; met = []
        guard songs.count > first.songs.count + 1 else { return DJSet(title: first.title, songs: songs, line: first.line) }
        return DJSet(title: first.title, songs: songs, line: first.line + ["", " After that, I'll let the music run for a while.", " Then I'll leave you to it for a bit."].randomElement()!)
    }
    private var taken = Set<String>(), met = Set<String>()          // songs and artists already in the set being made
    private func one(_ opening: Bool) -> DJSet? {
        if order.isEmpty { order = Show.allCases.shuffled(); if opening, let i = order.firstIndex(of: .door) { order.swapAt(0, i) } }
        for show in order { if let s = make(show, opening) { order.removeAll { $0 == show }; return s } }
        // The rest of this round can't be made, so start a new round before giving up on new artists.
        for show in Show.allCases.shuffled() { if let s = make(show, opening) { order = Show.allCases.filter { $0 != show }.shuffled(); return s } }
        return familiar(opening)
    }

    func make(_ show: Show, _ opening: Bool = false) -> DJSet? {
        func new(_ f: [Find]) -> [Find] { f.filter { !taken.contains($0.track.uri) && !met.contains($0.artist.name) }.shuffled() }
        let linked = new(crate.fresh), charting = new(crate.charting), mine = yours()
        let finds = linked.count >= 4 ? linked : linked + charting.filter { c in !linked.contains { $0.artist.id == c.artist.id } }       // charts help out when the rest runs low
        func set(_ songs: [Track], _ words: String) -> DJSet { DJSet(title: show.rawValue, songs: songs, line: Self.hello(opening) + "This is \(show.rawValue). " + words) }
        switch show {
        case .door:
            let doors = Dictionary(grouping: linked, by: \.because).filter { $0.value.count >= 3 }
            guard let (host, all) = doors.randomElement() else { return nil }
            let new = Array(all.prefix(4)), first = mine.first { $0.artists?.contains { $0.id == host.id } ?? false }
            let start = first.map { "We start with \(host.name), and \(Self.say($0.title)). Then" } ?? "You play \(host.name) a lot, so"
            return set((first.map { [$0] } ?? []) + new.map(\.track), "\(start) I'm taking you next door to \(Self.names(new.map(\.artist.name))). They share records with \(host.name), and they're new to your library.")
        case .strangers:
            guard finds.count >= 4, let one = mine.first else { return nil }
            let new = Array(finds.prefix(4))
            return set([new[0].track, new[1].track, one, new[2].track, new[3].track], "Four artists who aren't in your library: \(Self.names(new.map(\.artist.name))). And one of yours in the middle, to keep you company.")
        case .side:
            guard finds.count >= 3, mine.count >= 2 else { return nil }
            let new = Array(finds.prefix(3))
            return set([mine[0], new[0].track, mine[1], new[1].track, new[2].track], "One of yours, then one that's new. We go from \(Self.lead(mine[0])) to \(new[0].artist.name), then \(Self.lead(mine[1])) to \(new[1].artist.name), and \(new[2].artist.name) after that.")
        case .home:
            let old = yours(["dusted"]); guard old.count >= 3, finds.count >= 2 else { return nil }
            let new = Array(finds.prefix(2))
            return set([old[0], new[0].track, old[1], new[1].track, old[2]], "Songs you liked and maybe forgot, starting with \(Self.say(old[0].title)) by \(Self.lead(old[0])). And two new faces along the way, \(Self.names(new.map(\.artist.name))).")
        case .chart:
            guard let (genre, all) = Dictionary(grouping: charting, by: \.because).filter({ $0.value.count >= 3 }).randomElement() else { return nil }
            let new = Array(all.prefix(4)); var songs = new.map(\.track); if let one = mine.first { songs.insert(one, at: 2) }
            return set(songs, "What's big in \(genre.name) right now, from artists you don't have yet: \(Self.names(new.map(\.artist.name))).\(mine.isEmpty ? "" : " Plus one of yours in the middle.")")
        case .ink:
            let latest = crate.releases.filter { !heard.contains($0.uri) && !taken.contains($0.uri) }.shuffled(); guard latest.count >= 2, finds.count >= 3 else { return nil }
            let new = Array(finds.prefix(3))
            return set([latest[0], new[0].track, latest[1], new[1].track, new[2].track], "The latest from \(Self.names([Self.lead(latest[0]), Self.lead(latest[1])])), next to three artists you don't have yet: \(Self.names(new.map(\.artist.name))).")
        }
    }
    /// Only when no new artists could be found.
    private func familiar(_ opening: Bool) -> DJSet? {
        let songs = Array(yours().prefix(5)); guard let f = songs.first else { return nil }
        return DJSet(title: "Your music", songs: songs, line: Self.hello(opening) + "I'm still digging for new artists, so these are all yours. First up, \(Self.say(f.title)) by \(Self.lead(f)).")
    }

    // "Song - 2011 Remaster" and "Song (feat. X)" sound odd read aloud.
    static func say(_ title: String) -> String { let t = title.components(separatedBy: " - ")[0].components(separatedBy: " (")[0]; return t.isEmpty ? title : t }
    static func lead(_ t: Track) -> String { t.artists?.first?.name ?? t.artist.components(separatedBy: ", ")[0] }
    static func names(_ all: [String]) -> String { let n = all.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }; return n.count < 2 ? n.first ?? "" : n.dropLast().joined(separator: ", ") + " and " + n.last! }
    private static func hello(_ opening: Bool) -> String { opening ? "Hey, you're with your DJ. " : ["", "Okay, new set. ", "Time to switch it up. "].randomElement()! }
}
