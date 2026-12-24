import AVFoundation
import SwiftUI

/// Runs the DJ: says what is coming, using a voice, then plays the set. `Programme` decides what goes in it.
@MainActor final class Host: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var speaking = false
    @Published private(set) var setTitle = ""

    var ready: () async -> Void = {}                 // waits until there is something to play
    var plan: (Bool) -> DJSet? = { _ in nil }        // the next set; true for the first one
    var started: (DJSet) -> Void = { _ in }
    var failed: () -> Void = {}
    var begin: ([Track]) -> Void = { _ in }          // starts these songs, in order
    var pause: () -> Void = {}
    var say: (String) async -> Void = { _ in }
    var prepare: (String, Bool) async -> Void = { _, _ in }      // gets a line ready; true when someone is waiting for it

    var nudge: ([Track]) -> Void = { _ in }          // makes sure the first of these, already loaded, really plays
    var note: (String) -> Void = { _ in }

    private var songs: [Track] = []
    private var ending: Task<Void, Never>?, talk: Task<Void, Never>?, stuck: Task<Void, Never>?
    private var lastSeen: NowPlaying?, strangers = 0, tries = 0, warmed = false
    private var expectedEnd: Date?, sawSet = false
    private var upcoming: DJSet?
    private var warm: Task<Void, Never>?

    var onLastSong: Bool { active && current == songs.last?.uri }
    private var current: String?
    /// The rest of this set, for skipping ahead.
    var remaining: [Track] { songs.firstIndex { $0.uri == current }.map { Array(songs[($0 + 1)...]) } ?? Array(songs.dropFirst()) }
    private var reached = 0                          // how far into the song the last update was
    /// Songs added to the queue by hand while the host is on.
    var guests = Set<String>()

    func start() {
        guard !active else { return }
        guests = []; songs = []; upcoming = nil; warmed = false
        active = true; nextSet(opening: true)
    }
    func stop() {
        active = false; speaking = false; ending?.cancel(); talk?.cancel(); warm?.cancel(); stuck?.cancel(); upcoming = nil; warmed = false; sawSet = false; setTitle = ""; songs = []; current = nil; expectedEnd = nil
    }
    /// The set as it is, for picking up later.
    var keep: DJPlace? { active ? DJPlace(title: setTitle, songs: songs) : nil }
    /// Turns the DJ back on with a set from before Lowkey was closed. Nothing plays until the listener presses play.
    func restore(_ p: DJPlace, at t: Track) {
        stop(); guests = []; tries = 0; lastSeen = nil; strangers = 0
        songs = p.songs; if find(t) == nil { songs = [t] }
        active = true; sawSet = true; reached = 0; setTitle = p.title; current = find(t)?.uri
    }
    /// Spotify's player has gone. The set waits, unless it had just finished anyway.
    func hold() {
        guard active, !speaking else { return }
        let over = expectedEnd.map { abs($0.timeIntervalSinceNow) < 4 } ?? false
        ending?.cancel(); stuck?.cancel(); expectedEnd = nil; lastSeen = nil
        if over { nextSet() }
    }
    /// The current song and the rest of the set.
    var fromHere: [Track] { songs.firstIndex { $0.uri == current }.map { Array(songs[$0...]) } ?? songs }
    /// The set never got going, for example because the connection dropped. Asks for it again a few times.
    func retry() {
        guard active, !speaking, !songs.isEmpty else { return }
        guard tries < 4 else { note("the set wouldn't start"); return }
        tries += 1; note("asking for the set again, try \(tries)"); begin(fromHere)
    }
    /// Drops the current set and picks a different one.
    func nextSet(opening: Bool = false) {
        guard active, !speaking || opening else { return }
        ending?.cancel(); stuck?.cancel(); expectedEnd = nil; speaking = true
        talk = Task {
            if opening { await ready() }
            var set = upcoming ?? plan(opening), waits = 0
            // Home may still be loading, so one empty answer doesn't end the show.
            while set == nil, !opening, waits < 20, !Task.isCancelled, active { waits += 1; try? await Task.sleep(nanoseconds: 1_000_000_000); set = plan(false) }
            guard !Task.isCancelled, active else { return }
            guard let set else { note("nothing left to play, DJ off"); stop(); failed(); return }
            upcoming = nil
            if !set.line.isEmpty { await prepare(set.line, true) }          // whatever is playing carries on until the line is ready
            guard !Task.isCancelled, active else { return }
            if !set.line.isEmpty { pause(); await say(set.line) }
            guard !Task.isCancelled, active else { return }
            songs = set.songs; sawSet = false; current = nil; reached = 0; tries = 0; strangers = 0; lastSeen = nil; warmed = false; setTitle = set.title
            speaking = false; started(set); begin(set.songs)
            warmUp()
        }
    }
    /// Gets the next introduction ready quietly while this set plays.
    private func warmUp() {
        guard !warmed else { return }
        warmed = true; upcoming = plan(false)
        if let next = upcoming?.line, !next.isEmpty { warm = Task { await prepare(next, false) } }
    }

    /// Plans the next set again, after a setting has changed.
    func replan() {
        guard active, !speaking else { return }
        warm?.cancel(); upcoming = nil; warmed = false
        if lastSeen?.paused == false { warmUp() }          // otherwise once something plays
    }

    /// The song of this set that `t` is. Spotify sometimes plays another release of it, with another address.
    private func find(_ t: Track) -> Track? {
        songs.first { $0.uri == t.uri } ?? songs.first { Crate.plain($0.title) == Crate.plain(t.title) && Programme.lead($0) == Programme.lead(t) }
    }
    /// Called with every player update. Moves on when the last song of the set is about to end.
    func observe(_ now: NowPlaying?) {
        guard active, !speaking, let now else { return }
        let before = lastSeen; lastSeen = now
        // True if the song before this one had simply run out, rather than been replaced by someone.
        let ranOut = before.map { b in !b.paused && b.track.uri != now.track.uri && abs(Double(b.track.durationMs - b.position(at: Date())) / 1000) < min(2.5, Double(b.track.durationMs) / 4000) } ?? false
        guard let song = find(now.track) else {
            if guests.contains(now.track.uri) { return }       // a song the listener queued; the set carries on after it
            guard sawSet else { return }                       // before the set starts this is just the old song
            if current == songs.last?.uri { nextSet(); return }
            // Spotify moved on to it by itself, so it was queued on another device or is a swapped release. The set carries on after it.
            if ranOut, strangers == 0 { strangers += 1; ending?.cancel(); expectedEnd = nil; return }
            if ranOut { nextSet(); return }
            if before?.track.uri == now.track.uri, strangers > 0 { return }
            note("something else was played, DJ off"); stop(); return
        }
        sawSet = true; strangers = 0; stuck?.cancel()
        // Skipped past the end, with the media keys for example: Spotify goes back to the first song, or to the start of the last, and waits there.
        let atFirst = song.uri == songs.first?.uri, pastEnd = now.paused && now.positionMs < 1000
            && (atFirst && current != nil && current != songs.first?.uri || current == songs.last?.uri && song.uri == current && reached > 3000 && expectedEnd == nil)
        if pastEnd {
            ending?.cancel()
            ending = Task { try? await Task.sleep(nanoseconds: 1_000_000_000); if !Task.isCancelled { nextSet() } }
            return
        }
        let moved = song.uri != current
        reached = now.positionMs; current = song.uri
        if !now.paused { warmUp() }
        ending?.cancel()
        // Spotify loaded the next song of the set but didn't start it. A pause by the listener comes later in a song.
        if now.paused, moved, now.positionMs < 1000, before?.paused == false {
            stuck = Task { try? await Task.sleep(nanoseconds: 1_500_000_000); if !Task.isCancelled, active, !speaking { note("the next song didn't start"); nudge(fromHere) } }
        }
        guard song.uri == songs.last?.uri else { expectedEnd = nil; return }
        if now.paused {
            if let e = expectedEnd, now.positionMs < 1000, abs(e.timeIntervalSinceNow) < 4 { nextSet() }
            expectedEnd = nil; return
        }
        let left = max(0, Double(now.track.durationMs - now.position(at: Date())) / 1000 - 0.5)
        expectedEnd = Date().addingTimeInterval(left)
        ending = Task {
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
            if !Task.isCancelled { nextSet() }
        }
    }
}

