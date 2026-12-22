import Foundation

struct Artist: Codable, Hashable { let id: String, name: String, artworkURL: URL? }
struct Mix: Codable, Hashable { let cover: Collection; let tracks: [Track] }

/// Lowkey's own suggestions, worked out on this Mac from what the listener plays.
struct HomePicks: Codable {
    var made = Date()
    var mixes: [Mix] = []
    var topSongs: [Track] = []
    var latest: [Collection] = []      // newest releases by favourite artists
    var explore: [Collection] = []     // other albums of theirs that aren't saved
    var isEmpty: Bool { mixes.isEmpty && topSongs.isEmpty && latest.isEmpty && explore.isEmpty }

    static let maxAge: TimeInterval = 12 * 3600
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lowkey/home.json")
    }
    static func cached() -> HomePicks? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(HomePicks.self, from: $0) } }
    func store() {
        let dir = Self.file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
    static func forget() { try? FileManager.default.removeItem(at: file) }

    /// One part failing leaves the others standing; throws only when nothing at all could be loaded.
    @MainActor static func make(api: SpotifyAPI, saved: Set<String>) async throws -> HomePicks {
        var picks = HomePicks(), firstError: Error?
        func attempt<T>(_ work: () async throws -> T) async -> T? {
            do { return try await work() } catch { if firstError == nil { firstError = error }; return nil }
        }
        func add(_ id: String, _ title: String, _ subtitle: String, _ art: URL?, _ tracks: [Track]) {
            guard tracks.count >= 5 else { return }
            picks.mixes.append(Mix(cover: Collection(id: id, uri: "lowkey:mix:\(id)", kind: .mix, title: title, subtitle: subtitle, artworkURL: art), tracks: tracks))
        }
        let recent = await attempt { try await api.topTracks("short_term") } ?? []
        let always = await attempt { try await api.topTracks("long_term") } ?? []
        let artists = await attempt { try await api.topArtists() } ?? []
        let old = await attempt { try await api.likedSample(avoiding: Set(recent.map(\.uri))) } ?? []
        picks.topSongs = Array((recent.isEmpty ? always : recent).prefix(8))
        add("lately", "Lately, a lot", "What you keep coming back to", recent.first?.artworkURL, recent)

        // Each blend is one favourite artist with songs by the next two.
        let lead = Array(artists.prefix(6))
        var songs: [String: [Track]] = [:]
        for a in lead { songs[a.id] = await attempt { try await api.songs(by: a) } }
        if lead.count >= 3 {
            for i in 0..<min(4, lead.count) {
                let trio = (0..<3).map { lead[(i + $0) % lead.count] }, lists = trio.map { songs[$0.id] ?? [] }
                var seen = Set<String>(), blend: [Track] = []
                for n in 0..<10 { for l in lists where n < l.count && seen.insert(l[n].uri).inserted { blend.append(l[n]) } }
                add("blend-\(trio[0].id)", "\(trio[0].name) blend", "With \(trio[1].name) and \(trio[2].name)", trio[0].artworkURL, blend)
            }
        }
        add("dusted", "Dusted off", "Liked songs you may have missed", old.first?.artworkURL, old)
        add("years", "Through the years", "Your all-time favourites", always.first?.artworkURL, always)

        var releases: [(date: String, album: Collection)] = [], seen = saved
        for a in artists.prefix(8) {
            for r in await attempt({ try await api.releases(by: a) }) ?? [] where seen.insert(r.album.uri).inserted { releases.append(r) }
        }
        releases.sort { $0.date > $1.date }
        picks.latest = releases.prefix(10).map(\.album)
        picks.explore = Array(releases.dropFirst(10).map(\.album).shuffled().prefix(14))
        if picks.isEmpty, let firstError { throw firstError }
        return picks
    }
}
