import Foundation

@MainActor final class AppModel: ObservableObject {
    @Published var signedIn = false
    @Published var busy = false
    @Published var error: String?
    @Published var userName = ""
    @Published private(set) var userPicture: URL?
    @Published private(set) var screen: Screen = .home
    @Published private(set) var canGoBack = false
    @Published var recents = Prefs.recents
    @Published private(set) var pins = Prefs.pins
    @Published private(set) var picks: HomePicks?
    enum PicksState { case idle, loading, failed }
    @Published private(set) var picksState = PicksState.idle
    @Published var queue: [Track] = []            // what plays next; refreshed while the queue panel is open
    @Published var queueOpen = false { didSet { if queueOpen { refreshQueue() } } }
    @Published private(set) var playingCollection: Collection?
    @Published var playlists: [Collection] = []
    @Published var albums: [Collection] = []
    enum LibraryState { case loading, loaded, failed }
    @Published private(set) var library = LibraryState.loading
    @Published var tracks: [Track] = []          // tracks of the current liked/collection screen
    @Published var results = SearchResults()
    @Published var savedURIs: Set<String> = []
    @Published var now: NowPlaying?
    @Published var playerReady = false
    let volume = VolumeState()
    @Published var discordStatus = "Off"

    let demo: Bool
    let auth: SpotifyAuth
    lazy var api = SpotifyAPI(auth: auth)
    let discord = DiscordPresence()
    let local: LocalLibrary
    let localPlayer: LocalPlayer, audio: AudioPrefs
    private let fader = Fader()
    let host = Host()
    private let speaker = Speaker()
    let eleven: ElevenLabs
    /// Local songs play even while Spotify's player is starting or offline.
    var canControl: Bool { playerReady || localPlayer.active }
    private var checked = Set<String>()           // songs whose heart is known
    private var engine: PlayerEngine?
    private var history: [Screen] = []
    private var nextOffset: Int?
    private var loadTask: Task<Void, Never>?
    private var loadingMore = false
    private var starting: Task<Void, Never>?

    init(demo: Bool = false) {
        self.demo = demo
        eleven = ElevenLabs(store: demo ? MemoryTokenStore() : ElevenLabs.keychain, file: demo ? nil : ElevenLabs.envFile)
        auth = demo ? SpotifyAuth(session: SpotifyAuth.makeSession(), store: MemoryTokenStore()) : SpotifyAuth()
        local = LocalLibrary(keep: !demo)
        audio = AudioPrefs(keep: !demo)
        localPlayer = LocalPlayer(volume: Prefs.volume, audio: audio)
        fader.seconds = { [weak self] in self?.audio.fade ?? 0 }
        fader.apply = { [weak self] g in guard let self else { return }; engine?.setVolume(volume.value * g); localPlayer.setGain(g) }
        audio.changed = { [weak self] in guard let self else { return }; localPlayer.retune(); fader.update(now) }
        localPlayer.onError = { [weak self] in self?.error = $0 }
        localPlayer.onState = { [weak self] in
            guard let self else { return }
            now = $0; queue = localPlayer.upNext; discord.update($0); fader.update($0)
        }
        host.mixes = { [weak self] in self?.picks?.mixes ?? [] }
        host.pause = { [weak self] in self?.engine?.pause() }
        speaker.eleven = eleven
        if !demo { Speaker.tidy() }
        host.say = { [weak self] in guard let self, !self.demo else { return }; await speaker.say($0, volume: hostVolume) }
        host.prepare = { [weak self] line, urgent in guard let self, !self.demo else { return }; await speaker.prepare(line, urgent: urgent) }
        host.begin = { [weak self] list in
            guard let self else { return }
            if demo { now = NowPlaying(track: list[0], paused: false, positionMs: 0, stamp: Date(), shuffle: false, repeatMode: 0); return }
            guard let device = engine?.deviceID else { error = "Spotify's player isn't ready, so the host stopped."; stopHost(); return }
            let old = now?.track.uri
            playingCollection = nil; engine?.activate(); playList(list.map(\.uri), device: device); makeSureItPlays(list, old: old, device: device)
        }
        discord.onStatus = { [weak self] s in Task { @MainActor in self?.discordStatus = s } }
        if demo { loadDemo(); return }
        discord.configure(clientID: Prefs.discordClientID)
        if auth.hasSession { signedIn = true; start() }
    }

