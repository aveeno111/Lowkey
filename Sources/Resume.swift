import Foundation

/// The DJ set that was on.
struct DJPlace: Codable, Equatable { var title: String, songs: [Track] }

/// Where the listener left off: the song, how far in, and what it was playing from. Stored only on this Mac.
struct Place: Codable, Equatable {
    enum Source: Codable, Equatable {
        case context(String)            // a playlist or album on Spotify
        case list([String])             // songs in this order, such as a mix, a chart or a DJ set
        case local([String])            // songs on this Mac
        case station(Station)
    }
    var source: Source, track: Track, positionMs: Int
    var shuffle = false, repeatMode = 0, collection: Collection? = nil
    var dj: DJPlace? = nil              // set if the DJ was on

    private static let file = URL.applicationSupportDirectory.appendingPathComponent("Lowkey/place.json")
    static func load(_ file: URL = file) -> Place? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Place.self, from: $0) } }
    func save(_ file: URL = file) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
    static func forget(_ file: URL = file) { try? FileManager.default.removeItem(at: file) }

    /// A song that was all but over starts again from the beginning.
    static func start(_ ms: Int, of durationMs: Int) -> Int { durationMs > 0 && ms > durationMs - 3000 ? 0 : max(0, ms) }
}