/// A natural voice that runs on this Mac: a bundled model and a small program that opens, writes one line of speech and closes.
struct NaturalVoice: Hashable {
    let id: String, name: String, speaker: Int
    static let all = [NaturalVoice(id: "natural:nicole", name: "Nicole", speaker: 2), NaturalVoice(id: "natural:bella", name: "Bella", speaker: 1), NaturalVoice(id: "natural:sarah", name: "Sarah", speaker: 3)]
    static var folder: URL? {
        guard let u = Bundle.main.resourceURL?.appendingPathComponent("Voice"), FileManager.default.isExecutableFile(atPath: u.appendingPathComponent("bin/sherpa-onnx-offline-tts").path) else { return nil }
        return u
    }

    /// nil if it fails or takes too long; the caller falls back to a Mac voice.
    func render(_ text: String, urgent: Bool, in folder: URL) async -> URL? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lowkey-\(UUID().uuidString).wav")
        let p = Process(), m = folder.appendingPathComponent("model").path
        p.executableURL = folder.appendingPathComponent("bin/sherpa-onnx-offline-tts")
        p.arguments = ["--kokoro-model=\(m)/model.int8.onnx", "--kokoro-voices=\(m)/voices.bin", "--kokoro-tokens=\(m)/tokens.txt", "--kokoro-data-dir=\(m)/espeak-ng-data",
                       "--num-threads=\(urgent ? 4 : 1)", "--sid=\(speaker)", "--output-filename=\(out.path)", text]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.qualityOfService = urgent ? .userInitiated : .background      // background work stays off the fast cores a game needs
        let ok: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                p.terminationHandler = { c.resume(returning: $0.terminationStatus == 0) }
                do { try p.run() } catch { p.terminationHandler = nil; c.resume(returning: false); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + (urgent ? 20 : 90)) { if p.isRunning { p.terminate() } }
            }
        } onCancel: { if p.isRunning { p.terminate() } }
        if ok, FileManager.default.fileExists(atPath: out.path) { Loudness.raise(out); return out }
        try? FileManager.default.removeItem(at: out); return nil
    }
}