    // MARK: session
    func signIn(clientID: String) {
        Prefs.spotifyClientID = clientID
        busy = true; error = nil
        Task {
            defer { busy = false }
            do { try await auth.signIn(clientID: Prefs.spotifyClientID); signedIn = true; start() }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }

    func signOut() {
        stopHost(); localPlayer.stop(); checked = []
        loadTask?.cancel(); engine?.stop(); engine = nil; discord.update(nil); auth.signOut()
        signedIn = false; busy = false; playerReady = false; now = nil; userName = ""; userPicture = nil
        playlists = []; albums = []; tracks = []; results = .init(); savedURIs = []; queue = []; queueOpen = false; recents = []; if !demo { Prefs.recents = [] }; playingCollection = nil
        picks = nil; picksState = .idle; if !demo { HomePicks.forget() }
        history = []; canGoBack = false; screen = .home
    }

    func setDiscordClientID(_ id: String) {
        Prefs.discordClientID = id
        discord.configure(clientID: Prefs.discordClientID); discord.update(now)
    }

    private func start() {
        let e = PlayerEngine(auth: auth, volume: volume.value)
        e.onReady = { [weak self] in self?.playerReady = $0 }
        e.onError = { [weak self] in self?.error = $0 }
        e.onState = { [weak self] in self?.stateChanged($0) }
        engine = e
        perform { [self] in (userName, userPicture) = try await api.profile() }
        loadLibrary()
        loadScreen()
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !demo else { return }
        Task { do { try await work() } catch is CancellationError {} catch { report(error) } }
    }

    private func report(_ e: Error) {
        if (e as? URLError)?.code == .cancelled { return }
        error = e.localizedDescription
        if signedIn && !auth.hasSession { signOut(); error = e.localizedDescription }
    }

    // MARK: browsing
    func loadLibrary() {
        library = .loading
        perform { [self] in
            do {
                async let p = api.playlists(), a = api.savedAlbums()
                (playlists, albums) = try await (p, a); library = .loaded
                loadPicks()
            } catch { library = .failed; throw error }
        }
    }
    /// Shows the saved suggestions at once and makes new ones when they are half a day old.
    func loadPicks(fresh: Bool = false) {
        guard !demo, signedIn, picksState != .loading else { return }
        if picks == nil { picks = HomePicks.cached(); checkHearts(picks?.topSongs ?? []) }
        if !fresh, let p = picks, Date().timeIntervalSince(p.made) < HomePicks.maxAge { return }
        picksState = .loading
        Task {
            do {
                let p = try await HomePicks.make(api: api, saved: Set(albums.map(\.uri)))
                guard signedIn else { return }
                picks = p; p.store(); picksState = .idle; checkHearts(p.topSongs)
            } catch { if signedIn { picksState = .failed; if fresh { report(error) } } }
        }
    }
    private func mixTracks(_ c: Collection) -> [Track] { picks?.mixes.first { $0.cover.uri == c.uri }?.tracks ?? [] }

    // MARK: pins
    var pinned: [Collection] {
        let all = Dictionary((playlists + albums).map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
        return pins.compactMap { all[$0] }
    }
    /// Only things in the library can be pinned, so a pin never points at nothing.
    func canPin(_ c: Collection) -> Bool { playlists.contains { $0.uri == c.uri } || albums.contains { $0.uri == c.uri } }
    func isPinned(_ c: Collection) -> Bool { pins.contains(c.uri) }
    func togglePin(_ c: Collection) {
        if isPinned(c) { pins.removeAll { $0 == c.uri } } else if canPin(c) { pins.append(c.uri) }
        if !demo { Prefs.pins = pins }
    }
    func movePin(_ c: Collection, by step: Int) {
        let shown = pinned.map(\.uri)
        guard let i = shown.firstIndex(of: c.uri), shown.indices.contains(i + step),
              let a = pins.firstIndex(of: shown[i]), let b = pins.firstIndex(of: shown[i + step]) else { return }
        pins.swapAt(a, b)
        if !demo { Prefs.pins = pins }
    }

    func open(_ s: Screen) {
        guard s != screen else { return }
        if s == .home { loadPicks() }
        history.append(screen); if history.count > 30 { history.removeFirst() }
        canGoBack = true; screen = s; loadScreen()
    }
    func goBack() {
        guard let s = history.popLast() else { return }
        canGoBack = !history.isEmpty; screen = s; loadScreen()
    }
    func reload() { loadScreen() }

    private func fetch(_ s: Screen, offset: Int) async throws -> Page<Track>? {
        switch s {
        case .liked: return try await api.likedTracks(offset: offset)
        case .collection(let c): return try await api.tracks(in: c, offset: offset)
        default: return nil
        }
    }

    private func loadScreen() {
        guard !demo, signedIn else { return }
        loadTask?.cancel(); tracks = []; nextOffset = nil; busy = false
        let s = screen
        if case .collection(let c) = s, c.kind == .mix { tracks = mixTracks(c); checkHearts(tracks); return }
        switch s { case .liked, .collection: busy = true; default: return }
        loadTask = Task {
            do {
                let page = try await fetch(s, offset: 0)
                guard !Task.isCancelled else { return }
                tracks = page?.items ?? []; nextOffset = page?.nextOffset
                if s == .liked { savedURIs.formUnion(tracks.map(\.uri)); checked.formUnion(tracks.map(\.uri)) } else { checkHearts(tracks) }
            } catch { if !Task.isCancelled { report(error) } }
            if !Task.isCancelled { busy = false }
        }
    }

    /// Call when the last row appears.
    func loadMore() {
        guard !loadingMore, let offset = nextOffset else { return }
        loadingMore = true
        let s = screen
        perform { [self] in
            defer { loadingMore = false }
            var from = offset
            // A page can repeat songs already shown. Keep going until something new appears, or the list would stop there.
            while true {
                let page = try await fetch(s, offset: from)
                guard s == screen, nextOffset == from, let page else { return }
                let known = Set(tracks.map(\.uri)), new = page.items.filter { !known.contains($0.uri) }
                nextOffset = page.nextOffset; tracks += new
                if s == .liked { savedURIs.formUnion(new.map(\.uri)); checked.formUnion(new.map(\.uri)) } else { checkHearts(new) }
                guard new.isEmpty, let next = nextOffset else { return }
                from = next
            }
        }
    }

    func search(_ query: String) {
        guard !demo else { return }
        loadTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = .init(); return }
        loadTask = Task {
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
                let r = try await api.search(q)
                if !Task.isCancelled { results = r; checkHearts(r.tracks) }
            } catch { if !Task.isCancelled { report(error) } }
        }
    }

