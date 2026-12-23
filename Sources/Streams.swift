import Foundation

/// How often songs have been played on Spotify. Spotify doesn't give this to other apps, so it comes from kworb.net,
/// which publishes totals once a day for about 3,000 of the biggest artists, by Spotify's own song ids.
actor StreamCounts {
    struct Totals {
        let songs: [(id: String, title: String, plays: Int)]
        private let byID: [String: Int], byTitle: [String: Int], masked: [(title: [Character], plays: Int)]
        init(_ songs: [(id: String, title: String, plays: Int)]) {
            self.songs = songs
            byID = Dictionary(songs.map { ($0.id, $0.plays) }, uniquingKeysWith: max)
            byTitle = Dictionary(songs.map { (Totals.key($0.title), $0.plays) }, uniquingKeysWith: max)
            masked = songs.filter { $0.title.contains("*") }.map { (Array($0.title.lowercased()), $0.plays) }
        }
        /// By the song itself, otherwise by the same full title, because Spotify lists a song once for every release it's on.
        func plays(_ t: Track) -> Int? {
            if let n = byID[t.spotifyID] { return n }
            let k = Self.key(t.title)
            if !k.isEmpty, let n = byTitle[k] { return n }
            let c = Array(t.title.lowercased())
            return masked.first { m in m.title.count == c.count && zip(m.title, c).allSatisfy { $0 == "*" || $0 == $1 } }?.plays
        }
        /// Keeps words like "Live" and "Remix", which are different recordings, and drops who else is on it.
        static func key(_ s: String) -> String {
            let bare = s.replacingOccurrences(of: #"\s*[\(\[](feat\.?|ft\.?|with) [^\)\]]*[\)\]]|\s+(-\s+)?(feat\.|ft\.) .*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            return String(bare.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars.filter(CharacterSet.alphanumerics.contains))
        }
    }

    static let maxAge: TimeInterval = 6 * 3600
    private let session: URLSession
    private var kept: [String: (totals: Totals?, at: Date)] = [:]
    init(session: URLSession? = nil) {
        self.session = session ?? { let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.timeoutIntervalForRequest = 12; return URLSession(configuration: c) }()
    }

    /// Nil when the artist isn't covered. Throws when the site can't be reached.
    func totals(for artist: String) async throws -> Totals? {
        if let k = kept[artist], Date().timeIntervalSince(k.at) < Self.maxAge { return k.totals }
        guard !artist.isEmpty, artist.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), let u = URL(string: "https://kworb.net/spotify/artist/\(artist)_songs.html") else { return nil }
        let (d, r) = try await session.data(from: u)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        var t: Totals?
        if code == 200 {
            let songs = Self.read(String(decoding: d, as: UTF8.self))
            guard !songs.isEmpty else { throw URLError(.cannotParseResponse) }
            t = Totals(songs)
        } else if code != 404 { throw URLError(.badServerResponse) }
        if kept.count > 40 { kept = [:] }
        kept[artist] = (t, Date())
        return t
    }

    static func read(_ html: String) -> [(id: String, title: String, plays: Int)] {
        html.matches(of: #/open\.spotify\.com/track/([A-Za-z0-9]+)"[^>]*>([^<]*)</a></div></td><td>([0-9,]+)</td>/#).compactMap { m in
            Int(m.3.replacingOccurrences(of: ",", with: "")).map { (String(m.1), plain(String(m.2)), $0) }
        }
    }
    private static func plain(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return [("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
