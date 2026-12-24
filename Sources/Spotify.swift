import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

// MARK: - Token storage

protocol TokenStore {
    func load() -> String?
    func save(_ token: String) throws
    func clear()
}

/// Holds only the refresh token.
/// Holds nothing between runs. Used for sample data, which must never touch the Keychain.
final class MemoryTokenStore: TokenStore {
    private var token: String?
    func load() -> String? { token }
    func save(_ t: String) throws { token = t }
    func clear() { token = nil }
}

/// Never lets macOS put up a password prompt. Entries belong to the build that made them, and macOS won't let a
/// rebuilt app read or replace them, so a rebuild signs in again and uses the next free slot.
struct KeychainTokenStore: TokenStore {
    private static let slots = 0..<30
    var name = "spotify-refresh-token", label = "Lowkey Spotify sign-in", failure = "Couldn't save your sign-in to the Keychain"

    private func item(_ slot: Int) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.lowkey.player",
         kSecAttrAccount as String: slot == 0 ? name : "\(name)-\(slot)"]
    }

    private func quietly<T>(_ work: () throws -> T) rethrows -> T {
        var before = DarwinBoolean(true)
        SecKeychainGetUserInteractionAllowed(&before)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(before.boolValue) }
        return try work()
    }

    func load() -> String? {
        quietly {
            for slot in Self.slots {
                var query = item(slot)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var out: CFTypeRef?
                if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data {
                    return String(data: data, encoding: .utf8)
                }
            }
            return nil
        }
    }

    func save(_ token: String) throws {
        try quietly {
            for slot in Self.slots { SecItemDelete(item(slot) as CFDictionary) }
            var status = errSecDuplicateItem
            for slot in Self.slots where status == errSecDuplicateItem {
                var new = item(slot)
                new[kSecValueData as String] = Data(token.utf8)
                new[kSecAttrLabel as String] = label
                status = SecItemAdd(new as CFDictionary, nil)
            }
            guard status == errSecSuccess else {
                throw AppError(message: "\(failure) (error \(status)).")
            }
        }
    }

    func clear() { quietly { for slot in Self.slots { SecItemDelete(item(slot) as CFDictionary) } } }
}

// MARK: - Auth

@MainActor final class SpotifyAuth {
    nonisolated static let redirectURI = "lowkey-player://callback"
    nonisolated static let scopes = "streaming user-read-email user-read-private user-read-playback-state user-modify-playback-state user-library-read user-library-modify playlist-read-private playlist-read-collaborative playlist-modify-private playlist-modify-public user-top-read"

    let session: URLSession
    private let store: TokenStore
    private var refreshToken: String?
    private var access: (token: String, expires: Date)?
    private var refreshTask: Task<String, Error>?
    /// Bumped whenever the session is replaced or cleared, so late responses are dropped.
    private var generation = 0
    private var webSession: ASWebAuthenticationSession?
    private let anchor = AnchorProvider()

    convenience init() { self.init(session: Self.makeSession(), store: KeychainTokenStore()) }

    init(session: URLSession, store: TokenStore) {
        self.session = session
        self.store = store
        refreshToken = store.load()
    }

