import AudioToolbox
import AVFoundation
import SwiftUI

// MARK: settings
/// Everything in Settings > Audio, kept on this Mac.
@MainActor final class AudioPrefs: ObservableObject {
    static let bands = [60.0, 150, 400, 1000, 2400, 15000], reach = 12.0      // Hz, and dB up or down
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0, 0]), ("Bass boost", [6, 4, 1, 0, 0, 0]), ("Bass cut", [-6, -4, -1, 0, 0, 0]), ("Treble boost", [0, 0, 0, 1, 3, 6]),
        ("Vocals", [-2, -1, 2, 4, 3, 0]), ("Electronic", [5, 3, -1, 0, 2, 4]), ("Hip-hop", [5, 4, 0, -1, 1, 2]), ("Rock", [4, 2, -1, 1, 3, 4]), ("Small speakers", [-4, 2, 3, 2, 2, 1])]

    @Published var fade: Double { didSet { store(fade, "audioFade") } }                  // seconds, 0 is off
    @Published var even: Bool { didSet { store(even, "audioEven") } }
    @Published var mono: Bool { didSet { store(mono, "audioMono") } }
    @Published var eqOn: Bool { didSet { store(eqOn, "audioEQ") } }
    @Published var gains: [Double] { didSet { store(gains, "audioGains") } }
    @Published var hostLevel: Double { didSet { store(hostLevel, "audioHost") } }
    /// How many songs play between the DJ's introductions, 0 if the DJ never talks.
    @Published var talkEvery: Int { didSet { if talkEvery != oldValue { store(talkEvery, "djTalkEvery"); talkChanged() } } }
    static let talk = [5, 10, 15, 0]
    var changed: () -> Void = {}, talkChanged: () -> Void = {}
    private let keep: Bool

    init(keep: Bool) {
        self.keep = keep
        let d = UserDefaults.standard
        func get<T>(_ k: String, _ other: T) -> T { keep ? d.object(forKey: k) as? T ?? other : other }
        fade = min(12, max(0, get("audioFade", 0.0))); even = get("audioEven", false); mono = get("audioMono", false); eqOn = get("audioEQ", false)
        let g = get("audioGains", [Double](repeating: 0, count: 6)); gains = g.count == 6 ? g.map { min(Self.reach, max(-Self.reach, $0)) } : [0, 0, 0, 0, 0, 0]
        hostLevel = get("audioHost", 1.0)
        let t = get("djTalkEvery", 5); talkEvery = Self.talk.contains(t) ? t : 5
    }
    private func store(_ v: Any, _ k: String) { if keep { UserDefaults.standard.set(v, forKey: k) }; changed() }
    var preset: String { Self.presets.first { $0.gains == gains }?.name ?? "Custom" }
}

// MARK: fading
/// Turns the volume down as a song ends and up as the next one begins. Sleeps the rest of the time.
@MainActor final class Fader {
    var seconds: () -> Double = { 0 }
    var apply: (Double) -> Void = { _ in }
    private(set) var gain = 1.0
    private var uri = "", rising = false, lowAt = Date.distantPast, now: NowPlaying?
    private var task: Task<Void, Never>?

