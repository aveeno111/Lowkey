import AppKit
import AVFoundation
import MediaPlayer
import SwiftUI

extension Track {
    /// Local songs use their file address as the uri.
    var isLocal: Bool { uri.hasPrefix("file:") }
    var fileURL: URL? { isLocal ? URL(string: uri) : nil }
}

// MARK: library
/// Songs in folders the user picked. Files stay where they are; nothing is copied, changed or uploaded.
@MainActor final class LocalLibrary: ObservableObject {
    @Published private(set) var sources: [String]
    @Published private(set) var tracks: [Track] = []
    @Published private(set) var scanning = false
    @Published private(set) var missing: [String] = []      // sources that can't be found now, such as an unplugged drive
    private let keep: Bool, index: URL
    private var task: Task<Void, Never>?

    struct Entry: Codable { let modified: Date; let track: Track }
    nonisolated static let types: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]

    /// `keep: false` leaves the user's saved folders alone (sample data, tests).
    init(keep: Bool, index: URL? = nil) {
        self.keep = keep
        self.index = index ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lowkey/local.json")
        sources = keep ? UserDefaults.standard.stringArray(forKey: "localSources") ?? [] : []
        if !sources.isEmpty { scan() }
    }

    func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = [.audio]; p.prompt = "Import"; p.message = "Choose a music folder or songs. They stay where they are."
        if p.runModal() == .OK { add(p.urls) }
    }
    func add(_ urls: [URL]) {
        for path in urls.map({ $0.standardizedFileURL.path }) where !sources.contains(path) { sources.append(path) }
        changed()
    }
    nonisolated static func isSong(_ source: String) -> Bool { types.contains((source as NSString).pathExtension.lowercased()) }
    /// The import that is this very song, if it was imported on its own rather than as part of a folder.
    func source(of t: Track) -> String? { t.fileURL.map(\.standardizedFileURL.path).flatMap { p in sources.first { $0 == p } } }
    func remove(_ source: String) { sources.removeAll { $0 == source }; changed() }
    private func changed() { if keep { UserDefaults.standard.set(sources, forKey: "localSources") }; scan() }

    func scan() {
        task?.cancel(); scanning = true
        let sources = sources, index = index
        task = Task {
            let (found, gone) = await Self.read(sources, index: index)
            guard !Task.isCancelled else { return }
            tracks = found; missing = gone; scanning = false
        }
    }

    /// Unchanged files come from the index, so later launches only read what is new.
    nonisolated private static func read(_ sources: [String], index: URL) async -> ([Track], [String]) {
        let old = (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let fm = FileManager.default
        var files: [String: Date] = [:], gone: [String] = []
        func note(_ u: URL) {
            guard types.contains(u.pathExtension.lowercased()), let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]), v.isRegularFile == true else { return }
            files[u.standardizedFileURL.path] = v.contentModificationDate ?? .distantPast
        }
        for s in sources {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: s, isDirectory: &dir) else { gone.append(s); continue }
            let url = URL(fileURLWithPath: s)
            guard dir.boolValue else { note(url); continue }
            let walk = fm.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let u = walk?.nextObject() as? URL { if Task.isCancelled { return ([], []) }; note(u) }
        }
        var entries = old.filter { files[$0.key] == $0.value.modified }
        var todo = files.filter { entries[$0.key] == nil }.makeIterator()
        await withTaskGroup(of: (String, Entry?).self) { group in
            func more() {
                guard !Task.isCancelled, let (path, date) = todo.next() else { return }
                group.addTask { (path, await track(URL(fileURLWithPath: path)).map { Entry(modified: date, track: $0) }) }
            }
            for _ in 0..<4 { more() }
            while let (path, e) = await group.next() { if let e { entries[path] = e }; more() }
        }
        if !Task.isCancelled {
            try? fm.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? JSONEncoder().encode(entries).write(to: index, options: .atomic)
        }
        let list = entries.values.map(\.track).sorted {
            let a = $0.artist.localizedStandardCompare($1.artist), b = $0.album.localizedStandardCompare($1.album)
            return a != .orderedSame ? a == .orderedAscending : b != .orderedSame ? b == .orderedAscending : $0.uri.localizedStandardCompare($1.uri) == .orderedAscending
        }
        return (list, gone)
    }

    /// nil when the file can't be played.
    nonisolated static func track(_ url: URL) async -> Track? {
        let asset = AVURLAsset(url: url)
        guard let (time, meta, playable) = try? await asset.load(.duration, .commonMetadata, .isPlayable), playable, time.seconds.isFinite, time.seconds > 0 else { return nil }
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first, let s = try? await item.load(.stringValue) else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t
        }
        // Untagged files are often named "Artist - Title".
        let name = url.deletingPathExtension().lastPathComponent, parts = name.components(separatedBy: " - ")
        let title = await text(.commonIdentifierTitle), artist = await text(.commonIdentifierArtist), album = await text(.commonIdentifierAlbumName)
        return Track(uri: url.absoluteString, title: title ?? (parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : name),
                     artist: artist ?? (title == nil && parts.count > 1 ? parts[0] : "Unknown artist"),
                     album: album ?? url.deletingLastPathComponent().lastPathComponent, durationMs: Int(time.seconds * 1000), artworkURL: url)
    }
}

