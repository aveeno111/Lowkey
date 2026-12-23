import SwiftUI

// MARK: player bar
/// The cover fills the left end and its colours spread across the bar. Transport in the middle, queue and volume on the right.
struct PlayerBar: View {
    static let height: CGFloat = 92
    @ObservedObject var model: AppModel
    let ticking: Bool, wash: [Color]
    @Environment(\.accent) private var accent

    var body: some View {
        CentredBar {
            current
            VStack(spacing: 3) {
                Transport(model: model)
                if onAir { LiveRow(on: model.now?.paused == false, connected: model.now?.paused == false && (model.radio.connected || model.demo)) } else { SeekRow(model: model, now: model.now, ticking: ticking).id(model.now?.track.uri) }
            }
            .disabled(!model.canControl || model.now == nil)
            HStack(spacing: 6) {
                HostSwitch(model: model, host: model.host)
                IconButton(symbol: "quote.bubble", label: model.lyricsOpen ? "Hide lyrics" : "Show lyrics", size: 15, box: 32, on: model.lyricsOpen) { model.lyricsOpen.toggle() }
                    .background(model.lyricsOpen ? Ink.track : .clear, in: Circle())
                IconButton(symbol: "list.bullet.rectangle", label: model.queueOpen ? "Hide queue" : "Show queue", size: 15, box: 32, on: model.queueOpen) { model.queueOpen.toggle() }
                    .background(model.queueOpen ? Ink.track : .clear, in: Circle())
                VolumeControl(model: model, volume: model.volume).disabled(!model.canControl)
            }
            .fixedSize().padding(.trailing, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
    }

    private var onAir: Bool { model.now?.track.isRadio == true }
    /// The artwork's own colours, strongest beside the cover and gone well before the volume control.
    private var backdrop: some View {
        ZStack {
            if model.now != nil {
                LinearGradient(colors: wash.count > 1 ? wash : [accent.opacity(0.35), accent.opacity(0.1)], startPoint: .leading, endPoint: .trailing)
                    .mask { LinearGradient(colors: [.black, .black.opacity(0.6), .black.opacity(0.18)], startPoint: .leading, endPoint: .trailing) }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var current: some View {
        HStack(spacing: 14) {
            if let t = model.now?.track {
                Group { if onAir, model.radioSong == nil, let s = model.radio.station { StationArt(station: s, side: Self.height) } else { Artwork(url: t.artworkURL, seed: t.title, side: Self.height, radius: 0) } }.contentShape(Rectangle()).contextMenu { SongMenu(model: model, track: t) }
                VStack(alignment: .leading, spacing: 3) {
                    ScrollingText(text: t.title, font: .systemFont(ofSize: 15, weight: .bold), color: Ink.text).help(t.title)
                    if model.canControl { ArtistLine(model: model, track: t, size: 13, color: Ink.text.opacity(0.75)) }
                    else { ScrollingText(text: "Starting player", font: .systemFont(ofSize: 13), color: Ink.text.opacity(0.75)) }
                }
                .contentShape(Rectangle()).contextMenu { SongMenu(model: model, track: t) }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(t.title), \(t.artist)").artistAction(model, t)
                SaveButton(model: model, track: (onAir ? model.radioSong : nil) ?? t, size: 15, box: 32)
            } else {
                Rectangle().fill(Ink.raised).frame(width: Self.height, height: Self.height)
                    .overlay { Image(systemName: "music.note").font(.system(size: 26)).foregroundStyle(Ink.dim) }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.canControl ? "Nothing playing" : "Starting player").font(.system(size: 15, weight: .bold)).lineLimit(1)
                    Text(model.canControl ? "Pick a song to begin" : "This takes a moment").font(.system(size: 13)).foregroundStyle(Ink.dim).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Shuffle, previous, play, next, repeat.
struct Transport: View {
    @ObservedObject var model: AppModel
    var body: some View {
        let onAir = model.now?.track.isRadio == true, shuffle = model.now?.shuffle ?? false, mode = model.now?.repeatMode ?? 0, paused = model.now?.paused ?? true
        return HStack(spacing: 10) {
            IconButton(symbol: "shuffle", label: shuffle ? "Turn shuffle off" : "Turn shuffle on", size: 14, box: 32, on: shuffle) { model.toggleShuffle() }.disabled(onAir)
            IconButton(symbol: "backward.fill", label: onAir ? "Previous station" : "Previous", size: 16, box: 34) { model.previous() }
            PlayButton(paused: paused) { model.togglePlay() }
            IconButton(symbol: "forward.fill", label: onAir ? "Next station" : "Next", size: 16, box: 34) { model.next() }
            IconButton(symbol: mode == 2 ? "repeat.1" : "repeat", label: ["Repeat is off", "Repeating all", "Repeating this song"][min(2, max(0, mode))], size: 14, box: 32, on: mode != 0) { model.cycleRepeat() }.disabled(onAir)
        }
    }
}

/// Three parts, with the middle one always exactly in the middle of the bar, whatever is beside it.
struct CentredBar: Layout {
    var gap: CGFloat = 20, leastSide: CGFloat = 330, widest: CGFloat = 560, least: CGFloat = 270
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 860, height: PlayerBar.height))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let right = subviews[2].sizeThatFits(.unspecified)
        let middle = min(widest, max(least, b.width - 2 * (max(leastSide, right.width) + gap)))
        let left = max(0, (b.width - middle) / 2 - gap)
        subviews[0].place(at: CGPoint(x: b.minX, y: b.midY), anchor: .leading, proposal: ProposedViewSize(width: left, height: b.height))
        subviews[1].place(at: CGPoint(x: b.midX, y: b.midY), anchor: .center, proposal: ProposedViewSize(width: middle, height: b.height))
        subviews[2].place(at: CGPoint(x: b.maxX, y: b.midY), anchor: .trailing, proposal: ProposedViewSize(right))
    }
}

/// Only there while the host is on: moving sound bars that turn into a "different set" button under the pointer.
private struct HostSwitch: View {
    @ObservedObject var model: AppModel
    @ObservedObject var host: Host
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accent) private var accent
    var body: some View {
        if host.active {
            let swap = hover && !host.speaking
            let title = host.speaking ? "DJ is up next" : "DJ is on. Click for a different set"
            Button { model.changeSet() } label: {
                ZStack {
                    SoundBars(moving: !still && (host.speaking || model.now?.paused == false), color: accent).frame(width: 18, height: 16).opacity(swap ? 0 : 1)
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 13, weight: .semibold)).foregroundStyle(accent).opacity(swap ? 1 : 0)
                }
                .frame(width: 32, height: 32).background(accent.opacity(swap ? 0.28 : 0.16), in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(host.speaking).onHover { hover = $0 }.help(title).accessibilityLabel(title)
            .onDisappear { hover = false }
        }
    }
}

/// Drawn by the system's compositor at a low frame rate, so the app does no work per frame, and stopped while the window can't be seen.
struct SoundBars: NSViewRepresentable {
    let moving: Bool, color: Color
    func makeNSView(context: Context) -> Bars { Bars() }
    func updateNSView(_ v: Bars, context: Context) { v.moving = moving; v.paint(color.solid(context.environment)) }

    final class Bars: NSView {
        var moving = false { didSet { if moving != oldValue { refresh() } } }
        private let bars = (0..<4).map { _ in CALayer() }
        private let rest: [CGFloat] = [0.45, 0.85, 0.6, 0.35]
        private var watch: NSObjectProtocol?
        override init(frame: NSRect) {
            super.init(frame: frame); wantsLayer = true
            for b in bars { b.cornerRadius = 1.5; layer?.addSublayer(b) }
        }
        required init?(coder: NSCoder) { fatalError() }
        func paint(_ c: NSColor) { for b in bars { b.backgroundColor = c.cgColor } }
        deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }       // clicks belong to the button
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let w: CGFloat = 3, gap = (bounds.width - 4 * w) / 3
            for (i, b) in bars.enumerated() {
                b.bounds = CGRect(x: 0, y: 0, width: w, height: bounds.height * rest[i])
                b.position = CGPoint(x: w / 2 + CGFloat(i) * (w + gap), y: bounds.midY)
            }
            CATransaction.commit(); refresh()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watch { NotificationCenter.default.removeObserver(watch) }
            watch = window.map { w in NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in self?.refresh() } }
            refresh()
        }
        var animating: Bool { bars[0].animation(forKey: "beat") != nil }
        private func refresh() {
            guard moving, let window, window.occlusionState.contains(.visible), bounds.height > 0 else { bars.forEach { $0.removeAnimation(forKey: "beat") }; return }
            guard !animating else { return }
            let steps: [[CGFloat]] = [[0.35, 0.9, 0.5, 0.75, 0.35], [0.9, 0.4, 1, 0.55, 0.9], [0.5, 0.8, 0.35, 0.95, 0.5], [0.75, 0.35, 0.65, 0.3, 0.75]]
            for (i, b) in bars.enumerated() {
                let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
                a.values = steps[i].map { $0 * bounds.height }; a.calculationMode = .cubic
                a.duration = [1.3, 1.1, 1.5, 1.2][i]; a.repeatCount = .infinity
                a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
                b.add(a, forKey: "beat")
            }
        }
    }
}

private struct PlayButton: View {
    let paused: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accent) private var accent
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 17, weight: .bold))
                .foregroundStyle(enabled ? Ink.base : Ink.dim).offset(x: paused ? 1.5 : 0)
                .frame(width: 42, height: 42).background(enabled ? accent : Ink.raised, in: Circle())
                .overlay { Circle().strokeBorder(Ink.text.opacity(hover && enabled ? 0.55 : 0), lineWidth: 2) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .help(paused ? "Play" : "Pause").accessibilityLabel(paused ? "Play" : "Pause")
    }
}