/// Brings recorded speech up to about the loudness of mastered music.
enum Loudness {
    static let target: Float = 0.17                       // average level while talking, silence left out
    static func level(_ x: UnsafeBufferPointer<Float>) -> Float {
        let loud = x.filter { abs($0) > 0.01 }
        return loud.isEmpty ? 0 : (loud.reduce(Float(0)) { $0 + $1 * $1 } / Float(loud.count)).squareRoot()
    }
    /// Returns where the result is: the same file for a WAV, a new WAV for anything else.
    @discardableResult static func raise(_ url: URL) -> URL {
        guard let f = try? AVAudioFile(forReading: url), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: b)) != nil, let channels = b.floatChannelData else { return url }
        let n = Int(b.frameLength), now = level(UnsafeBufferPointer(start: channels[0], count: n))
        guard now > 0.001 else { return url }
        let gain = min(6, target / now)
        guard gain > 1 else { return url }
        for c in 0..<Int(b.format.channelCount) {
            for i in 0..<n {
                let v = channels[c][i] * gain, a = abs(v)
                // Peaks above 0.7 are rounded off rather than clipped.
                channels[c][i] = a <= 0.7 ? v : (v < 0 ? -1 : 1) * (0.7 + 0.28 * tanhf((a - 0.7) / 0.28))
            }
        }
        let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: b.format.sampleRate, AVNumberOfChannelsKey: Int(b.format.channelCount), AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        let temp = url.deletingPathExtension().appendingPathExtension("loud.wav")
        do {
            try { let o = try AVAudioFile(forWriting: temp, settings: pcm); try o.write(from: b) }()
            guard url.pathExtension == "wav" else { try? FileManager.default.removeItem(at: url); return temp }
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch { try? FileManager.default.removeItem(at: temp) }
        return url
    }
}

