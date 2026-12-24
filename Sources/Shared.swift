import Foundation

struct Track: Identifiable, Hashable, Codable {
    let uri: String, title: String, artist: String, album: String
    let durationMs: Int
    let artworkURL: URL?
    /// Where the song belongs on Spotify. Missing for local files, and for songs saved by older versions.
    var albumID: String? = nil, artists: [ArtistRef]? = nil
    var id: String { uri }
}
struct ArtistRef: Hashable, Codable { let id: String, name: String }

/// A playlist, an album, or a mix made by Lowkey.
struct Collection: Identifiable, Hashable, Codable {
    enum Kind: String, Codable { case playlist, album, mix; var label: String { rawValue.capitalized } }
    let id: String, uri: String, kind: Kind, title: String, subtitle: String
    let artworkURL: URL?
}

struct Page<T> { var items: [T]; var nextOffset: Int? }

struct SearchResults { var tracks: [Track] = []; var albums: [Collection] = []; var playlists: [Collection] = [] }

struct NowPlaying: Equatable {
    var track: Track
    var paused: Bool
    var positionMs: Int
    var stamp: Date            // when positionMs was measured
    var shuffle: Bool
    var repeatMode: Int        // 0 off, 1 context, 2 track
    func position(at date: Date) -> Int {
        paused ? positionMs : min(track.durationMs, positionMs + Int(date.timeIntervalSince(stamp) * 1000))
    }
}

enum Screen: Hashable { case home, search, liked, playlists, albums, charts, radio, local, collection(Collection), artist(Artist), similar(Track), settings }

/// Kept apart from AppModel so dragging the slider redraws only the slider.
/// `value` is where the slider stands; `gain` is what the players are given.
@MainActor final class VolumeState: ObservableObject { @Published var value = Prefs.volume; var gain: Double { Loud.gain(value) } }

/// Ears hear loudness in steps of times, not of plus, so an even slider needs a curve. Halfway is a quarter of full, a bit under half as loud to the ear.
enum Loud {
    static func gain(_ at: Double) -> Double { let x = min(1, max(0, at)); return x * x }
    /// Where the slider has to stand for this gain.
    static func position(_ gain: Double) -> Double { min(1, max(0, gain)).squareRoot() }
    /// What 1.1.3 played at this place on its slider, which was much quieter.
    static func gain113(_ at: Double) -> Double { let x = min(1, max(0, at)); return x >= 0.1 ? pow(1000, x - 1) : x * 10 * pow(1000, -0.9) }
}

struct AppError: LocalizedError { let message: String; var lostPlayer = false, outage = false; var errorDescription: String? { message } }

enum Prefs {
    /// Dark unless chosen otherwise.
    static var light: Bool {
        get { UserDefaults.standard.bool(forKey: "lightMode") }
        set { UserDefaults.standard.set(newValue, forKey: "lightMode") }
    }
    static var spotifyClientID: String {
        get { UserDefaults.standard.string(forKey: "spotifyClientID") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "spotifyClientID") }
    }
    static var discordClientID: String {
        get { UserDefaults.standard.string(forKey: "discordClientID") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "discordClientID") }
    }
    /// Playlists and albums last played in Lowkey, newest first. Stored only on this Mac.
    static var recents: [Collection] {
        get { UserDefaults.standard.data(forKey: "recents").flatMap { try? JSONDecoder().decode([Collection].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "recents") }
    }
    /// URIs of pinned playlists and albums, in the order they were pinned.
    static var pins: [String] {
        get { UserDefaults.standard.stringArray(forKey: "pins") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "pins") }
    }
    /// Playlist folders in the sidebar. Kept only on this Mac.
    static var folders: [PlaylistFolder] {
        get { UserDefaults.standard.data(forKey: "folders").flatMap { try? JSONDecoder().decode([PlaylistFolder].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "folders") }
    }
    static var sidebarFolded: Bool {
        get { UserDefaults.standard.bool(forKey: "sidebarFolded") }
        set { UserDefaults.standard.set(newValue, forKey: "sidebarFolded") }
    }
    /// Where the slider stands. Up to 1.1.2 "volume" held the plain gain, so that is turned into the place that sounds the same.
    static var volume: Double {
        get {
            let d = UserDefaults.standard
            if let v = d.object(forKey: "volumeSlider") as? Double { return v }
            // Older versions: keep the loudness, and let the slider move.
            if let v = d.object(forKey: "volumeLevel") as? Double { return Loud.position(Loud.gain113(v)) }
            return (d.object(forKey: "volume") as? Double).map(Loud.position) ?? 0.7
        }
        set { UserDefaults.standard.set(newValue, forKey: "volumeSlider") }
    }
}