/// One tick per second of the song while it plays in a visible window, otherwise a single date.
private struct SongTicks: TimelineSchedule {
    let running: Bool, anchor: Date
    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next: Date? = running ? anchor.addingTimeInterval((start.timeIntervalSince(anchor)).rounded(.down)) : start
        return AnyIterator {
            defer { next = running ? next?.addingTimeInterval(1) : nil }
            return next
        }
    }
}

/// Recreated for every track, so a half-finished drag never carries over.
struct SeekRow: View {
    @ObservedObject var model: AppModel
    let now: NowPlaying?
    let ticking: Bool
    @State private var target: Double?

    var body: some View {
        let running = ticking && now?.paused == false
        // Lands just after each whole second of the song.
        let anchor = (now?.stamp ?? .distantPast).addingTimeInterval(0.02 - Double((now?.positionMs ?? 0) % 1000) / 1000)
        TimelineView(SongTicks(running: running, anchor: anchor)) { context in
            let total = max(0, now?.track.durationMs ?? 0)
            let at = now.map { $0.position(at: max(context.date, $0.stamp)) } ?? 0
            let ms = target.map { Int($0 * Double(total)) } ?? at
            HStack(spacing: 6) {
                time(now == nil ? "-:--" : clock(ms), .trailing, target == nil ? Ink.text.opacity(0.75) : Ink.text)
                Slide(value: total > 0 ? Double(at) / Double(total) : 0, step: total > 0 ? min(1, 5000 / Double(total)) : 0.05, thickness: 5,
                      label: "Song position", spoken: "\(clock(ms)) of \(clock(total))",
                      changed: { target = $0 }, ended: { [uri = now?.track.uri] v in
                          target = nil
                          if let uri, uri == model.now?.track.uri { model.seek(toMs: Int(v * Double(total))) }
                      })
                time(now == nil ? "-:--" : clock(total), .leading, Ink.text.opacity(0.75))
            }
        }
    }
    private func time(_ s: String, _ side: Alignment, _ color: Color) -> some View {
        Text(s).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(color).lineLimit(1)
            .frame(width: 46, alignment: side).accessibilityHidden(true)
    }
}