/// Voices made by ElevenLabs with the listener's own key. The words of each line are sent there.
@MainActor final class ElevenLabs: ObservableObject {
    struct Voice: Hashable, Identifiable { let id: String, name: String }
    static let jessica = Voice(id: "cgSgspJ2msm6clMCkdW9", name: "Jessica")
    static let starters = [jessica, Voice(id: "pFZP5JQG7iQjIQuC4Bku", name: "Lily"), Voice(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah"), Voice(id: "hpp4J3VqNfWAUOO0d1Us", name: "Bella"), Voice(id: "XrExE9yKIg1WjnnlVkGX", name: "Matilda")]
    static var keychain: KeychainTokenStore { KeychainTokenStore(name: "elevenlabs-key", label: "Lowkey ElevenLabs key", failure: "Couldn't save your key to the Keychain") }

    @Published private(set) var hasKey = false
    @Published private(set) var voices = starters
    @Published private(set) var problem: String?
    private var key: String? { didSet { hasKey = key != nil } }
    private let store: TokenStore, base: URL, session = SpotifyAuth.makeSession()

    /// True when the key comes from a .env file rather than from Settings.
    @Published private(set) var fromFile = false

    /// A key pasted in Settings wins over the one in `file`.
    init(store: TokenStore, file: URL? = nil, base: URL = URL(string: "https://api.elevenlabs.io")!) {
        self.store = store; self.base = base
        key = store.load()
        if key == nil, let file, let k = Self.key(in: file) { key = k; fromFile = true }
        hasKey = key != nil
    }
    /// Lowkey's own folder first, then beside the app.
    static var envFile: URL {
        let own = URL.applicationSupportDirectory.appendingPathComponent("Lowkey/.env")
        return FileManager.default.fileExists(atPath: own.path) ? own : Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".env")
    }
    static func key(in file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = line.dropFirst(7).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "="), line[..<eq].trimmingCharacters(in: .whitespaces) == "ELEVENLABS_API_KEY" else { continue }
            let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return v.isEmpty ? nil : v
        }
        return nil
    }

    /// Checks the key with ElevenLabs before keeping it.
    func connect(_ text: String) async -> Bool {
        let k = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return false }
        problem = nil
        do {
            let (data, code) = try await send("v1/voices", key: k)
            // A key limited to speech can't list voices, but it can still talk.
            guard code == 200 || (code == 401 && Self.reason(data).contains("missing_permissions")) else { problem = Self.explain(code, data); return false }
            if code == 200 { read(data) }
            try store.save(k); key = k; fromFile = false; return true
        } catch let e as AppError { problem = e.message } catch { problem = "Couldn't reach ElevenLabs. Check your connection and try again." }
        return false
    }
    func disconnect() { store.clear(); key = nil; fromFile = false; voices = Self.starters; problem = nil }
    func loadVoices() async {
        guard let key, let (data, code) = try? await send("v1/voices", key: key), code == 200 else { return }
        read(data)
    }
    private func read(_ data: Data) {
        struct List: Decodable { struct V: Decodable { let voice_id: String, name: String }; let voices: [V] }
        guard let l = try? JSONDecoder().decode(List.self, from: data), !l.voices.isEmpty else { return }
        voices = l.voices.map { Voice(id: $0.voice_id, name: $0.name.components(separatedBy: " - ")[0]) }
    }

    /// nil if it can't be done; `problem` then says why.
    func render(_ text: String, voice: String) async -> URL? {
        guard let key else { return nil }
        do {
            var (data, code) = try await speak(text, voice: voice, model: "eleven_v4", key: key)
            // An account or voice without the newest model can still use the older one.
            if [400, 403, 404, 422].contains(code) { (data, code) = try await speak(text, voice: voice, model: "eleven_multilingual_v2", key: key) }
            guard code == 200, !data.isEmpty else { problem = Self.explain(code, data); return nil }
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("lowkey-\(UUID().uuidString).mp3")
            try data.write(to: out)
            guard (try? AVAudioFile(forReading: out)) != nil else {
                try? FileManager.default.removeItem(at: out); problem = "ElevenLabs sent something that isn't audio."; return nil
            }
            problem = nil
            return Loudness.raise(out)
        } catch {
            if !Task.isCancelled { problem = "Couldn't reach ElevenLabs. Check your connection." }
            return nil
        }
    }
    private func speak(_ text: String, voice: String, model: String, key: String) async throws -> (Data, Int) {
        try await send("v1/text-to-speech/\(voice)", key: key, body: ["text": text, "model_id": model])
    }
    private func send(_ path: String, key: String, body: [String: Any]? = nil) async throws -> (Data, Int) {
        var q = URLRequest(url: base.appendingPathComponent(path)); q.timeoutInterval = 12
        q.setValue(key, forHTTPHeaderField: "xi-api-key")
        if let body { q.httpMethod = "POST"; q.setValue("application/json", forHTTPHeaderField: "Content-Type"); q.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, r) = try await session.data(for: q)
        return (data, (r as? HTTPURLResponse)?.statusCode ?? 0)
    }
    private static func reason(_ data: Data) -> String { String(decoding: data.prefix(2000), as: UTF8.self).lowercased() }
    private static func explain(_ code: Int, _ data: Data) -> String {
        let r = reason(data)
        if r.contains("quota") || r.contains("insufficient_credits") { return "You've used up this month's ElevenLabs credits." }
        if r.contains("missing_permissions") { return "This key isn't allowed to make speech. Turn on Text to Speech for it at ElevenLabs." }
        if code == 402 || r.contains("paid_plan") || r.contains("free_users") { return "ElevenLabs needs a paid plan for this voice. Pick another one." }
        if code == 401 { return "ElevenLabs didn't accept this key." }
        if code == 404 || r.contains("voice_not_found") { return "This voice is no longer available. Pick another one." }
        if code == 429 { return "ElevenLabs is busy. Try again in a moment." }
        return "ElevenLabs couldn't make this line (error \(code))."
    }
}