// MARK: player
/// Plays local files, one after another, through Lowkey's own sound settings.
@MainActor final class LocalPlayer {
    var onState: ((NowPlaying) -> Void)?
    var onError: ((String) -> Void)?
    private(set) var active = false
    private(set) var started = Date.distantPast
    private var player: Deck?
    private let audio: AudioPrefs
    private var levels: [String: Double] = [:]        // corrections already measured
    private var gain = 1.0
    private var list: [Track] = [], order: [Int] = [], at = 0, lined = 0
    private var shuffle = false, repeatMode = 0, volume: Double
    private var commands: [(MPRemoteCommand, Any)] = []
    private var activity: NSObjectProtocol?

    init(volume: Double, audio: AudioPrefs) { self.volume = volume; self.audio = audio }

    /// Called when a sound setting changes.
    func retune() {
        guard let p = player, order.indices.contains(at) else { return }
        let uri = list[order[at]].uri
        p.apply(audio, level: levels[uri])
        guard audio.even, levels[uri] == nil, let u = list[order[at]].fileURL else { return }
        Task { if let l = await Evenness.correction(u) { levels[uri] = l; if player === p { p.apply(audio, level: l) } } }
    }

    /// Up to 500 songs around the current one, to pick up from later.
    var around: [String] { let i = order.indices.contains(at) ? order[at] : 0; return list[max(0, i - 250)..<min(list.count, i + 250)].map(\.uri) }
    var upNext: [Track] { active ? order.dropFirst(at + 1).prefix(50).map { list[$0] } : [] }

