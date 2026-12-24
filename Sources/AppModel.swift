import AppKit
import Foundation

@MainActor final class AppModel: ObservableObject {
    @Published var signedIn = false
    @Published var busy = false
    @Published var error: String?
    @Published private(set) var notice: String?            // a short confirmation that goes away by itself
    @Published var sidebarFolded = Prefs.sidebarFolded { didSet { if !demo { Prefs.sidebarFolded = sidebarFolded } } }
    @Published var folders = Prefs.folders { didSet { if !demo { Prefs.folders = folders } } }
    /// The folder being made or changed.
    @Published var editingFolder: PlaylistFolder?
    let charts: ChartStore, similar = ChartStore(keep: false)
    /// Light instead of dark. The whole app follows, sheets and menus included.
    @Published var light = Prefs.light { didSet { if light != oldValue { Prefs.light = light; dress() } } }
    func dress() { NSApp.appearance = NSAppearance(named: light ? .aqua : .darkAqua) }
    var similarSongs = SimilarSongs()
    private var chartStart: Task<Void, Never>?
    /// The song waiting for a new playlist's name.
    @Published var naming: Track?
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
    @Published var lyricsOpen = false { didSet { if lyricsOpen { loadLyrics() } } }
    let lyrics = LyricsStore()
    @Published var playlists: [Collection] = []
    @Published var albums: [Collection] = []
    enum LibraryState { case loading, loaded, failed }
    @Published private(set) var library = LibraryState.loading
    @Published var tracks: [Track] = []          // tracks of the current liked/collection screen
    @Published var results = SearchResults()
    @Published var savedURIs: Set<String> = []
    @Published var now: NowPlaying? { didSet { if lyricsOpen, now?.track.uri != oldValue?.track.uri { loadLyrics() } } }
    @Published var playerReady = false
    let volume = VolumeState()
    @Published var discordStatus = "Off"

    let demo: Bool
    let auth: SpotifyAuth
    lazy var api = SpotifyAPI(auth: auth)
    let discord = DiscordPresence()
    let local: LocalLibrary
    let localPlayer: LocalPlayer, audio: AudioPrefs
    let stations: StationStore, radio: RadioPlayer
    /// The song on the radio, when Spotify has it too.
    @Published private(set) var radioSong: Track?
    var streamCounts = StreamCounts()
    private var matching: Task<Void, Never>?
    private let fader = Fader()
    let host = Host()
    private let crate: Crate, programme: Programme
    private var filling: Task<Void, Never>?
    private let speaker = Speaker()
    let eleven: ElevenLabs
    /// Local songs play even while Spotify's player is starting or offline.
    var canControl: Bool { playerReady || resting != nil || localPlayer.active || radio.active }
    private var userID = "", owners: [String: (owner: String, shared: Bool)] = [:]
    private var noticeEnds: Task<Void, Never>?
    private var checked = Set<String>()           // songs whose heart is known
    private var engine: PlayerEngine?
    private var history: [Screen] = []
    private var nextOffset: Int?
    private var loadTask: Task<Void, Never>?
    private var loadingMore = false
    private var starting: Task<Void, Never>?
    /// Set while the player only shows where you left off.
    @Published private(set) var resting: Place?
    private var place: Place?, source: Place.Source?
    private var turn = 0, picking = false, asleep = false, asleepSince = Date.distantPast
    private var saver: Task<Void, Never>?, checkup: Task<Void, Never>?