/// Speaks with an ElevenLabs voice, then a natural voice made on this Mac, then a Mac voice: the first that works.
@MainActor final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private lazy var synth: AVSpeechSynthesizer = { let s = AVSpeechSynthesizer(); s.delegate = self; return s }()
    private var done: CheckedContinuation<Void, Never>?
    private var line: ObjectIdentifier?          // the utterance or recording being waited for
    private var limit: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var ready: (key: String, task: Task<URL?, Never>, urgent: Bool)?
    var folder = NaturalVoice.folder
    var eleven: ElevenLabs?

    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { $0.quality.rawValue != $1.quality.rawValue ? $0.quality.rawValue > $1.quality.rawValue : $0.name < $1.name }
    }
    private static var saved: String? { UserDefaults.standard.string(forKey: "hostVoice3") }
    static let cloud = "eleven:"
    /// Removes recordings left by a run that was closed before it could.
    static func tidy() {
        let dir = FileManager.default.temporaryDirectory
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("lowkey-") && ["wav", "mp3"].contains(f.pathExtension) { try? FileManager.default.removeItem(at: f) }
    }
    static var macVoice: AVSpeechSynthesisVoice? {
        if let id = saved, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return voices.first { $0.quality != .default && $0.gender == .female } ?? voices.first { $0.quality != .default }
            ?? AVSpeechSynthesisVoice(language: "en-US") ?? voices.first
    }
    static var chosenID: String { saved ?? cloud + ElevenLabs.jessica.id }
    private var cloudVoice: String? {
        guard eleven?.hasKey == true, Self.chosenID.hasPrefix(Self.cloud) else { return nil }
        return String(Self.chosenID.dropFirst(Self.cloud.count))
    }
    private var natural: NaturalVoice? {
        guard folder != nil else { return nil }
        if Self.chosenID.hasPrefix(Self.cloud) { return NaturalVoice.all[0] }
        return NaturalVoice.all.first { $0.id == Self.chosenID }
    }
    private func key(_ text: String) -> String { "\(Self.chosenID)|\(cloudVoice != nil)|\(text)" }

    /// Generates the line ahead of time. Only one is kept.
    func prepare(_ text: String, urgent: Bool) async {
        let online = cloudVoice, local = natural, folder = folder, eleven = eleven, key = key(text)
        guard online != nil || local != nil else { return }
        // A line being made on this Mac is restarted at full speed when it's needed now. An online one is already as fast as it gets.
        if ready?.key != key || (online == nil && urgent && ready?.urgent == false && !finished.contains(key)) {
            drop()
            ready = (key, Task {
                if let online, let u = await eleven?.render(text, voice: online) { return u }
                guard !Task.isCancelled, let local, let folder else { return nil }
                return await local.render(text, urgent: urgent, in: folder)
            }, urgent)
        }
        if await ready?.task.value != nil { finished = [key] }
    }
    private var finished: Set<String> = []
    private func drop() {
        guard let r = ready else { return }
        ready = nil; finished = []; r.task.cancel()
        Task { if let u = await r.task.value { try? FileManager.default.removeItem(at: u) } }
    }

    func say(_ text: String, volume: Double) async {
        hush()
        var file: URL?
        await prepare(text, urgent: true)
        if ready?.key == key(text) { file = await ready?.task.value; if file == nil { drop() } }
        defer { if file != nil { drop() } }
        await withCheckedContinuation { c in
            done = c
            if let file, let p = try? AVAudioPlayer(contentsOf: file) {
                player = p; p.delegate = self; p.volume = Float(volume); line = ObjectIdentifier(p); p.play()
            } else {
                let u = AVSpeechUtterance(string: text); u.voice = Self.macVoice; u.volume = Float(volume); u.postUtteranceDelay = 0.15
                u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92; u.pitchMultiplier = 0.96
                line = ObjectIdentifier(u); synth.speak(u)
            }
            // If the system never reports back, the music must still go on.
            limit = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                if !Task.isCancelled { self?.hush() }
            }
        }
    }
    var talking: Bool { done != nil }
    func hush() { if done != nil { player?.stop(); synth.stopSpeaking(at: .immediate); finish() } }
    private func finish() { limit?.cancel(); line = nil; player = nil; let d = done; done = nil; d?.resume() }
    private func ended(_ id: ObjectIdentifier) { if id == line { finish() } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { let id = ObjectIdentifier(u); Task { @MainActor in self.ended(id) } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { let id = ObjectIdentifier(u); Task { @MainActor in self.ended(id) } }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) { let id = ObjectIdentifier(p); Task { @MainActor in self.ended(id) } }
}