    func play(_ t: Track, from tracks: [Track], shuffled: Bool? = nil) {
        list = tracks; if let shuffled { shuffle = shuffled }
        arrange(first: list.firstIndex(of: t) ?? 0)
        active = true; started = Date(); takeKeys(); load(playing: true)
    }
    private func arrange(first: Int) {
        lined = 0
        if shuffle { order = [first] + list.indices.filter { $0 != first }.shuffled(); at = 0 } else { order = Array(list.indices); at = first }
    }
    private func load(playing: Bool, tries: Int = 0) {
        player?.ended = {}; player?.stop()
        guard order.indices.contains(at) else { return }
        let t = list[order[at]]
        do {
            guard let u = t.fileURL else { throw AppError(message: "") }
            let p = try Deck(u)
            p.ended = { [weak self] in self?.step(auto: true) }
            p.volume = volume * gain; player = p; retune()
            if playing, !p.play() { onError?("Your Mac's sound output isn't available right now.") }
            report()
        } catch {
            onError?("\(t.title) couldn't be played. The file may have been moved.")
            if at + 1 < order.count, tries < 20 { at += 1; load(playing: playing, tries: tries + 1) } else { player = nil; report() }
        }
    }
    /// Plays after the current song, behind anything else queued by hand.
    func enqueue(_ t: Track) {
        guard active, t.isLocal else { return }
        list.append(t); order.insert(list.count - 1, at: min(order.count, at + 1 + lined)); lined += 1; report()
    }
    func toggle() { guard let p = player else { return }; if p.isPlaying { p.pause() } else { p.play() }; report() }
    func next() { step(auto: false) }
    private func step(auto: Bool) {
        if auto && repeatMode == 2 { load(playing: true) }
        else if at + 1 < order.count { at += 1; lined = max(0, lined - 1); load(playing: true) }
        else if repeatMode == 1 { arrange(first: shuffle ? Int.random(in: list.indices) : 0); load(playing: true) }
        else { load(playing: false) }
    }
    func previous() {
        if (player?.currentTime ?? 0) > 3 || at == 0 { seek(0) } else { at -= 1; lined = 0; load(playing: true) }
    }
    func seek(_ ms: Int) { player?.currentTime = min(Double(ms) / 1000, max(0, (player?.duration ?? 0) - 0.05)); report() }
    func setVolume(_ v: Double) { volume = v; player?.volume = v * gain }
    func setGain(_ g: Double) { gain = g; player?.volume = volume * g }
    func toggleShuffle() { let current = order[at]; shuffle.toggle(); arrange(first: current); report() }
    func setRepeat(_ m: Int) { repeatMode = m; report() }
    func cycleRepeat() { repeatMode = (repeatMode + 1) % 3; report() }
    func stop() {
        guard active else { return }
        active = false; player?.ended = {}; player?.stop(); player = nil; list = []; order = []; at = 0
        for (c, target) in commands { c.removeTarget(target) }
        commands = []; MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; MPNowPlayingInfoCenter.default().playbackState = .stopped; keepAwake(false)
    }

    private func report() {
        guard active, order.indices.contains(at) else { return }
        let t = list[order[at]], playing = player?.isPlaying ?? false, pos = player?.currentTime ?? 0
        keepAwake(playing)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: t.title, MPMediaItemPropertyArtist: t.artist, MPMediaItemPropertyAlbumTitle: t.album,
            MPMediaItemPropertyPlaybackDuration: Double(t.durationMs) / 1000, MPNowPlayingInfoPropertyElapsedPlaybackTime: pos, MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0]
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
        onState?(NowPlaying(track: t, paused: !playing, positionMs: Int(pos * 1000), stamp: Date(), shuffle: shuffle, repeatMode: repeatMode))
    }
    /// Media keys, only while a local song is loaded; Spotify's player handles its own.
    private func takeKeys() {
        guard commands.isEmpty else { return }
        let c = MPRemoteCommandCenter.shared()
        func on(_ k: MPRemoteCommand, _ f: @escaping @MainActor (LocalPlayer) -> Void) {
            commands.append((k, k.addTarget { [weak self] _ in Task { @MainActor in if let self { f(self) } }; return .success }))
        }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.playCommand) { if $0.player?.isPlaying == false { $0.toggle() } }
        on(c.pauseCommand) { if $0.player?.isPlaying == true { $0.toggle() } }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
    }
    private func keepAwake(_ on: Bool) {
        if on, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Playing music") }
        else if !on, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }
}