    /// Finds out which of these are liked, once per song.
    private func checkHearts(_ list: [Track]) {
        var seen = Set<String>()
        let uris = list.map(\.uri).filter { $0.hasPrefix("spotify:track:") && !checked.contains($0) && seen.insert($0).inserted }
        guard !demo, !uris.isEmpty else { return }
        checked.formUnion(uris)
        Task {
            do { savedURIs.formUnion(try await api.saved(among: uris)) }
            catch { checked.subtract(uris); report(error) }      // asked again next time the songs are shown
        }
    }

    // MARK: host
    func startHost() {
        guard demo || engine?.deviceID != nil else { error = "The player is still starting. Try again in a moment."; return }
        localPlayer.stop(); engine?.activate(); playingCollection = nil
        if !demo, let n = now, n.repeatMode != 0, let d = engine?.deviceID { perform { [self] in try await api.setRepeat(0, device: d) } }
        if !host.start() { error = "Your host needs some listening history first. Try again once your mixes appear on Home." }
    }
    func stopHost() { host.stop(); speaker.hush(); starting?.cancel() }
    private func makeSureItPlays(_ list: [Track], old: String?, device: String) {
        starting?.cancel()
        StartLog.add("set handed to Spotify")
        let watch = StartWatch(look: { [weak self] in await self?.engine?.snapshot() }, resume: { [weak self] in self?.engine?.resume() }, toggle: { [weak self] in self?.engine?.toggle() },
                               resend: { [weak self] in self?.playList(list.map(\.uri), device: device) },
                               wanted: { [weak self] in self.map { $0.host.active && !$0.host.speaking } ?? false }, note: StartLog.add)
        starting = Task { await watch.run(set: list, old: old) }
    }
    func changeSet() { host.nextSet() }
    private var hostVolume: Double { min(1, max(0.25, volume.value) * audio.hostLevel) }
    func sampleVoice() async {
        guard !host.speaking else { return }
        await speaker.say("Hey, it's me. Get comfortable. I'll pick the songs, and tell you what's coming.", volume: hostVolume)
    }