    nonisolated static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }

    var hasSession: Bool { refreshToken != nil }

    func signIn(clientID: String) async throws {
        let clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else { throw AppError(message: "Enter your Spotify client ID first.") }
        webSession?.cancel()
        generation += 1
        let mine = generation
        let verifier = try Self.randomString(), state = try Self.randomString()

        let callback = try await openSignIn(Self.authorizeURL(clientID: clientID, verifier: verifier, state: state))
        let code = try Self.code(from: callback, state: state)
        guard mine == generation else { throw CancellationError() }
        let reply = try await tokenRequest([
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", Self.redirectURI),
            ("client_id", clientID), ("code_verifier", verifier)])
        guard mine == generation else { throw CancellationError() }
        guard let refresh = reply.refresh else { throw AppError(message: "Spotify didn't return a complete sign-in. Please try again.") }
        try store.save(refresh)
        refreshTask?.cancel()
        refreshTask = nil
        generation += 1
        refreshToken = refresh
        access = (reply.access, reply.expires)
    }

    func signOut() {
        generation += 1
        webSession?.cancel()
        refreshTask?.cancel()
        refreshTask = nil
        access = nil
        refreshToken = nil
        store.clear()
    }

    func accessToken() async throws -> String {
        if let access, access.expires.timeIntervalSinceNow > 60 { return access.token }
        if let refreshTask { return try await refreshTask.value }
        guard let refreshToken else { throw AppError(message: "Please sign in to Spotify.") }
        let mine = generation
        let task = Task { () throws -> String in
            defer { if mine == generation { refreshTask = nil } }
            return try await refresh(with: refreshToken, generation: mine)
        }
        refreshTask = task
        return try await task.value
    }

    /// Drops an access token Spotify rejected, unless a newer one has already replaced it.
    func reject(_ token: String) {
        if access?.token == token { access = nil }
    }

    private func refresh(with token: String, generation mine: Int) async throws -> String {
        let reply: TokenReply
        do {
            reply = try await tokenRequest([("grant_type", "refresh_token"), ("refresh_token", token),
                                            ("client_id", Prefs.spotifyClientID)])
        } catch is InvalidGrant {
            guard mine == generation else { throw CancellationError() }
            signOut()
            throw AppError(message: "Your Spotify sign-in expired. Please sign in again.")
        }
        guard mine == generation else { throw CancellationError() }
        access = (reply.access, reply.expires)
        if let rotated = reply.refresh, rotated != token {
            refreshToken = rotated      // the old one may already be dead, so keep this even if saving fails
            try store.save(rotated)
        }
        return reply.access
    }

    // MARK: token endpoint

    private struct InvalidGrant: LocalizedError {
        var errorDescription: String? { "Spotify rejected the sign-in. Please try again." }
    }
    private struct TokenReply { let access: String, refresh: String?, expires: Date }

    private func tokenRequest(_ form: [(String, String)]) async throws -> TokenReply {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncode(form).utf8)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = JSON(data)
        guard status == 200 else {
            switch json["error"].string {
            case "invalid_grant": throw InvalidGrant()
            case "invalid_client": throw AppError(message: "Spotify doesn't recognise this client ID. Check it in Settings.")
            default: throw AppError(message: "Spotify sign-in is unavailable right now (error \(status)). Try again shortly.")
            }
        }
        guard let token = json["access_token"].string else {
            throw AppError(message: "Spotify sent an unexpected sign-in reply. Please try again.")
        }
        return TokenReply(access: token, refresh: json["refresh_token"].string,
                          expires: Date().addingTimeInterval(Double(json["expires_in"].int ?? 3600)))
    }

    // MARK: browser step

    private func openSignIn(_ url: URL) async throws -> URL {
        defer { webSession = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            // @Sendable: the system may call this off the main thread.
            let web = ASWebAuthenticationSession(url: url, callbackURLScheme: "lowkey-player") { @Sendable callback, error in
                if let callback { once.finish(.success(callback)) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { once.finish(.failure(CancellationError())) }
                else { once.finish(.failure(error ?? CancellationError())) }
            }
            web.presentationContextProvider = anchor
            webSession = web
            if !web.start() { once.finish(.failure(AppError(message: "Couldn't open the Spotify sign-in window."))) }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        init(_ c: CheckedContinuation<URL, Error>) { continuation = c }
        func finish(_ result: Result<URL, Error>) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: result)
        }
    }

    private final class AnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated {
                NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.alphaValue > 0 } ?? NSApp.windows.first ?? NSWindow()
            }
        }
    }

    nonisolated static func authorizeURL(clientID: String, verifier: String, state: String) -> URL {
        let query = formEncode([
            ("client_id", clientID), ("response_type", "code"), ("redirect_uri", redirectURI), ("scope", scopes),
            ("state", state), ("code_challenge_method", "S256"), ("code_challenge", challenge(for: verifier))])
        return URL(string: "https://accounts.spotify.com/authorize?" + query)!
    }

    nonisolated static func code(from callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.scheme == "lowkey-player", callback.host == "callback", value("state") == state else {
            throw AppError(message: "The sign-in reply didn't match this request. Please try again.")
        }
        if let error = value("error") {
            if error == "access_denied" { throw CancellationError() }
            throw AppError(message: "Spotify couldn't complete the sign-in. Please try again.")
        }
        guard let code = value("code"), !code.isEmpty else {
            throw AppError(message: "Spotify couldn't complete the sign-in. Please try again.")
        }
        return code
    }

    nonisolated static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    nonisolated private static func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw AppError(message: "Couldn't start a secure sign-in.")
        }
        return base64URL(Data(bytes))
    }

    nonisolated private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Web API