    static func gain(at s: Double, of total: Double, fade: Double, rising: Bool) -> Double {
        let f = min(fade, total / 4)
        guard f > 0 else { return 1 }
        let x = min((total - s) / f, rising ? s / f : 1)
        return sin(min(1, max(0, x)) * .pi / 2)
    }
    /// Called with every player update.
    func update(_ n: NowPlaying?) {
        task?.cancel(); now = n
        guard let n, !n.paused, seconds() > 0 else { set(1); if let n, n.track.uri != uri { uri = n.track.uri; rising = false }; return }
        // Only a song that follows a faded one starts quietly. One that was picked starts at full volume.
        if n.track.uri != uri || n.positionMs < 1500 { rising = Date().timeIntervalSince(lowAt) < 3 }
        uri = n.track.uri
        task = Task { [weak self] in
            while !Task.isCancelled, let wait = self?.step() { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
    }
    /// Sets the volume for this moment. Returns how long nothing will change.
    private func step() -> Double? {
        guard let n = now else { return nil }
        let total = Double(n.track.durationMs) / 1000, s = Double(n.position(at: Date())) / 1000, f = min(seconds(), total / 4)
        guard total > 0, f > 0 else { set(1); return nil }
        let g = Self.gain(at: s, of: total, fade: f, rising: rising)
        if total - s < f, g < 0.75 { lowAt = Date() }
        set(g)
        if s >= total { return nil }
        return g < 1 ? 0.1 : max(0.1, total - f - s)
    }
    private func set(_ g: Double) { if g != gain { gain = g; apply(g) } }
}

// MARK: playing files
/// Plays one file through Lowkey's own chain: mono, equaliser, limiter.
@MainActor final class Deck {
    let file: AVAudioFile, engine = AVAudioEngine()
    var ended: () -> Void = {}
    private(set) var isPlaying = false
    private let node = AVAudioPlayerNode(), fold = AVAudioMixerNode(), eq = AVAudioUnitEQ(numberOfBands: AudioPrefs.bands.count)
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
                                                                                                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private var base = 0.0, since = Date(), run = 0, mono = false, queued = false
    private var watch: NSObjectProtocol?

    var duration: Double { Double(file.length) / file.processingFormat.sampleRate }
    var volume = 1.0 { didSet { engine.mainMixerNode.outputVolume = Float(volume) } }

    init(_ url: URL) throws {
        file = try AVAudioFile(forReading: url)
        guard file.length > 0 else { throw AppError(message: "") }
        for n in [node, fold, eq, limiter] { engine.attach(n) }
        for (i, hz) in AudioPrefs.bands.enumerated() {
            let b = eq.bands[i]; b.frequency = Float(min(hz * (i == 0 ? 1.6 : i == 5 ? 0.65 : 1), file.processingFormat.sampleRate * 0.45))      // shelves reach their full gain at the labelled pitch; b.bandwidth = 1.2
            b.filterType = i == 0 ? .lowShelf : i == AudioPrefs.bands.count - 1 ? .highShelf : .parametric
            b.bypass = false          // last, because setting the type turns the band off again
        }
        wire()
        // Headphones plugged in or another output chosen: the system stops the engine, so carry on from the same place.
        watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
    }
    deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }

    private func wire() {
        let f = file.processingFormat, one = AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: 1)!
        let out = mono ? one : f
        engine.connect(node, to: fold, format: f); engine.connect(fold, to: eq, format: out); engine.connect(eq, to: limiter, format: out); engine.connect(limiter, to: engine.mainMixerNode, format: out)
    }
    private func rebuild() {
        let at = min(base + (isPlaying ? Date().timeIntervalSince(since) : 0), duration), playing = isPlaying
        isPlaying = false; run += 1; node.stop(); engine.stop(); wire(); base = at; queued = false
        if playing { play() }
    }
    func apply(_ p: AudioPrefs, level: Double?) {
        for (i, g) in p.gains.enumerated() { eq.bands[i].gain = p.eqOn ? Float(g) : 0 }
        eq.globalGain = p.even ? Float(level ?? 0) : 0
        if p.mono != mono { mono = p.mono; rebuild() }
    }

    var currentTime: Double {
        get {
            guard isPlaying else { return base }
            if let t = node.lastRenderTime, t.isSampleTimeValid, let p = node.playerTime(forNodeTime: t) { return min(duration, base + max(0, Double(p.sampleTime) / p.sampleRate)) }
            return min(duration, base + Date().timeIntervalSince(since))
        }
        set {
            let playing = isPlaying
            isPlaying = false; run += 1; node.stop(); queued = false; base = min(max(0, newValue), duration)
            if playing { play() }
        }
    }
    @discardableResult func play() -> Bool {
        guard !isPlaying else { return true }
        if !queued {
            let rate = file.processingFormat.sampleRate, from = min(AVAudioFramePosition(base * rate), file.length - 1)
            run += 1; let mine = run
            node.scheduleSegment(file, startingFrame: max(0, from), frameCount: AVAudioFrameCount(file.length - max(0, from)), at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.run == mine, self.isPlaying else { return }
                    self.isPlaying = false; self.base = self.duration; self.engine.pause(); self.ended()
                }
            }
            queued = true
        }
        do { if !engine.isRunning { try engine.start() } } catch { return false }
        node.play(); since = Date(); isPlaying = true
        return true
    }
    /// Stops the whole chain, so a paused song costs nothing.
    func pause() { guard isPlaying else { return }; let at = currentTime; isPlaying = false; run += 1; node.stop(); queued = false; base = at; engine.pause() }
    func stop() { isPlaying = false; run += 1; node.stop(); engine.stop() }
}

/// How far a file is from a comfortable level, from short samples taken across it.
enum Evenness {
    static let target = -16.0           // dB, average level while there is sound
    static func correction(_ url: URL) async -> Double? {
        await Task.detached(priority: .utility) { () -> Double? in
            guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return nil }
            let n = AVAudioFrameCount(min(Double(f.length), f.processingFormat.sampleRate / 2)), slices = min(24, max(1, Int(f.length / Int64(n))))
            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n) else { return nil }
            var powers: [Double] = []
            for i in 0..<slices {
                f.framePosition = (f.length - Int64(n)) * Int64(i) / Int64(max(1, slices - 1))
                guard (try? f.read(into: b, frameCount: n)) != nil, let c = b.floatChannelData, b.frameLength > 0 else { continue }
                var sum = 0.0
                for ch in 0..<Int(b.format.channelCount) { for k in 0..<Int(b.frameLength) { let v = Double(c[ch][k]); sum += v * v } }
                let p = sum / Double(Int(b.frameLength) * Int(b.format.channelCount))
                if p > 1e-5 { powers.append(p) }                     // silence doesn't count
            }
            guard !powers.isEmpty else { return 0 }
            return min(9, max(-12, target - 10 * log10(powers.reduce(0, +) / Double(powers.count))))
        }.value
    }
}