    // MARK: playback
    func playLocal(_ list: [Track], shuffled: Bool) {
        guard let t = shuffled ? list.randomElement() : list.first else { return }
        startLocal(t, from: list, shuffled: shuffled)
    }
    private func startLocal(_ t: Track, from list: [Track], shuffled: Bool? = nil) {
        stopHost(); engine?.pause(); playingCollection = nil
        localPlayer.play(t, from: list.filter(\.isLocal), shuffled: shuffled)
    }
    /// `list` is the visible list the track was picked from.
    func play(_ track: Track, from list: [Track]) {
        if track.isLocal { startLocal(track, from: list); return }
        stopHost()
        if demo { now = NowPlaying(track: track, paused: false, positionMs: 0, stamp: Date(), shuffle: false, repeatMode: 0); return }
        guard let device = engine?.deviceID else { error = "The player is still starting. Try again in a moment."; return }
        engine?.activate()
        if case .collection(let c) = screen { noteRecent(c) } else { playingCollection = nil }
        if case .collection(let c) = screen, c.kind != .mix {
            localPlayer.stop()
            perform { [self] in try await api.play(contextURI: c.uri, trackURI: track.uri, device: device) }
        } else {
            let i = list.firstIndex(of: track) ?? 0
            let uris = list[i...].prefix(100).map(\.uri)
            playList(Array(uris), device: device)
        }
    }
    /// Plays exactly this order. Shuffled lists arrive already shuffled.
    private func playList(_ uris: [String], device: String) {
        localPlayer.stop()
        perform { [self] in
            if now?.shuffle == true { try await api.setShuffle(false, device: device) }
            try await api.play(uris: uris, device: device)
        }
    }
    /// Plays a whole playlist or album from anywhere, such as a cover's play button.
    func play(_ c: Collection, shuffled: Bool = false) {
        stopHost(); noteRecent(c)
        if demo { if let t = shuffled ? tracks.randomElement() : tracks.first { play(t, from: tracks); playingCollection = c }; return }
        guard let device = engine?.deviceID else { error = "The player is still starting. Try again in a moment."; return }
        engine?.activate()
        if c.kind == .mix {
            let uris = (shuffled ? mixTracks(c).shuffled() : mixTracks(c)).map(\.uri)
            guard !uris.isEmpty else { return }
            playList(uris, device: device)
            return
        }
        localPlayer.stop()
        perform { [self] in
            if shuffled || now?.shuffle == true { try await api.setShuffle(shuffled, device: device) }
            try await api.play(contextURI: c.uri, trackURI: nil, device: device)
        }
    }
    /// Plays the loaded Liked Songs.
    func playLiked(shuffled: Bool = false) {
        let list = shuffled ? tracks.shuffled() : tracks
        if let first = list.first { play(first, from: list) }
    }
    private func noteRecent(_ c: Collection) {
        playingCollection = c
        guard c.kind != .mix else { return }       // mixes change, so they aren't kept as recents
        recents = Array(([c] + recents.filter { $0.uri != c.uri }).prefix(12))
        if !demo { Prefs.recents = recents }
    }
    func refreshQueue() {
        if localPlayer.active { queue = localPlayer.upNext; return }
        guard !demo, queueOpen, now != nil else { return }
        perform { [self] in queue = try await api.queue() }
    }
    func togglePlay() {
        starting?.cancel()                              // the listener's own choice wins
        if host.speaking, speaker.talking { speaker.hush(); return }      // skips the talking
        if localPlayer.active { localPlayer.toggle(); return }
        if demo { now?.positionMs = now?.position(at: Date()) ?? 0; now?.stamp = Date(); now?.paused.toggle(); return }
        engine?.toggle()
    }
    func next() {
        if localPlayer.active { localPlayer.next() } else if host.speaking, speaker.talking { speaker.hush() } else if host.onLastSong { host.nextSet() } else { engine?.next() }
    }
    func previous() { if localPlayer.active { localPlayer.previous() } else { engine?.previous() } }
    func seek(toMs ms: Int) {
        if localPlayer.active { localPlayer.seek(ms); return }
        now?.positionMs = ms; now?.stamp = Date(); fader.update(now); engine?.seek(ms)
    }
    func setVolume(_ v: Double) { volume.value = v; Prefs.volume = v; engine?.setVolume(v * fader.gain); localPlayer.setVolume(v) }
    func toggleShuffle() {
        if localPlayer.active { localPlayer.toggleShuffle(); return }
        if demo { now?.shuffle.toggle(); return }
        guard let n = now, let d = engine?.deviceID else { return }
        perform { [self] in try await api.setShuffle(!n.shuffle, device: d) }
    }
    func cycleRepeat() {
        if localPlayer.active { localPlayer.cycleRepeat(); return }
        if demo { now?.repeatMode = ((now?.repeatMode ?? 0) + 1) % 3; return }
        guard let n = now, let d = engine?.deviceID else { return }
        perform { [self] in try await api.setRepeat((n.repeatMode + 1) % 3, device: d) }
    }
    func toggleSaved(_ track: Track) {
        guard !track.isLocal else { return }
        let save = !savedURIs.contains(track.uri)
        if demo { if save { savedURIs.insert(track.uri) } else { savedURIs.remove(track.uri) }; return }
        perform { [self] in
            try await api.setSaved(track.uri, save)
            if save { savedURIs.insert(track.uri) } else { savedURIs.remove(track.uri) }
        }
    }