struct PlaySnapshot { let uri: String, title: String, paused: Bool, positionMs: Int }

/// Watches a set start. Spotify can report a song as playing and then drop back to paused, so this keeps pressing play until
/// the song has really been moving for a while, and only then lets go.
@MainActor struct StartWatch {
    var look: () async -> PlaySnapshot?
    var resume: () -> Void, toggle: () -> Void, resend: () -> Void
    var wanted: () -> Bool                      // false once the listener or the host has moved on
    var note: (String) -> Void = { _ in }
    var patience = 5.0                          // seconds before asking again for a song that hasn't come
    static let step = 0.4, steady = 3.0, limit = 20.0

    /// False if the song never played.
    @discardableResult func run(set: [Track], old: String?) async -> Bool {
        var moving = 0.0, last: PlaySnapshot?, presses = 0, sincePress = 9.0, resent = false, t = 0.0
        while t < Self.limit {
            try? await Task.sleep(nanoseconds: UInt64(Self.step * 1e9)); t += Self.step; sincePress += Self.step
            guard !Task.isCancelled, wanted() else { note("stopped watching"); return true }
            let s = await look()
            guard !Task.isCancelled, wanted() else { note("stopped watching"); return true }
            defer { last = s }
            // Songs can be swapped for another release of the same one, so anything other than the old song counts too.
            guard let s, set.contains(where: { $0.uri == s.uri || $0.title == s.title }) || s.uri != old else {
                moving = 0
                if t >= patience, !resent { resent = true; note("song not there after \(patience)s, asking again"); resend() }
                continue
            }
            if !s.paused, let last, last.uri == s.uri, s.positionMs > last.positionMs {
                moving += Self.step
                if moving >= Self.steady { note("playing steadily after \(presses) presses"); return true }
                continue
            }
            moving = 0
            guard sincePress >= 1.2, s.paused || (last.map { $0.uri == s.uri && $0.positionMs == s.positionMs } ?? false) else { continue }
            presses += 1; sincePress = 0
            note("\(s.paused ? "paused" : "stuck") at \(s.positionMs)ms, press \(presses)")
            // Every other time, do exactly what the play button does.
            if s.paused, presses % 2 == 0 { toggle() } else { resume() }
        }
        note("gave up after \(presses) presses"); return false
    }
}