@MainActor final class SpotifyAPI {
    private enum Purpose { case general, player, playlist, edit }
    private static let pageSize = 50, listCap = 500

    private let auth: SpotifyAuth
    init(auth: SpotifyAuth) { self.auth = auth }

    func profile() async throws -> (id: String, name: String, picture: URL?) {
        let me = try await get("/me")
        return (me["id"].string ?? "", me["display_name"].string ?? me["id"].string ?? "", Self.artwork(me["images"]))
    }

    /// A playlist in the library, with whose it is.
    struct Owned: Identifiable { let item: Collection, owner: String, shared: Bool; var id: String { item.uri } }
    func playlists() async throws -> [Owned] {
        try await all("/me/playlists") { j in Self.playlist(j).map { Owned(item: $0, owner: j["owner"]["id"].string ?? "", shared: j["collaborative"].bool ?? false) } }
    }

    // MARK: changing playlists
    func add(_ uri: String, to playlist: Collection) async throws {
        try await send("POST", "/playlists/\(percentEncode(playlist.id))/items", body: ["uris": [uri]], purpose: .edit)
    }
    func remove(_ uri: String, from playlist: Collection) async throws {
        try await send("DELETE", "/playlists/\(percentEncode(playlist.id))/items", body: ["items": [["uri": uri]]], purpose: .edit)
    }
    /// Private, until the listener changes it in Spotify.
    func createPlaylist(_ name: String) async throws -> Collection {
        let made = JSON(try await send("POST", "/me/playlists", body: ["name": name, "public": false], purpose: .edit))
        guard let c = Self.playlist(made) else { throw Self.unreadable }
        return c
    }

    // MARK: one song, one artist
    func track(_ id: String) async throws -> Track {
        guard let t = Self.track(try await get("/tracks/\(percentEncode(id))")) else { throw Self.unreadable }
        return t
    }
    func artist(_ id: String) async throws -> Artist {
        let j = try await get("/artists/\(percentEncode(id))")
        guard let name = j["name"].string else { throw Self.unreadable }
        return Artist(id: id, name: name, artworkURL: Self.artwork(j["images"]))
    }
    func addToQueue(_ uri: String, device: String) async throws {
        try await send("POST", "/me/player/queue", [("uri", uri), ("device_id", device)], purpose: .player)
    }
    func savedAlbums() async throws -> [Collection] { try await all("/me/albums") { Self.album($0["album"]) } }

    func likedTracks(offset: Int) async throws -> Page<Track> {
        try await trackPage("/me/tracks", offset: offset) { Self.track($0["track"]) }
    }

    func tracks(in collection: Collection, offset: Int) async throws -> Page<Track> {
        let id = percentEncode(collection.id)
        switch collection.kind {
        case .mix: return Page(items: [], nextOffset: nil)     // held by the app, not by Spotify
        case .album:
            return try await trackPage("/albums/\(id)/tracks", offset: offset) { Self.track($0, from: collection) }
        case .playlist:
            return try await trackPage("/playlists/\(id)/items", offset: offset, purpose: .playlist) { entry in
                if entry["is_local"].bool == true { return nil }
                return Self.track(entry["item"].object != nil ? entry["item"] : entry["track"])
            }
        }
    }

    func search(_ query: String) async throws -> SearchResults {
        let r = try await get("/search", [("q", query), ("type", "track,album,playlist"), ("limit", "10")])
        return SearchResults(tracks: Self.unique(r["tracks"]["items"].array.compactMap { Self.track($0) }),
                             albums: Self.unique(r["albums"]["items"].array.compactMap(Self.album)),
                             playlists: Self.unique(r["playlists"]["items"].array.compactMap(Self.playlist)))
    }

    /// The Spotify version of a chart song: by its recording code, otherwise by name.
    func find(_ s: ChartSong) async throws -> Track? {
        if let code = s.isrc {
            let r = try await get("/search", [("q", "isrc:\(code)"), ("type", "track"), ("limit", "3")])
            if let t = r["tracks"]["items"].array.filter({ $0["is_playable"].bool != false }).compactMap({ Self.track($0) }).first { return t }
        }
        func bare(_ x: String) -> String { Crate.plain(x.components(separatedBy: " [")[0]).replacingOccurrences(of: "\"", with: "") }
        let title = bare(s.title), artist = bare(s.artist)
        guard !title.isEmpty else { return nil }
        let r = try await get("/search", [("q", "track:\"\(title)\" artist:\"\(artist)\""), ("type", "track"), ("limit", "10")])
        return r["tracks"]["items"].array.filter { $0["is_playable"].bool != false }.compactMap { Self.track($0) }
            .filter { t in bare(t.title) == title && (t.artists ?? []).contains { let n = bare($0.name); return n == artist || artist.hasPrefix(n + " & ") } }
            .min { s.seconds > 0 && abs($0.durationMs - s.seconds * 1000) < abs($1.durationMs - s.seconds * 1000) }        // unknown length: Spotify's first
    }