    private func stateChanged(_ n: NowPlaying?) {
        if localPlayer.active {
            // Late news from Spotify about being paused. If it really is playing, it was started from another device.
            guard let n, !n.paused, Date().timeIntervalSince(localPlayer.started) > 4 else { return }
            localPlayer.stop()
        }
        let changed = n?.track.uri != now?.track.uri
        now = n; fader.update(n)
        if !host.speaking { discord.update(n) }
        host.observe(n)
        if changed { refreshQueue() }
        if changed, let uri = n?.track.uri {
            perform { [self] in
                checked.insert(uri)
                if try await api.saved(among: [uri]).contains(uri) { savedURIs.insert(uri) } else { savedURIs.remove(uri) }
            }
        }
    }

    // MARK: demo (sample data, no account or network)
    private func loadDemo() {
        let names = [("Paper Lanterns","Ona Vale"),("Low Tide","The Quiet Hours"),("Halfway Home","Mirek Sol"),("Copper Wire","Junia Park"),("Night Bus","Ona Vale"),("Slow Orbit","Field Notes"),("Glasshouse","Tamsin Reed"),("Northbound","Mirek Sol"),("Soft Static","Junia Park"),("Last Ferry","The Quiet Hours")]
        tracks = names.enumerated().map { i, n in Track(uri: "demo:\(i)", title: n.0, artist: n.1, album: "Sample Album \(i % 3 + 1)", durationMs: 170_000 + i * 11_000, artworkURL: nil) }
        playlists = ["Ranked Grind","Late Night Drive","Focus","Sunday Morning"].enumerated().map { Collection(id: "\($0)", uri: "demo:p\($0)", kind: .playlist, title: $1, subtitle: "\(20 + $0 * 7) songs", artworkURL: nil) }
        albums = ["Sample Album 1","Sample Album 2"].enumerated().map { Collection(id: "a\($0)", uri: "demo:a\($0)", kind: .album, title: $1, subtitle: "Ona Vale", artworkURL: nil) }
        results = SearchResults(tracks: tracks, albums: albums, playlists: playlists)
        queue = Array(tracks.dropFirst()); recents = [playlists[1], albums[0], playlists[0]]
        func mix(_ id: String, _ t: String, _ s: String) -> Mix { Mix(cover: Collection(id: id, uri: "lowkey:mix:\(id)", kind: .mix, title: t, subtitle: s, artworkURL: nil), tracks: tracks.reversed()) }
        func album(_ t: String, _ a: String) -> Collection { Collection(id: t, uri: "demo:n\(t)", kind: .album, title: t, subtitle: a, artworkURL: nil) }
        picks = HomePicks(mixes: [mix("lately", "Lately, a lot", "What you keep coming back to"), mix("b1", "Ona Vale blend", "With Mirek Sol and Junia Park"), mix("b2", "Mirek Sol blend", "With Junia Park and Tamsin Reed"), mix("dusted", "Dusted off", "Liked songs you may have missed"), mix("years", "Through the years", "Your all-time favourites")],
                          topSongs: Array(tracks.prefix(8)), latest: [album("Harbour Lights", "Ona Vale"), album("Second Winter", "Mirek Sol"), album("Loose Change", "Junia Park"), album("Tin Roof", "Tamsin Reed")],
                          explore: [album("Early Rooms", "Junia Park"), album("Field Days", "Field Notes"), album("Undertow", "The Quiet Hours")])
        pins = []
        library = .loaded; signedIn = true; playerReady = true; userName = "Demo"; savedURIs = [tracks[0].uri, tracks[3].uri]
        now = NowPlaying(track: tracks[0], paused: false, positionMs: 48_000, stamp: Date(), shuffle: true, repeatMode: 0)
    }
}