    init(demo: Bool = false) {
        self.demo = demo
        eleven = ElevenLabs(store: demo ? MemoryTokenStore() : ElevenLabs.keychain, file: demo ? nil : ElevenLabs.envFile)
        auth = demo ? SpotifyAuth(session: SpotifyAuth.makeSession(), store: MemoryTokenStore()) : SpotifyAuth()
        local = LocalLibrary(keep: !demo)
        audio = AudioPrefs(keep: !demo)
        charts = ChartStore(keep: !demo)
        crate = Crate(keep: !demo); programme = Programme(crate: crate)
        localPlayer = LocalPlayer(volume: volume.gain, audio: audio)
        stations = StationStore(keep: !demo); radio = RadioPlayer(volume: volume.gain)
        fader.seconds = { [weak self] in self?.audio.fade ?? 0 }
        fader.apply = { [weak self] g in guard let self else { return }; engine?.setVolume(volume.gain * g); localPlayer.setGain(g) }
        audio.changed = { [weak self] in guard let self else { return }; localPlayer.retune(); fader.update(now) }
        localPlayer.onError = { [weak self] in self?.error = $0 }
        localPlayer.onState = { [weak self] in
            guard let self else { return }
            resting = nil; now = $0; queue = localPlayer.upNext; discord.update($0); fader.update($0); remember()
        }
        radio.onError = { [weak self] in self?.error = $0 }
        radio.onState = { [weak self] in self?.showRadio() }
        radio.onSong = { [weak self] in self?.match($0) }
        programme.mixes = { [weak self] in self?.picks?.mixes ?? [] }
        host.ready = { [weak self] in await self?.waitForFinds() }
        host.plan = { [weak self] opening in
            guard let self, let set = programme.next(opening: opening, length: audio.talkEvery == 0 ? 15 : audio.talkEvery) else { return nil }
            return audio.talkEvery == 0 ? DJSet(title: set.title, songs: set.songs, line: "") : set
        }
        audio.talkChanged = { [weak self] in self?.host.replan() }
        host.started = { [weak self] in self?.programme.started($0); self?.fillCrate() }
        host.failed = { [weak self] in self?.error = "Your DJ needs some listening history first. Try again once your mixes appear on Home." }
        host.note = { [weak self] in if self?.demo == false { StartLog.add($0) } }
        host.nudge = { [weak self] in self?.makeSureItPlays($0, old: nil) }
        host.pause = { [weak self] in self?.engine?.pause() }
        speaker.eleven = eleven
        if !demo { Speaker.tidy() }
        host.say = { [weak self] in guard let self, !self.demo else { return }; await speaker.say($0, volume: hostVolume) }
        host.prepare = { [weak self] line, urgent in guard let self, !self.demo else { return }; await speaker.prepare(line, urgent: urgent) }
        host.begin = { [weak self] list in
            guard let self else { return }
            if demo { now = NowPlaying(track: list[0], paused: false, positionMs: 0, stamp: Date(), shuffle: false, repeatMode: 0); return }
            let old = now?.track.uri
            playingCollection = nil; engine?.activate(); playList(list.map(\.uri)); StartLog.add("set handed to Spotify"); makeSureItPlays(list, old: old)
        }
        charts.lookUp = { [weak self] in try await self?.api.find($0) }
        charts.found = { [weak self] in self?.checkHearts($0) }
        similar.lookUp = { [weak self] in try await self?.api.find($0) }
        similar.found = { [weak self] in self?.checkHearts($0) }
        discord.onStatus = { [weak self] s in Task { @MainActor in self?.discordStatus = s } }
        if demo { loadDemo(); return }
        discord.configure(clientID: Prefs.discordClientID)
        let power = NSWorkspace.shared.notificationCenter
        power.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.slept() } }
        power.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.woke() } }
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
        letGo(); libraryRetry?.cancel(); stopHost(); quiet(); checked = []; turn += 1; picking = false; saver?.cancel(); checkup?.cancel(); resting = nil; place = nil; source = nil; if !demo { Place.forget() }
        loadTask?.cancel(); engine?.stop(); engine = nil; discord.update(nil); auth.signOut()
        signedIn = false; busy = false; playerReady = false; now = nil; userName = ""; userPicture = nil; userID = ""; owners = [:]; notice = nil; naming = nil
        playlists = []; albums = []; tracks = []; results = .init(); savedURIs = []; queue = []; queueOpen = false; recents = []; if !demo { Prefs.recents = [] }; playingCollection = nil
        filling?.cancel(); filling = nil; crate.forget(); chartStart?.cancel(); editingFolder = nil; lyricsOpen = false; lyrics.clear()
        picks = nil; picksState = .idle; if !demo { HomePicks.forget() }
        history = []; canGoBack = false; screen = .home
    }

    func setDiscordClientID(_ id: String) {
        Prefs.discordClientID = id
        discord.configure(clientID: Prefs.discordClientID); discord.update(now)
    }

    private func start() {
        let e = PlayerEngine(auth: auth, volume: volume.gain)
        e.onReady = { [weak self] in self?.playerReady = $0 }
        e.onError = { [weak self] in self?.error = $0 }
        e.onState = { [weak self] in self?.stateChanged($0) }
        e.onSilent = { [weak self] in self?.soundFailed() }
        engine = e
        if resting == nil, now == nil, let p = Place.load() { place = p; rest(p); checkHearts([p.track]) }
        saver?.cancel()
        saver = Task { [weak self] in
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 15_000_000_000); if self?.now?.paused == false { self?.remember() } }
        }
        loadProfile()
        loadLibrary()
        loadScreen()
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !demo else { return }
        Task { do { try await work() } catch is CancellationError {} catch { report(error) } }
    }

    private func report(_ e: Error) {
        if (e as? URLError)?.code == .cancelled { return }
        let outage = (e as? AppError)?.outage == true
        if outage, holding != nil { return }            // already told, and being tried again
        error = e.localizedDescription
        if outage { outageNote = error }
        if (e as? AppError)?.lostPlayer == true { engine?.reconnect() }       // ready for the next try
        if signedIn && !auth.hasSession { signOut(); error = e.localizedDescription }
    }

    // MARK: browsing
    private func loadProfile() {
        perform { [self] in
            // When Spotify is down the library says so, and asks for the name again once it loads.
            let me: (id: String, name: String, picture: URL?)
            do { let p = try await api.profile(); me = (p.id, p.name, p.picture) } catch { if (error as? AppError)?.outage == true { return }; throw error }
            userID = me.id; userName = me.name; userPicture = me.picture; if picks != nil { fillCrate() }
        }
    }
    /// If Spotify's servers or the connection are down, it tries again by itself until the library is there.
    func loadLibrary(again: Int = 0) {
        libraryRetry?.cancel()
        if again == 0 { library = .loading }
        perform { [self] in
            do {
                async let p = api.playlists(), a = api.savedAlbums()
                let mine = try await p
                albums = try await a; keep(mine); library = .loaded
                if let outageNote, error == outageNote { error = nil }
                if userID.isEmpty { loadProfile() }          // in case Spotify was down at first
                loadPicks()
            } catch {
                library = .failed
                guard signedIn, error is URLError || (error as? AppError)?.outage == true, (error as? URLError)?.code != .cancelled else { throw error }
                libraryRetry = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(Self.libraryWaits[min(again, Self.libraryWaits.count - 1)] * 1e9))
                    if !Task.isCancelled, let self, signedIn { loadLibrary(again: again + 1) }
                }
                if again == 0 { throw error }
            }
        }
    }
    /// Shows the saved suggestions at once and makes new ones when they are half a day old.
    func loadPicks(fresh: Bool = false) {
        guard !demo, signedIn, picksState != .loading else { return }
        if picks == nil { picks = HomePicks.cached(); checkHearts(picks?.topSongs ?? []) }
        if !fresh, let p = picks, Date().timeIntervalSince(p.made) < HomePicks.maxAge { fillCrate(); return }
        picksState = .loading
        Task {
            do {
                let p = try await HomePicks.make(api: api, saved: Set(albums.map(\.uri)))
                guard signedIn else { return }
                picks = p; p.store(); picksState = .idle; checkHearts(p.topSongs); fillCrate()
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
    func unpin(_ uri: String) { guard pins.contains(uri) else { return }; pins.removeAll { $0 == uri }; if !demo { Prefs.pins = pins } }
    func movePin(_ c: Collection, by step: Int) {
        let shown = pinned.map(\.uri)
        guard let i = shown.firstIndex(of: c.uri), shown.indices.contains(i + step),
              let a = pins.firstIndex(of: shown[i]), let b = pins.firstIndex(of: shown[i + step]) else { return }
        pins.swapAt(a, b)
        if !demo { Prefs.pins = pins }
    }

    /// Between Spotify's updates the position is worked out from the clock. This compares it with the player itself.
    func checkPosition() async {
        guard !demo, !localPlayer.active, !radio.active, let n = now, !n.paused, let engine else { return }
        let t0 = Date(), s = await engine.snapshot(), took = Date().timeIntervalSince(t0), middle = t0.addingTimeInterval(took / 2)
        guard let s, took < 0.5, !s.paused, s.uri == now?.track.uri, now?.stamp == n.stamp else { return }
        let off = s.positionMs - n.position(at: middle)
        guard abs(off) > 60 else { return }
        StartLog.add("position was off by \(off)ms")
        now?.positionMs = s.positionMs; now?.stamp = middle
    }
    private func loadLyrics() { if !demo { lyrics.load(now?.track.isRadio == true ? nil : now?.track) } }
    func open(_ s: Screen) {
        lyricsOpen = false
        guard s != screen else { return }
        if s == .home { loadPicks() }
        history.append(screen); if history.count > 30 { history.removeFirst() }
        canGoBack = true; screen = s; loadScreen()
    }
    func goBack() {
        if lyricsOpen { lyricsOpen = false; return }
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
    func checkHearts(_ list: [Track]) {
        var seen = Set<String>()
        let uris = list.map(\.uri).filter { $0.hasPrefix("spotify:track:") && !checked.contains($0) && seen.insert($0).inserted }
        guard !demo, !uris.isEmpty else { return }
        checked.formUnion(uris)
        Task {
            do { savedURIs.formUnion(try await api.saved(among: uris)) }
            catch { checked.subtract(uris); report(error) }      // asked again next time the songs are shown
        }
    }

    // MARK: song menu
    private func keep(_ list: [SpotifyAPI.Owned]) {
        playlists = list.map(\.item)
        owners = Dictionary(list.map { ($0.item.uri, ($0.owner, $0.shared)) }, uniquingKeysWith: { a, _ in a })
    }
    /// By address, because a playlist's song count can change while it is open.
    func isShowing(_ c: Collection) -> Bool { if case .collection(let open) = screen { return open.uri == c.uri }; return false }
    func canEdit(_ c: Collection) -> Bool {
        guard c.kind == .playlist else { return false }
        if demo { return playlists.contains { $0.uri == c.uri } }
        guard let o = owners[c.uri] else { return false }
        return o.shared || (!userID.isEmpty && o.owner == userID)
    }
    var editablePlaylists: [Collection] { playlists.filter(canEdit) }
    /// The playlist on screen, if songs can be taken out of it.
    var openPlaylist: Collection? { if case .collection(let c) = screen, canEdit(c) { return c }; return nil }

    func tell(_ text: String) {
        noticeEnds?.cancel(); notice = text
        noticeEnds = Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if !Task.isCancelled { notice = nil } }
    }
    func add(_ t: Track, to c: Collection) {
        guard !t.isLocal, !t.isRadio else { return }
        if demo { tell("Added to \(c.title)"); return }
        perform { [self] in
            try await api.add(t.uri, to: c)
            if case .collection(let open) = screen, open.uri == c.uri, nextOffset == nil, !busy, !tracks.contains(where: { $0.uri == t.uri }) { tracks.append(t) }
            tell("Added to \(c.title)")
            if let fresh = try? await api.playlists() { keep(fresh) }        // song counts
        }
    }
    func remove(_ t: Track, from c: Collection) {
        if demo { tracks.removeAll { $0.uri == t.uri }; tell("Removed from \(c.title)"); return }
        perform { [self] in
            try await api.remove(t.uri, from: c)
            if case .collection(let open) = screen, open.uri == c.uri, tracks.contains(where: { $0.uri == t.uri }) {
                tracks.removeAll { $0.uri == t.uri }
                if let n = nextOffset { nextOffset = max(0, n - 1) }         // everything after it moved up one
            }
            tell("Removed from \(c.title)")
            if let fresh = try? await api.playlists() { keep(fresh) }
        }
    }
    func createPlaylist(_ name: String, with t: Track) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if demo { tell("Added to \(name)"); return }
        perform { [self] in
            let c = try await api.createPlaylist(name)
            playlists.insert(c, at: 0); owners[c.uri] = (userID, false)
            try await api.add(t.uri, to: c)
            tell("Added to \(name)")
            if let fresh = try? await api.playlists(), fresh.contains(where: { $0.item.uri == c.uri }) { keep(fresh) }
        }
    }
    func canQueue(_ t: Track) -> Bool { t.isLocal ? localPlayer.active : (now != nil && resting == nil && now?.track.isRadio != true && !localPlayer.active && playerReady) }
    func addToQueue(_ t: Track) {
        guard canQueue(t) else { return }
        if t.isLocal { localPlayer.enqueue(t); tell("Added to queue"); return }
        if demo { queue.insert(t, at: 0); tell("Added to queue"); return }
        guard let device = engine?.deviceID else { return }
        perform { [self] in
            host.guests.insert(t.uri)
            try await api.addToQueue(t.uri, device: device); tell("Added to queue"); refreshQueue()
        }
    }
    func goToAlbum(_ t: Track) {
        func show(_ t: Track, _ id: String) { open(.collection(Collection(id: id, uri: "spotify:album:\(id)", kind: .album, title: t.album, subtitle: t.artist, artworkURL: t.artworkURL))) }
        if let id = t.albumID { show(t, id); return }
        perform { [self] in let full = try await api.track(t.spotifyID); if let id = full.albumID { show(full, id) } }
    }
    func showSimilar(to t: Track) { open(.similar(t)) }
    func loadSimilar(_ t: Track) {
        if demo { similar.show(tracks.filter { $0.uri != t.uri }); return }
        similar.load(t.uri) { [similarSongs] in try await similarSongs.find(t) }
    }
    func goToArtist(_ t: Track, _ a: ArtistRef? = nil) {
        if let a = a ?? t.artists?.first { open(.artist(Artist(id: a.id, name: a.name, artworkURL: nil))); return }
        if t.isUnmatched {          // a chart song that hasn't been found on Spotify yet
            perform { [self] in
                let song = try await api.find(ChartSong(id: "", isrc: nil, title: t.title, artist: t.artist, album: "", seconds: t.durationMs / 1000, art: nil))
                if let a = song?.artists?.first { open(.artist(Artist(id: a.id, name: a.name, artworkURL: nil))) } else { error = "\(t.artist) couldn't be found on Spotify." }
            }
            return
        }
        perform { [self] in if let a = try await api.track(t.spotifyID).artists?.first { open(.artist(Artist(id: a.id, name: a.name, artworkURL: nil))) } }
    }
    /// Streams by song. Empty if the artist isn't covered, nil if the counts can't be reached.
    func streams(of songs: [Track], by a: Artist) async -> [String: Int]? {
        if demo { return Dictionary(songs.enumerated().map { ($1.uri, 184_203_771 / ($0 + 1)) }, uniquingKeysWith: max) }
        guard !songs.isEmpty else { return nil }
        let found: StreamCounts.Totals?
        do { found = try await streamCounts.totals(for: a.id) } catch { return nil }
        guard let t = found else { return [:] }
        return Dictionary(songs.compactMap { s in t.plays(s).map { (s.uri, $0) } }, uniquingKeysWith: max)
    }
    func details(of a: Artist) async throws -> (artist: Artist, songs: [Track], releases: [Collection]) {
        if demo { return (a, tracks.filter { $0.artist == a.name }, albums) }
        async let full = api.artist(a.id), songs = api.songs(by: a), releases = api.releases(by: a)
        let r = try await (full, songs, releases)
        checkHearts(r.1)
        return (r.0, r.1, r.2.sorted { $0.date > $1.date }.map(\.album))
    }

    // MARK: host
    func startHost() {
        quiet(); engine?.activate(); playingCollection = nil
        if !demo, let n = now, n.repeatMode != 0, let d = engine?.deviceID { perform { [self] in try await api.setRepeat(0, device: d) } }
        programme.reset(); host.start()
    }
    /// Looks for more new artists in the background when the DJ is running low.
    private func fillCrate() {
        guard !demo, signedIn, !userID.isEmpty, library == .loaded, filling == nil, crate.low || crate.chartsOld else { return }
        let mine = editablePlaylists, latest = picks?.latest ?? []
        filling = Task {
            if crate.low { do { try await crate.fill(api: api, playlists: mine, latest: latest) } catch { StartLog.add("finding new artists stopped early") } }
            if !Task.isCancelled { await crate.follow(charts, api: api) }
            StartLog.add("new artists ready: \(crate.fresh.count), from charts: \(crate.charting.count)"); filling = nil
        }
    }
    /// The first time takes a while, because the whole library is read to know what counts as new.
    private func waitForFinds() async {
        guard !demo else { return }
        let end = Date().addingTimeInterval(40)
        var asked = false
        while crate.fresh.count < Crate.enough, Date() < end, !Task.isCancelled {
            if filling == nil { if asked { return }; fillCrate(); asked = filling != nil }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
    func stopHost() {
        host.stop(); speaker.hush(); starting?.cancel()
        if resting?.dj != nil { resting?.dj = nil; place = resting; place?.save() }
    }
    private var tidied = Date.distantPast
    /// Shuffle would mix up a set and repeat would never let it end. Both can be left on from before, or switched on from another device.
    private func keepInOrder(_ n: NowPlaying) {
        guard host.active, !host.speaking, n.shuffle || n.repeatMode != 0, Date().timeIntervalSince(tidied) > 5, let d = engine?.deviceID else { return }
        tidied = Date()
        perform { [self] in
            if n.shuffle { try? await api.setShuffle(false, device: d) }
            if n.repeatMode != 0 { try? await api.setRepeat(0, device: d) }
        }
    }
    private func makeSureItPlays(_ list: [Track], old: String?, patience: Double = 5) {
        starting?.cancel()
        var watch = StartWatch(look: { [weak self] in await self?.engine?.snapshot() }, resume: { [weak self] in self?.engine?.resume() }, toggle: { [weak self] in self?.engine?.toggle() },
                               resend: { [weak self] in self?.playList(list.map(\.uri)) },
                               wanted: { [weak self] in self.map { $0.host.active && !$0.host.speaking } ?? false }, note: StartLog.add)
        watch.patience = patience
        starting = Task { if await !watch.run(set: list, old: old), !Task.isCancelled { host.retry() } }
    }
    func changeSet() { host.nextSet() }
    private var hostVolume: Double { min(1, max(0.25, volume.gain) * audio.hostLevel) }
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
        stopHost(); radio.stop(); engine?.pause(); playingCollection = nil
        localPlayer.play(t, from: list.filter(\.isLocal), shuffled: shuffled)
    }
    /// `list` is the visible list the track was picked from.
    func play(_ track: Track, from list: [Track]) {
        if track.isLocal { startLocal(track, from: list); return }
        stopHost()
        if demo { quiet(); now = NowPlaying(track: track, paused: false, positionMs: 0, stamp: Date(), shuffle: false, repeatMode: 0); return }
        engine?.activate()
        if case .collection(let c) = screen { noteRecent(c) } else { playingCollection = nil }
        if case .collection(let c) = screen, c.kind != .mix {
            quiet(); source = .context(c.uri)
            onDevice { [self] in try await api.play(contextURI: c.uri, trackURI: track.uri, device: $0) }
        } else {
            let i = list.firstIndex(of: track) ?? 0
            let uris = list[i...].prefix(100).map(\.uri)
            playList(Array(uris))
        }
    }
    // MARK: radio
    /// Everything that isn't Spotify stops before Spotify plays.
    private func quiet() { localPlayer.stop(); radio.stop(); matching?.cancel(); radioSong = nil }
    /// Picking the station that's already on pauses it.
    func play(_ s: Station, from list: [Station]) {
        if now?.track.uri == s.uri, radio.active || demo { togglePlay(); return }
        chartStart?.cancel(); stopHost(); engine?.pause(); localPlayer.stop(); playingCollection = nil; queue = []; fader.update(nil)
        if demo { now = NowPlaying(track: Track(uri: s.uri, title: s.name, artist: s.detail(), album: s.name, durationMs: 0, artworkURL: nil), paused: false, positionMs: 0, stamp: Date(), shuffle: false, repeatMode: 0); return }
        radio.play(s, from: list); stations.played(s)
    }
    private func showRadio() {
        guard let s = radio.station else { return }
        let t = Track(uri: s.uri, title: radio.song?.title ?? s.name, artist: radio.on && !radio.connected ? "Connecting" : radio.song.map { "\($0.artist) · \(s.name)" } ?? radio.note ?? s.detail(),
                      album: s.name, durationMs: 0, artworkURL: radioSong?.artworkURL ?? s.logo)
        resting = nil; now = NowPlaying(track: t, paused: !radio.on, positionMs: 0, stamp: radio.started, shuffle: false, repeatMode: 0)
        discord.update(now); remember()
    }
    /// Finds the song that's on, so it can be liked or added to a playlist. Waits a moment, because some stations flash through titles.
    private func match(_ song: RadioPlayer.Song?) {
        matching?.cancel(); radioSong = nil
        guard let song, !demo else { return }
        matching = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let t = try? await api.find(ChartSong(id: "", isrc: nil, title: song.title, artist: song.artist, album: "", seconds: 0, art: nil)), !Task.isCancelled, radio.song == song else { return }
            radioSong = t; checkHearts([t]); showRadio()
        }
    }
    /// One song by itself, whatever page is open.
    func playAlone(_ t: Track) {
        stopHost()
        engine?.activate(); playingCollection = nil; playList([t.uri])
    }
    /// Plays the chart from one of its places, once its next songs are found on Spotify.
    func playChart(_ i: Int, shuffled: Bool = false, in store: ChartStore? = nil) {
        let store = store ?? charts
        chartStart?.cancel()
        chartStart = Task {
            do {
                let list = try await store.playable(from: i, shuffled: shuffled)
                guard !Task.isCancelled else { return }
                guard let first = list.first else { error = "None of these songs could be found on Spotify."; return }
                play(first, from: list)
            } catch { if !Task.isCancelled { report(error) } }
        }
    }
    /// Plays exactly this order. Shuffled lists arrive already shuffled.
    private func playList(_ uris: [String]) {
        quiet(); source = .list(uris)
        onDevice { [self] device in
            if now?.shuffle == true, resting == nil { try await api.setShuffle(false, device: device) }
            try await api.play(uris: uris, device: device)
        }
    }
    /// Plays a whole playlist or album from anywhere, such as a cover's play button.
    func play(_ c: Collection, shuffled: Bool = false) {
        stopHost(); noteRecent(c)
        if demo { if let t = shuffled ? tracks.randomElement() : tracks.first { play(t, from: tracks); playingCollection = c }; return }
        engine?.activate()
        if c.kind == .mix {
            let uris = (shuffled ? mixTracks(c).shuffled() : mixTracks(c)).map(\.uri)
            guard !uris.isEmpty else { return }
            playList(uris)
            return
        }
        quiet(); source = .context(c.uri)
        onDevice { [self] device in
            if shuffled || (now?.shuffle == true && resting == nil) { try await api.setShuffle(shuffled, device: device) }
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
        if radio.active || resting != nil { queue = []; return }
        guard !demo, queueOpen, now != nil else { return }
        perform { [self] in queue = try await api.queue() }
    }
    func togglePlay() {
        starting?.cancel()                              // the listener's own choice wins
        if host.speaking, speaker.talking { speaker.hush(); return }      // skips the talking
        if localPlayer.active { localPlayer.toggle(); return }
        if radio.active { radio.toggle(); return }
        if demo { now?.positionMs = now?.position(at: Date()) ?? 0; now?.stamp = Date(); now?.paused.toggle(); return }
        if resting != nil { pickUp(); return }
        let starts = now?.paused != false
        letGo(); wanted = starts
        engine?.toggle()
        if starts { makeSureItResumes() }
    }
    func next() {
        if resting == nil { letGo(); wanted = true }
        if resting != nil { pickUp(1) } else if localPlayer.active { localPlayer.next() } else if radio.active { stepRadio(1) } else if host.active { skipInSet() } else { engine?.next() }
    }
    /// Skipping while the DJ is on. Spotify sometimes stops instead of moving on, so this makes sure the next song really plays.
    private func skipInSet() {
        if host.speaking {
            if speaker.talking { speaker.hush() } else if host.setTitle.isEmpty { engine?.next() }      // still picking the first set
            return
        }
        starting?.cancel()
        let left = host.remaining
        guard !host.onLastSong, !left.isEmpty, engine?.deviceID != nil else { StartLog.add("skipped the last song, new set"); host.nextSet(); return }
        StartLog.add("skipped, \(left.count) left")
        engine?.activate(); engine?.next()
        makeSureItPlays(left, old: now?.track.uri, patience: 1.5)
    }
    func previous() { if resting == nil { letGo(); wanted = true }; if resting != nil { pickUp(-1) } else if localPlayer.active { localPlayer.previous() } else if radio.active { stepRadio(-1) } else { engine?.previous() } }
    private func stepRadio(_ by: Int) { radio.step(by); if let s = radio.station { stations.played(s) } }
    func seek(toMs ms: Int) {
        guard now?.track.isRadio != true else { return }
        if localPlayer.active { localPlayer.seek(ms); return }
        now?.positionMs = ms; now?.stamp = Date()
        if resting != nil { resting?.positionMs = ms; return }
        fader.update(now); engine?.seek(ms)
    }
    func setVolume(_ v: Double) { volume.value = v; Prefs.volume = v; let g = volume.gain; engine?.setVolume(g * fader.gain); localPlayer.setVolume(g); radio.setVolume(g) }
    func toggleShuffle() {
        guard now?.track.isRadio != true else { return }
        if localPlayer.active { localPlayer.toggleShuffle(); return }
        if demo { now?.shuffle.toggle(); return }
        if resting != nil { now?.shuffle.toggle(); resting?.shuffle.toggle(); return }
        guard let n = now, let d = engine?.deviceID else { return }
        perform { [self] in try await api.setShuffle(!n.shuffle, device: d) }
    }
    func cycleRepeat() {
        guard now?.track.isRadio != true else { return }
        if localPlayer.active { localPlayer.cycleRepeat(); return }
        if demo { now?.repeatMode = ((now?.repeatMode ?? 0) + 1) % 3; return }
        if let p = resting { resting?.repeatMode = (p.repeatMode + 1) % 3; now?.repeatMode = (p.repeatMode + 1) % 3; return }
        guard let n = now, let d = engine?.deviceID else { return }
        perform { [self] in try await api.setRepeat((n.repeatMode + 1) % 3, device: d) }
    }
    func toggleSaved(_ track: Track) {
        guard !track.isLocal, !track.isRadio else { return }
        let save = !savedURIs.contains(track.uri)
        if demo { if save { savedURIs.insert(track.uri) } else { savedURIs.remove(track.uri) }; return }
        perform { [self] in
            try await api.setSaved(track.uri, save)
            if save { savedURIs.insert(track.uri) } else { savedURIs.remove(track.uri) }
        }
    }

    private func stateChanged(_ n: NowPlaying?) {
        if localPlayer.active || radio.active {
            // Late news from Spotify about being paused. If it really is playing, it was started from another device.
            guard let n, !n.paused, Date().timeIntervalSince(max(localPlayer.started, radio.started)) > 4 else { return }
            quiet()
        }
        guard let n else {              // nothing is loaded in Spotify's player any more
            if resting == nil, now != nil { remember(); if let place { rest(place) } else { now = nil; fader.update(nil); discord.update(nil) } }
            return
        }
        if waiting, resting != nil { return }        // the song that made no sound, on its way out
        let changed = n.track.uri != now?.track.uri || resting != nil
        resting = nil; now = n; fader.update(n); remember()
        if !host.speaking { discord.update(n) }
        host.observe(n); keepInOrder(n)
        if changed { refreshQueue() }
        if changed {
            let uri = n.track.uri
            perform { [self] in
                checked.insert(uri)
                if try await api.saved(among: [uri]).contains(uri) { savedURIs.insert(uri) } else { savedURIs.remove(uri) }
            }
        }
    }

    // MARK: picking up where you left off
    /// Saves the song and how far in it is. Also called now and then while something plays, in case Lowkey is stopped without warning.
    func remember() {
        guard !demo, signedIn, !asleep, resting == nil, let n = now else { return }
        let from: Place.Source
        if n.track.isRadio { guard let s = radio.station else { return }; from = .station(s) }
        else if n.track.isLocal { guard localPlayer.active else { return }; from = .local(localPlayer.around) }
        else { from = source ?? .list([n.track.uri]) }
        let p = Place(source: from, track: n.track, positionMs: n.track.isRadio ? 0 : n.position(at: Date()), shuffle: n.shuffle, repeatMode: n.repeatMode, collection: playingCollection, dj: n.track.isRadio || n.track.isLocal ? nil : host.keep)
        if p != place { place = p; p.save() }
    }
    /// Shows the place paused in the player. Nothing is loaded until play is pressed.
    private func rest(_ p: Place) {
        resting = p; source = p.source; playingCollection = p.collection; queue = []
        now = NowPlaying(track: p.track, paused: true, positionMs: Place.start(p.positionMs, of: p.track.durationMs), stamp: Date(), shuffle: p.shuffle, repeatMode: p.repeatMode)
        resting?.positionMs = now?.positionMs ?? 0
        fader.update(nil); discord.update(nil)
        if host.active { host.hold() } else if let d = p.dj { host.restore(d, at: p.track); programme.remember(d.songs) }
    }
    /// Plays on from the place. `step` 1 moves to the song after it, -1 to its beginning.
    private func pickUp(_ step: Int = 0) {
        guard var p = resting, !picking else { return }
        if host.active {
            if step > 0, host.onLastSong { host.nextSet(); return }
            let all = host.keep?.songs.map(\.uri) ?? []
            if all.contains(p.track.uri) { p.source = .list(all); source = p.source }
            p.shuffle = false; p.repeatMode = 0
        }
        let ms = step == 0 ? p.positionMs : 0
        if !retrying { var a = p; a.positionMs = ms; aimed = (a, Date()) }
        switch p.source {
        case .station(let s): play(s, from: [s])
        case .local(let uris):
            let have = Dictionary(local.tracks.map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
            var list = uris.compactMap { have[$0] }
            if !list.contains(where: { $0.uri == p.track.uri }) { list = [p.track] }
            let i = list.firstIndex { $0.uri == p.track.uri } ?? 0, t = step > 0 && i + 1 < list.count ? list[i + 1] : list[i]
            startLocal(t, from: list, shuffled: p.shuffle)
            if ms > 0 { localPlayer.seek(ms) }
            if p.repeatMode != 0 { localPlayer.setRepeat(p.repeatMode) }
        case .context, .list:
            picking = true; engine?.activate()
            onDevice { [self] device in
                switch p.source {
                case .context(let c):
                    do { try await api.play(contextURI: c, trackURI: p.track.uri, positionMs: ms, device: device) }
                    catch let e as AppError where !e.lostPlayer { try await api.play(uris: [p.track.uri], positionMs: ms, device: device) }       // no longer in that playlist
                case .list(let uris):
                    if let i = uris.firstIndex(of: p.track.uri) { try await api.play(uris: uris, from: min(uris.count - 1, i + max(0, step)), positionMs: ms, device: device) }
                    else { try await api.play(uris: [p.track.uri], positionMs: ms, device: device) }
                default: break
                }
                if p.shuffle { try? await api.setShuffle(true, device: device) }
                if p.repeatMode != 0 { try? await api.setRepeat(p.repeatMode, device: device) }
                let mine = turn
                for _ in 0..<6 where turn == mine && (resting != nil || now?.paused != false) {        // Spotify sometimes loads a song without starting it
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    if turn == mine, await engine?.snapshot()?.paused == true { engine?.resume() }
                }
                if step > 0, case .context = p.source, turn == mine { engine?.next() }
            }
        }
    }

    // MARK: when Spotify sends no sound
    /// Songs come locked, and when Spotify's servers don't hand out the key its player counts on in silence. So the song is stopped where
    /// it was and tried again, less and less often, until there is sound or the listener does something else.
    static var waits: [Double] = [5, 15, 30, 60, 60, 60, 60, 60] + Array(repeating: 120, count: 12), settled = 32.0        // a key that never comes takes 20 seconds to fail
    static var libraryWaits: [Double] = [10, 20, 40, 60]
    static let silent = "Spotify's servers aren't letting songs play right now. Lowkey will keep trying and carry on from here."
    static let gaveUp = "Spotify's servers still aren't letting songs play. Your place is saved, so press play to try again."
    private var holding: (place: Place, tries: Int)?, waiting = false, retrying = false, wanted = true, lull: Task<Void, Never>?
    private var aimed: (place: Place, at: Date)?, outageNote: String?, libraryRetry: Task<Void, Never>?

    private func soundFailed() {
        guard signedIn, !localPlayer.active, !radio.active, !host.speaking else { return }
        guard resting == nil, let n = now else { if holding == nil, !waiting { error = "Spotify couldn't play that song." }; return }
        remember()
        if holding != nil { holding!.tries += 1 } else {
            guard var p = place, p.track.uri == n.track.uri else { error = "Spotify couldn't play that song."; return }
            if let a = aimed, a.place.track.uri == p.track.uri, Date().timeIntervalSince(a.at) < 40 { p.positionMs = a.place.positionMs }
            else if p.positionMs < 30_000 { p.positionMs = 0 }          // those seconds were silent
            holding = (p, 0)
        }
        hold()
    }
    private func hold() {
        guard let h = holding else { return }
        turn += 1; picking = false; starting?.cancel(); checkup?.cancel(); lull?.cancel()
        waiting = true; rest(h.place); place = h.place; h.place.save()
        engine?.reconnect()             // told only to pause, Spotify's player goes on trying one song after another
        guard wanted, h.tries < Self.waits.count else { let told = wanted; letGo(); waiting = true; if told { error = Self.gaveUp }; return }
        error = Self.silent
        lull = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.waits[h.tries] * 1e9))
            guard !Task.isCancelled, let self else { return }
            guard resting != nil, !localPlayer.active, !radio.active else { letGo(); return }
            // After failing twice it may be only this song, so the next one gets a turn.
            waiting = false; retrying = true; pickUp(h.tries == 2 && !host.active ? 1 : 0); retrying = false
            try? await Task.sleep(nanoseconds: UInt64(Self.settled * 1e9))
            guard !Task.isCancelled else { return }
            if resting != nil { holding?.tries += 1; hold() } else { letGo() }
        }
    }
    /// The sound is back, or the listener chose something else.
    private func letGo() {
        lull?.cancel(); lull = nil; holding = nil; waiting = false
        if error == Self.silent || error == Self.gaveUp { error = nil }
    }

    // MARK: keeping Spotify's player alive
    /// Runs a command on the player. Waits for it to start, and starts it again if Spotify has lost it. A later command replaces one that is still waiting.
    private func onDevice(_ work: @escaping @MainActor (String) async throws -> Void) {
        turn += 1; checkup?.cancel(); wanted = true
        if !retrying { if waiting { tell("Trying Spotify again") }; letGo() }
        let mine = turn
        perform { [self] in
            defer { if mine == turn { picking = false } }
            for attempt in 0..<3 {
                guard let device = await waitForPlayer(mine) else {
                    if mine == turn, signedIn { throw AppError(message: "Can't reach Spotify's player right now. Check your connection, then try again.") }
                    return
                }
                do { try await work(device); return }
                catch let e as AppError where e.lostPlayer && attempt < 2 {
                    guard mine == turn else { return }
                    // A player that has only just connected may need another moment. An older one is gone.
                    if attempt == 0, Date().timeIntervalSince(engine?.readyAt ?? .distantPast) > 10 { engine?.reconnect() }
                    else { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                }
            }
        }
    }
    private func waitForPlayer(_ mine: Int) async -> String? {
        let from = Date(); var told = false
        while mine == turn, signedIn, Date().timeIntervalSince(from) < 30 {
            if let d = engine?.deviceID { return d }
            if !told, Date().timeIntervalSince(from) > 1 { told = true; tell("Connecting to Spotify") }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return nil
    }
    /// If play does nothing, the player has died quietly: start it again and carry on from the same place.
    private func makeSureItResumes() {
        checkup?.cancel()
        checkup = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, resting == nil, now?.paused != false, !localPlayer.active, !radio.active else { return }
            if let s = await engine?.snapshot(), !s.paused { return }
            guard !Task.isCancelled else { return }
            engine?.reconnect(); pickUp()
        }
    }
    func slept() { letGo(); remember(); asleep = true; asleepSince = Date() }
    func woke() {
        guard asleep else { return }
        asleep = false
        let away = Date().timeIntervalSince(asleepSince)
        guard signedIn, engine != nil else { return }
        // The clock ran on while the song stood still.
        func freeze() { if let n = now, !n.paused, !n.track.isRadio, !n.track.isLocal { now?.positionMs = stood ?? n.positionMs; now?.stamp = Date() } }
        let stood = place?.positionMs, asleepOn = now?.track.uri
        freeze(); fader.update(now)
        guard away > 60 else { return }
        checkup?.cancel()
        checkup = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let a = await engine?.snapshot(); try? await Task.sleep(nanoseconds: 1_000_000_000); let b = await engine?.snapshot()
            guard !Task.isCancelled else { return }
            if let a, let b, !b.paused, b.positionMs != a.positionMs { return }        // playing on happily
            if now?.track.uri == asleepOn { freeze() }
            engine?.reconnect()
        }
    }

    // MARK: demo (sample data, no account or network)
    private func loadDemo() {
        let names = [("Paper Lanterns","Ona Vale"),("Low Tide","The Quiet Hours"),("Halfway Home","Mirek Sol"),("Copper Wire","Junia Park"),("Night Bus","Ona Vale"),("Slow Orbit","Field Notes"),("Glasshouse","Tamsin Reed"),("Northbound","Mirek Sol"),("Soft Static","Junia Park"),("Last Ferry","The Quiet Hours")]
        tracks = names.enumerated().map { i, n in Track(uri: "demo:\(i)", title: n.0, artist: n.1, album: "Sample Album \(i % 3 + 1)", durationMs: 170_000 + i * 11_000, artworkURL: nil, albumID: "a\(i % 2)", artists: [ArtistRef(id: n.1, name: n.1)]) }
        playlists = ["Ranked Grind","Late Night Drive","Focus","Sunday Morning"].enumerated().map { Collection(id: "\($0)", uri: "demo:p\($0)", kind: .playlist, title: $1, subtitle: "\(20 + $0 * 7) songs", artworkURL: nil) }
        albums = ["Sample Album 1","Sample Album 2"].enumerated().map { Collection(id: "a\($0)", uri: "demo:a\($0)", kind: .album, title: $1, subtitle: "Ona Vale", artworkURL: nil) }
        results = SearchResults(tracks: tracks, albums: albums, playlists: playlists)
        queue = Array(tracks.dropFirst()); recents = [playlists[1], albums[0], playlists[0]]
        func mix(_ id: String, _ t: String, _ s: String) -> Mix { Mix(cover: Collection(id: id, uri: "lowkey:mix:\(id)", kind: .mix, title: t, subtitle: s, artworkURL: nil), tracks: tracks.reversed()) }
        func album(_ t: String, _ a: String) -> Collection { Collection(id: t, uri: "demo:n\(t)", kind: .album, title: t, subtitle: a, artworkURL: nil) }
        picks = HomePicks(mixes: [mix("lately", "Lately, a lot", "What you keep coming back to"), mix("b1", "Ona Vale blend", "With Mirek Sol and Junia Park"), mix("b2", "Mirek Sol blend", "With Junia Park and Tamsin Reed"), mix("dusted", "Dusted off", "Liked songs you may have missed"), mix("years", "Through the years", "Your all-time favourites")],
                          topSongs: Array(tracks.prefix(8)), latest: [album("Harbour Lights", "Ona Vale"), album("Second Winter", "Mirek Sol"), album("Loose Change", "Junia Park"), album("Tin Roof", "Tamsin Reed")],
                          explore: [album("Early Rooms", "Junia Park"), album("Field Days", "Field Notes"), album("Undertow", "The Quiet Hours")])
        func find(_ i: Int, _ t: String, _ a: String) -> Find { Find(track: Track(uri: "demo:new\(i)", title: t, artist: a, album: "Shared Rooms", durationMs: 200_000, artworkURL: nil, artists: [ArtistRef(id: a, name: a)]), artist: ArtistRef(id: a, name: a), because: ArtistRef(id: "Ona Vale", name: "Ona Vale")) }
        crate.stock([find(1, "Tidewater", "Sable Run"), find(2, "Old Signal", "Ferro"), find(3, "Hourglass", "Lune Atelier"), find(4, "Kestrel", "Marlow Pike"), find(5, "Undertone", "Cass Ardent"), find(6, "Brightside Road", "Odd Harbour")])
        let metal = ArtistRef(id: "genre-464", name: "Metal")
        crate.stockCharts([("Iron Weather", "Cold Forge"), ("Ember Line", "Nine Harbours"), ("Black Glass", "Vael"), ("Gravel Choir", "Hollow Saints")].enumerated().map { i, n in Find(track: Track(uri: "demo:chart\(i)", title: n.0, artist: n.1, album: "Chart", durationMs: 200_000, artworkURL: nil, artists: [ArtistRef(id: n.1, name: n.1)]), artist: ArtistRef(id: n.1, name: n.1), because: metal) })
        let sample = ["This is where the lyrics go", "Every word lights up as it is sung", "Click a line to jump to it", "Long lines wrap onto a second row and the light carries on from one row to the next", "Then the page moves along with the song", "And that is the end of the sample"]
        lyrics.show(Lyrics(lines: Lyrics.withBreaks(sample.enumerated().map { i, s in LyricLine(start: 40_000 + i * 5000, end: 45_000 + i * 5000, words: Lyrics.share(s, from: 40_000 + i * 5000, to: 45_000 + i * 5000)) })), for: tracks[0])
        pins = []; folders = []; charts.show(tracks)
        let fm = [("Harbour FM", "AU", "pop"), ("Night Signal", "US", "electronic"), ("Radio Meridian", "GB", "news"), ("Old Town Jazz", "FR", "jazz"), ("The Forge", "SE", "metal"), ("Block Party 98", "US", "hip-hop"), ("Quiet Coast", "NZ", "chillout")].enumerated().map { Station(id: "demo\($0)", name: $1.0, url: URL(string: "https://example.com")!, country: $1.1, tags: [$1.2]) }
        stations.show(fm, favourites: [fm[4]])
        library = .loaded; signedIn = true; playerReady = true; userName = "Demo"; savedURIs = [tracks[0].uri, tracks[3].uri]
        now = NowPlaying(track: tracks[0], paused: false, positionMs: 48_000, stamp: Date(), shuffle: true, repeatMode: 0)
    }
}