    func play(contextURI: String, trackURI: String?, positionMs: Int = 0, device: String) async throws {
        var body: [String: Any] = ["context_uri": contextURI, "position_ms": positionMs]
        if let trackURI { body["offset"] = ["uri": trackURI] }
        try await send("PUT", "/me/player/play", [("device_id", device)], body: body, purpose: .player)
    }

    func play(uris: [String], from index: Int = 0, positionMs: Int = 0, device: String) async throws {
        try await send("PUT", "/me/player/play", [("device_id", device)], body: ["uris": uris, "offset": ["position": index], "position_ms": positionMs], purpose: .player)
    }

    // MARK: for Lowkey's own mixes
    /// `range`: short_term (about 4 weeks) or long_term.
    func topTracks(_ range: String) async throws -> [Track] {
        Self.unique(try await get("/me/top/tracks", [("time_range", range), ("limit", "50")])["items"].array.compactMap { Self.track($0) })
    }
    func topArtists(_ range: String = "medium_term", limit: Int = 10) async throws -> [Artist] {
        try await get("/me/top/artists", [("time_range", range), ("limit", "\(limit)")])["items"].array.compactMap { j in
            guard let id = j["id"].string, let name = j["name"].string else { return nil }
            return Artist(id: id, name: name, artworkURL: Self.artwork(j["images"]))
        }
    }
    func songs(by a: Artist) async throws -> [Track] {
        let name = a.name.replacingOccurrences(of: "\"", with: "")
        let found = try await get("/search", [("q", "artist:\"\(name)\""), ("type", "track"), ("limit", "10")])["tracks"]["items"].array
        // Search also returns similarly named artists.
        return Self.unique(found.filter { $0["artists"].array.contains { $0["id"].string == a.id } }.compactMap { Self.track($0) })
    }
    func releases(by a: Artist) async throws -> [(date: String, album: Collection)] {
        try await get("/artists/\(percentEncode(a.id))/albums", [("include_groups", "album,single"), ("limit", "10")])["items"].array.compactMap { j in
            Self.album(j).map { (j["release_date"].string ?? "", $0) }
        }
    }
    /// Records by other people that this artist is on: compilations, soundtracks, guest spots.
    func sharedRecords(_ artist: String, offset: Int) async throws -> (items: [Collection], total: Int) {
        let j = try await get("/artists/\(percentEncode(artist))/albums", [("include_groups", "appears_on"), ("limit", "10"), ("offset", "\(offset)")])
        return (j["items"].array.compactMap(Self.album), j["total"].int ?? 0)
    }
    /// Fifty liked songs from a random place in the library.
    func likedSample(avoiding: Set<String>) async throws -> [Track] {
        let total = try await get("/me/tracks", [("limit", "1")])["total"].int ?? 0
        guard total > 0 else { return [] }
        let page = try await rawPage("/me/tracks", offset: Int.random(in: 0...max(0, total - Self.pageSize)))
        return Self.unique(page.items.compactMap { Self.track($0["track"]) }).filter { !avoiding.contains($0.uri) }.shuffled()
    }

    func queue() async throws -> [Track] {
        try await get("/me/player/queue", purpose: .player)["queue"].array.compactMap { Self.track($0) }
    }

    func setShuffle(_ on: Bool, device: String) async throws {
        try await send("PUT", "/me/player/shuffle", [("state", on ? "true" : "false"), ("device_id", device)], purpose: .player)
    }

    func setRepeat(_ mode: Int, device: String) async throws {
        let state = mode == 1 ? "context" : mode == 2 ? "track" : "off"
        try await send("PUT", "/me/player/repeat", [("state", state), ("device_id", device)], purpose: .player)
    }

    func setSaved(_ uri: String, _ saved: Bool) async throws {
        try await send(saved ? "PUT" : "DELETE", "/me/library", [("uris", uri)])
    }