// MARK: settings view
struct AudioSettings: View {
    @ObservedObject var audio: AudioPrefs
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            row("Fade between songs", "Each song fades out and the next fades in. Works for Spotify and your own songs.") {
                HStack(spacing: 8) {
                    Slide(value: audio.fade / 12, step: 1.0 / 12, label: "Fade between songs", spoken: audio.fade == 0 ? "Off" : "\(Int(audio.fade)) seconds",
                          changed: { set($0) }, ended: { set($0) }).frame(width: 150)
                    Text(audio.fade == 0 ? "Off" : "\(Int(audio.fade)) s").font(.item).monospacedDigit().foregroundStyle(Ink.text).frame(width: 34, alignment: .trailing)
                }
            }
            row("DJ volume", "How loud your DJ is compared with the music.") {
                Picker("DJ volume", selection: $audio.hostLevel) { Text("Quieter").tag(0.6); Text("Normal").tag(1.0); Text("Louder").tag(1.6) }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            row("How often the DJ talks", audio.talkEvery == 0 ? "Your DJ picks the music without saying anything." : "About every \(audio.talkEvery) songs. A change starts with the next set.") {
                Picker("How often the DJ talks", selection: $audio.talkEvery) { Text("Often").tag(5); Text("Less").tag(10); Text("Rarely").tag(15); Text("Never").tag(0) }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            row("Streaming quality", "Spotify sets this for players like Lowkey, and it can't be changed here.") { Text("Automatic").font(.item).foregroundStyle(Ink.text) }
            Rectangle().fill(Ink.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("Songs on this Mac").font(.system(size: 14, weight: .bold)).foregroundStyle(Ink.text).accessibilityAddTraits(.isHeader)
                Text("Spotify doesn't let other apps change its sound, so these don't affect Spotify songs.")
            }
            toggle("Even out volume", "Brings quiet and loud songs to a similar level.", $audio.even)
            toggle("Mono audio", "Plays the same sound in both ears.", $audio.mono)
            toggle("Equaliser", "Drag a bar up or down, or choose a preset.", $audio.eqOn)
            if audio.eqOn { equaliser }
        }
    }
    private func set(_ v: Double) { let s = (v * 12).rounded(); if s != audio.fade { audio.fade = s } }

    private func row<C: View>(_ title: String, _ note: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) { Text(title).font(.item).foregroundStyle(Ink.text); Text(note).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
            control()
        }
    }
    private func toggle(_ title: String, _ note: String, _ on: Binding<Bool>) -> some View {
        row(title, note) { Toggle(title, isOn: on).toggleStyle(.switch).labelsHidden() }.accessibilityElement(children: .combine)
    }
    private var equaliser: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Preset", selection: Binding(get: { audio.preset }, set: { n in if let p = AudioPrefs.presets.first(where: { $0.name == n }) { audio.gains = p.gains } })) {
                ForEach(AudioPrefs.presets, id: \.name) { Text($0.name).tag($0.name) }
                if audio.preset == "Custom" { Text("Custom").tag("Custom") }
            }
            .labelsHidden().fixedSize()
            HStack(spacing: 0) {
                ForEach(Array(AudioPrefs.bands.enumerated()), id: \.offset) { i, hz in
                    BandBar(gain: Binding(get: { audio.gains[i] }, set: { audio.gains[i] = $0 }), name: hz >= 1000 ? "\((hz / 1000).formatted()) kHz" : "\(Int(hz)) Hz").frame(maxWidth: .infinity)
                }
            }
        }
        .padding(14).background(Ink.base.opacity(0.5), in: RoundedRectangle(cornerRadius: Radius.art))
    }
}

private struct BandBar: View {
    @Binding var gain: Double
    let name: String
    private let tall: CGFloat = 120
    var body: some View {
        let reach = AudioPrefs.reach, y = tall / 2 - CGFloat(gain / reach) * (tall / 2 - 8)
        VStack(spacing: 6) {
            Text(gain == 0 ? "0" : String(format: "%+.0f", gain)).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(gain == 0 ? Ink.dim : Ink.text)
            ZStack(alignment: .top) {
                Capsule().fill(Ink.track).frame(width: 4, height: tall)
                Capsule().fill(Ink.accent).frame(width: 4, height: abs(y - tall / 2)).offset(y: min(y, tall / 2))
                Rectangle().fill(Ink.dim.opacity(0.6)).frame(width: 12, height: 1).offset(y: tall / 2)
                Circle().fill(Ink.text).frame(width: 16, height: 16).offset(y: y - 8)
            }
            .frame(width: 44, height: tall).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let v = (Double((tall / 2 - d.location.y) / (tall / 2 - 8)) * reach).rounded(), new = min(reach, max(-reach, v)) + 0
                if new != gain { gain = new }
            })
            Text(name).font(.system(size: 11)).foregroundStyle(Ink.dim)
        }
        .accessibilityElement().accessibilityLabel(name).accessibilityValue("\(Int(gain)) decibels")
        .accessibilityAdjustableAction { gain = min(reach, max(-reach, gain + ($0 == .increment ? 1 : -1))) }
    }
}