/// A short record of how the host's last sets started, kept on this Mac to find playback problems. No songs or account details.
enum StartLog {
    static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Lowkey-host.log")
    static func add(_ s: String) {
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = (old.split(separator: "\n").suffix(150).map(String.init) + ["\(Date().formatted(.iso8601)) \(s)"]).joined(separator: "\n") + "\n"
        try? lines.write(to: file, atomically: true, encoding: .utf8)
    }
}

struct HostVoiceRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var eleven: ElevenLabs
    @State private var voice = Speaker.chosenID
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var sampling = false
    @State private var key = ""
    @State private var checking = false
    private var online: Bool { voice.hasPrefix(Speaker.cloud) }
    private var onlineVoices: [ElevenLabs.Voice] {
        let id = String(voice.dropFirst(Speaker.cloud.count))
        guard online, !eleven.voices.contains(where: { $0.id == id }) else { return eleven.voices }
        return [ElevenLabs.starters.first { $0.id == id } ?? .init(id: id, name: "Your chosen voice")] + eleven.voices
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("DJ voice", selection: Binding(get: { voice }, set: { voice = $0; UserDefaults.standard.set($0, forKey: "hostVoice3") })) {
                    Section("ElevenLabs") { ForEach(onlineVoices) { Text($0.name).tag(Speaker.cloud + $0.id) } }
                    if NaturalVoice.folder != nil { Section("Made on this Mac") { ForEach(NaturalVoice.all, id: \.id) { Text($0.name).tag($0.id) } } }
                    Section("Mac voices") { ForEach(voices, id: \.identifier) { Text($0.name + ($0.quality == .default ? "" : $0.quality == .premium ? " (premium)" : " (enhanced)")).tag($0.identifier) } }
                }
                .labelsHidden().fixedSize()
                Button(sampling ? "One moment" : "Hear it") { sampling = true; Task { await model.sampleVoice(); sampling = false } }.buttonStyle(PillButton()).disabled(sampling || (online && !eleven.hasKey))
                if online, eleven.hasKey { Button(eleven.fromFile ? "Use another key" : "Remove key") { eleven.disconnect() }.buttonStyle(.plain).font(.note).foregroundStyle(Ink.dim) }
            }
            if online, !eleven.hasKey {
                HStack(spacing: 10) {
                    SecureField("ElevenLabs API key", text: $key, prompt: Text("Paste your ElevenLabs API key").foregroundColor(Ink.dim))
                        .textFieldStyle(.plain).labelsHidden().font(.system(size: 13, design: .monospaced)).onSubmit(connect)
                        .padding(.horizontal, 12).frame(height: 34).background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.art))
                        .overlay(RoundedRectangle(cornerRadius: Radius.art).strokeBorder(Ink.line))
                    Button(checking ? "Checking" : "Connect", action: connect).buttonStyle(PillButton()).disabled(checking || key.isEmpty)
                }
                Link("Get a key from ElevenLabs", destination: URL(string: "https://elevenlabs.io/app/settings/api-keys")!).font(.note).foregroundStyle(Ink.accent)
            }
            if online, let p = eleven.problem { Text(p).font(.note).foregroundStyle(Ink.accent).fixedSize(horizontal: false, vertical: true) }
            Text(!online ? "This voice is made on your Mac, so nothing is sent anywhere."
                 : eleven.hasKey ? "Your DJ's lines, including song, artist and playlist names, are sent to ElevenLabs and use your credits there." + (eleven.fromFile ? " The key comes from your .env file." : "")
                 : "Until you add a key, your DJ uses a simpler voice made on your Mac. Your key is kept in your Keychain.")
                .font(.note).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { voices = Speaker.voices }
        .task { await eleven.loadVoices() }
    }
    private func connect() {
        guard !checking, !key.isEmpty else { return }
        checking = true
        Task { if await eleven.connect(key) { key = "" }; checking = false }
    }
}