// MARK: settings
/// Your own music in Settings: what's imported, adding more, and the way to the songs.
struct LocalSettings: View {
    let model: AppModel
    @ObservedObject var library: LocalLibrary
    var body: some View {
        let n = library.tracks.count
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(library.scanning ? "Reading your music" : n == 0 ? "No songs imported yet" : "\(n) \(n == 1 ? "song" : "songs") imported").font(.item).foregroundStyle(Ink.text)
                Text("Play your own music files in Lowkey. They stay where they are and are never uploaded.").fixedSize(horizontal: false, vertical: true)
            }
            if !library.missing.isEmpty, !library.scanning { Text("Some imported music can't be found. Is its drive connected?").foregroundStyle(Ink.accent) }
            HStack(spacing: 10) {
                if n > 0 { Button { model.open(.local) } label: { Label("Show songs", systemImage: "music.note.list") }.buttonStyle(PillButton(primary: true)) }
                Button { library.choose() } label: { Label("Import", systemImage: "folder.badge.plus") }.buttonStyle(PillButton(primary: n == 0))
                if !library.sources.isEmpty { LocalManage(library: library) }
            }
        }
    }
}

// MARK: page
struct LocalPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LocalLibrary
    @State private var filter = ""

    var body: some View {
        let q = filter.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? library.tracks : library.tracks.filter { $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q) || $0.album.localizedStandardContains(q) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                BackLink(model: model).padding(.horizontal, 24).padding(.top, 20)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("On this Mac").font(.page).accessibilityAddTraits(.isHeader)
                        Text(library.scanning ? "Reading your music" : "\(shown.count) \(shown.count == 1 ? "song" : "songs")").font(.note).foregroundStyle(Ink.dim)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if !library.tracks.isEmpty {
                        Button { model.playLocal(shown, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(PillButton()).disabled(shown.isEmpty)
                    }
                    Button { library.choose() } label: { Label("Import", systemImage: "folder.badge.plus") }.buttonStyle(PillButton(primary: true))
                    if !library.sources.isEmpty { LocalManage(library: library) }
                }
                .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 14)
                if !library.missing.isEmpty, !library.scanning {
                    Label(library.missing.count == 1 ? "\((library.missing[0] as NSString).lastPathComponent) can't be found. Is its drive connected?" : "\(library.missing.count) imports can't be found. Is their drive connected?", systemImage: "exclamationmark.triangle")
                        .font(.note).foregroundStyle(Ink.accent).padding(.horizontal, 24).padding(.bottom, 12)
                }
                if !library.tracks.isEmpty {
                    TextField("Filter local songs", text: $filter, prompt: Text("Filter by song, artist or album").foregroundColor(Ink.dim))
                        .textFieldStyle(.plain).font(.item).padding(.horizontal, 14).frame(height: 34).background(Ink.raised, in: Capsule())
                        .padding(.horizontal, 24).padding(.bottom, 10)
                    ForEach(Array(shown.enumerated()), id: \.element.uri) { i, t in
                        TrackRow(model: model, track: t, index: i + 1) { model.play(t, from: shown) }.padding(.horizontal, 16)
                    }
                    if shown.isEmpty { Text("Nothing here matches \"\(q)\".").font(.item).foregroundStyle(Ink.dim).padding(24) }
                } else if !library.scanning {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(library.sources.isEmpty ? "Add your own music" : "No playable songs found").font(.section)
                        Text("Import a folder and Lowkey plays the songs from where they are. MP3, M4A, AAC, FLAC, WAV and AIFF files work.").font(.item).foregroundStyle(Ink.dim)
                    }
                    .padding(24)
                }
            }
            .padding(.bottom, 24)
        }
    }

}

struct LocalManage: View {
    @ObservedObject var library: LocalLibrary
    var body: some View {
        let songs = library.sources.filter(LocalLibrary.isSong), folders = library.sources.filter { !LocalLibrary.isSong($0) }
        return Menu {
            Button("Check for new songs") { library.scan() }.disabled(library.scanning)
            if !folders.isEmpty {
                Menu("Remove a folder") { ForEach(folders, id: \.self) { f in Button((f as NSString).lastPathComponent) { library.remove(f) } } }
            }
            if !songs.isEmpty { Text("To remove a song, right-click it") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.text).frame(width: 34, height: 34).background(Ink.raised, in: Circle()).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Manage imported music").accessibilityLabel("Manage imported music")
    }
}