struct VolumeControl: View {
    let model: AppModel                      // only called, never read
    @ObservedObject var volume: VolumeState
    var width: CGFloat? = 104                // nil fills the space
    @State private var sent = -1.0
    @State private var audible = 0.5         // what unmuting returns to

    var body: some View {
        let v = volume.value, muted = v < 0.005
        HStack(spacing: 2) {
            IconButton(symbol: muted ? "speaker.slash.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill",
                       label: muted ? "Unmute" : "Mute", size: 14, box: 32) {
                if muted { model.setVolume(audible) } else { audible = v; model.setVolume(0) }
            }
            Slide(value: v, label: "Volume", spoken: "\(Int((v * 100).rounded())) percent",
                  changed: { new in
                      guard abs(new - sent) >= 0.02 || (new != sent && (new == 0 || new == 1)) else { return }
                      sent = new; model.setVolume(new)
                  },
                  ended: { new in
                      sent = -1; if new >= 0.005 { audible = new }
                      model.setVolume(new)
                  })
                .frame(width: width)
        }
        .onAppear { if v >= 0.005 { audible = v } }
    }
}

// MARK: queue
struct QueuePanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Now playing").font(.section).accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton(symbol: "xmark", label: "Close queue", size: 12, box: 28) { model.queueOpen = false }
            }
            .padding(.leading, 16).padding(.trailing, 10).frame(height: 52)
            if let t = model.now?.track {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        playing(t)
                        Text("Up next").font(.section).accessibilityAddTraits(.isHeader).padding(.top, 24).padding(.bottom, 8)
                        if model.queue.isEmpty {
                            Text(t.isRadio ? "This is live radio, so nothing is lined up." : "Nothing is lined up yet. Play an album or playlist to fill this list.")
                                .font(.note).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(Array(model.queue.enumerated()), id: \.offset) { QueueRow(model: model, track: $0.element) }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list").font(.system(size: 30)).foregroundStyle(Ink.dim).accessibilityHidden(true)
                    Text("Nothing playing").font(.item)
                    Text("Start a song and it will show up here with what comes next.").font(.note).foregroundStyle(Ink.dim).multilineTextAlignment(.center)
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func playing(_ t: Track) -> some View {
        Group { if t.isRadio, model.radioSong == nil, let s = model.radio.station { StationArt(station: s, side: 236, radius: Radius.card) } else { Artwork(url: t.artworkURL, seed: t.title, side: 236, radius: Radius.card) } }.contextMenu { SongMenu(model: model, track: t) }
        VStack(alignment: .leading, spacing: 3) {
            ScrollingText(text: t.title, font: .systemFont(ofSize: 18, weight: .bold), color: Ink.text).help(t.title)
            ArtistLine(model: model, track: t, size: 13.5, color: Ink.dim, weight: .medium)
        }
        .contentShape(Rectangle()).contextMenu { SongMenu(model: model, track: t) }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(t.title), \(t.artist)").artistAction(model, t).padding(.top, 12)
        if let c = model.playingCollection { SourceLink(title: c.title) { model.open(.collection(c)) }.padding(.top, 10) }
    }
}

private struct QueueRow: View {
    let model: AppModel, track: Track
    @State private var hover = false
    var body: some View {
        HStack(spacing: 10) {
            Artwork(url: track.artworkURL, seed: track.title, side: 40, radius: Radius.small)
            VStack(alignment: .leading, spacing: 2) {
                LongText(text: track.title, size: 13.5, color: Ink.text, moves: hover, weight: .medium)
                ArtistLine(model: model, track: track, size: 12, color: Ink.dim, moves: hover)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 52).contentShape(Rectangle()).onHover { hover = $0 }
        .contextMenu { SongMenu(model: model, track: track) }
        .help("\(track.title), \(track.artist)").accessibilityElement(children: .ignore).accessibilityLabel("\(track.title), \(track.artist)").artistAction(model, track)
    }
}

private struct SourceLink: View {
    let title: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text("Playing from \(title)").font(.note).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(hover ? Ink.text : Ink.dim).padding(.horizontal, 10).frame(height: 26)
            .background(Ink.raised, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help("Open \(title)")
    }
}