    /// Which of these are in Liked Songs. Spotify takes 40 at a time.
    func saved(among uris: [String]) async throws -> Set<String> {
        var found = Set<String>()
        for start in stride(from: 0, to: uris.count, by: 40) {
            let part = Array(uris[start..<min(start + 40, uris.count)])
            let flags = try await get("/me/library/contains", [("uris", part.joined(separator: ","))]).array
            guard flags.count == part.count else { throw Self.unreadable }
            for (uri, flag) in zip(part, flags) where flag.bool == true { found.insert(uri) }
        }
        return found
    }

    // MARK: paging

    private func rawPage(_ path: String, offset: Int, purpose: Purpose = .general) async throws -> (items: [JSON], next: Int?) {
        let page = try await get(path, [("limit", "\(Self.pageSize)"), ("offset", "\(offset)")], purpose: purpose)
        guard page["items"].isArray else { throw Self.unreadable }
        let items = page["items"].array, end = offset + items.count
        let more = page["total"].int.map { end < $0 } ?? (page["next"].string != nil)
        return (items, more && !items.isEmpty ? end : nil)
    }

    private func trackPage(_ path: String, offset: Int, purpose: Purpose = .general,
                           _ parse: (JSON) -> Track?) async throws -> Page<Track> {
        var result = Page<Track>(items: [], nextOffset: offset)
        // A page can hold nothing playable (all local files, say). Move on, or the list would stop there.
        for _ in 0..<10 {
            guard let start = result.nextOffset, result.items.isEmpty else { break }
            let page = try await rawPage(path, offset: start, purpose: purpose)
            result = Page(items: Self.unique(page.items.compactMap(parse)), nextOffset: page.next)
        }
        return result
    }

    private func all<T: Identifiable>(_ path: String, _ parse: (JSON) -> T?) async throws -> [T] {
        var found: [T] = [], offset: Int? = 0
        while let start = offset, start < Self.listCap {
            let page = try await rawPage(path, offset: start)
            found += page.items.compactMap(parse)
            offset = page.next
        }
        return Self.unique(found)
    }

    /// SwiftUI lists need distinct ids.
    private static func unique<T: Identifiable>(_ items: [T]) -> [T] {
        var seen = Set<T.ID>()
        return items.filter { seen.insert($0.id).inserted }
    }

    // MARK: parsing

    private static func track(_ j: JSON, from album: Collection? = nil) -> Track? {
        guard let uri = j["uri"].string, uri.hasPrefix("spotify:track:"), j["is_local"].bool != true,
              let title = j["name"].string else { return nil }
        return Track(uri: uri, title: title, artist: artists(j),
                     album: album?.title ?? j["album"]["name"].string ?? "",
                     durationMs: j["duration_ms"].int ?? 0,
                     artworkURL: album != nil ? album?.artworkURL : artwork(j["album"]["images"]),
                     albumID: album?.id ?? j["album"]["id"].string,
                     artists: j["artists"].array.compactMap { a in a["id"].string.flatMap { id in a["name"].string.map { ArtistRef(id: id, name: $0) } } })
    }

    private static func playlist(_ j: JSON) -> Collection? {
        guard let id = j["id"].string, let title = j["name"].string else { return nil }
        let count = j["items"]["total"].int ?? j["tracks"]["total"].int
        return Collection(id: id, uri: j["uri"].string ?? "spotify:playlist:\(id)", kind: .playlist, title: title,
                          subtitle: count.map { $0 == 1 ? "1 song" : "\($0) songs" } ?? j["owner"]["display_name"].string ?? "",
                          artworkURL: artwork(j["images"]))
    }

    private static func album(_ j: JSON) -> Collection? {
        guard let id = j["id"].string, let title = j["name"].string else { return nil }
        return Collection(id: id, uri: j["uri"].string ?? "spotify:album:\(id)", kind: .album, title: title,
                          subtitle: artists(j), artworkURL: artwork(j["images"]))
    }

    private static func artists(_ j: JSON) -> String {
        j["artists"].array.compactMap { $0["name"].string }.joined(separator: ", ")
    }

    /// The smallest image at least 300px wide, else the largest known, else the first.
    private static func artwork(_ images: JSON) -> URL? {
        let all = images.array.compactMap { i in i["url"].string.flatMap(URL.init(string:)).map { (url: $0, width: i["width"].int ?? 0) } }
        let big = all.filter { $0.width >= 300 }.min { $0.width < $1.width }
        return (big ?? all.filter { $0.width > 0 }.max { $0.width < $1.width } ?? all.first)?.url
    }

    // MARK: requests

    private static let unreadable = AppError(message: "Spotify sent a reply this app couldn't read.")

    private func get(_ path: String, _ query: [(String, String)] = [], purpose: Purpose = .general) async throws -> JSON {
        let json = JSON(try await send("GET", path, query, purpose: purpose))
        guard json.object != nil || json.isArray else { throw Self.unreadable }
        return json
    }

    /// Seconds between tries when Spotify's servers fail, which often lasts only a moment.
    nonisolated(unsafe) static var pauses = [0.7, 2, 5]
    @discardableResult
    private func send(_ method: String, _ path: String, _ query: [(String, String)] = [], body: [String: Any]? = nil,
                      purpose: Purpose = .general) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.spotify.com/v1" + path + (query.isEmpty ? "" : "?" + formEncode(query)))!)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if method != "GET" {
            request.httpBody = Data()       // sends Content-Length: 0
        }
        var retried = false, pauses = method == "POST" ? [] : Self.pauses[...]        // a repeated POST could add a song twice
        while true {
            let token = try await auth.accessToken()
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (data, response) = try await auth.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Self.unreadable }
            if (200..<300).contains(http.statusCode) { return data }
            if http.statusCode == 401, !retried {
                retried = true
                auth.reject(token)
                continue
            }
            if (500..<600).contains(http.statusCode), let wait = pauses.popFirst() {
                try await Task.sleep(nanoseconds: UInt64(wait * 1e9)); continue
            }
            throw Self.failure(http, JSON(data)["error"], purpose)
        }
    }

    private static func failure(_ http: HTTPURLResponse, _ error: JSON, _ purpose: Purpose) -> AppError {
        switch (http.statusCode, purpose) {
        case (401, _):
            return AppError(message: "Spotify didn't accept your sign-in. Try signing out and back in.")
        case (403, .playlist):
            return AppError(message: "Spotify won't share this playlist's songs. It may only allow playlists you own or collaborate on, or your account may not be on the Spotify app's user list.")
        case (403, .edit) where error["message"].string?.localizedCaseInsensitiveContains("scope") == true:
            return AppError(message: "Lowkey doesn't have permission to change your playlists yet. Sign out in Settings, then sign in again.")
        case (403, .edit):
            return AppError(message: "Spotify didn't allow that change. You can only change playlists you own or collaborate on.")
        case (403, _):
            return AppError(message: "Spotify refused this. It needs a Premium account, and your account must be on the Spotify app's user list.")
        case (404, .player):
            return AppError(message: "Spotify lost track of the player. Try again in a moment.", lostPlayer: true)
        case (404, .playlist):
            return AppError(message: "Spotify doesn't make this playlist available to other apps.")
        case (429, _):
            let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init).map(describe) ?? "a while"
            return AppError(message: error["reason"].string == "QUOTA_EXCEEDED"
                ? "This app has used up its Spotify request quota. Try again in \(wait)."
                : "Spotify is limiting requests. Try again in \(wait).")
        case (500..<600, _):
            return AppError(message: "Spotify's servers are having trouble (error \(http.statusCode)). Try again in a few minutes.", outage: true)
        default:
            return AppError(message: "Spotify couldn't do that (error \(http.statusCode)). Try again shortly.")
        }
    }

    private static func describe(_ seconds: Int) -> String {
        if seconds < 120 { return "\(seconds) second\(seconds == 1 ? "" : "s")" }
        if seconds < 7200 { return "\((seconds + 59) / 60) minutes" }
        return "\((seconds + 3599) / 3600) hours"
    }
}

// MARK: - Helpers

/// Forgiving JSON access: anything missing, null or of the wrong type reads as nil or empty.
private struct JSON {
    let raw: Any?
    init(_ data: Data) { raw = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
    private init(raw: Any?) { self.raw = raw }
    subscript(key: String) -> JSON { JSON(raw: object?[key]) }
    var object: [String: Any]? { raw as? [String: Any] }
    var isArray: Bool { raw is [Any] }
    var array: [JSON] { (raw as? [Any] ?? []).map { JSON(raw: $0) } }
    var string: String? { raw as? String }
    var int: Int? { (raw as? NSNumber)?.intValue }
    var bool: Bool? { raw as? Bool }
}

private let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

private func percentEncode(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
}

private func formEncode(_ pairs: [(String, String)]) -> String {
    pairs.map { percentEncode($0.0) + "=" + percentEncode($0.1) }.joined(separator: "&")
}
