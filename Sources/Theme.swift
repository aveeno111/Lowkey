import AppKit
import AVFoundation
import ImageIO
import SwiftUI

/// Lowkey's own look: cool charcoal cards, off-white text, one tangerine accent.
enum Ink {
    static let base = both(Color(red: 0.055, green: 0.059, blue: 0.071), Color(red: 0.945, green: 0.949, blue: 0.961))     // window
    static let card = both(Color(red: 0.094, green: 0.102, blue: 0.122), .white)                                           // sidebar, player, panels
    static let raised = both(Color(red: 0.145, green: 0.157, blue: 0.188), Color(red: 0.890, green: 0.898, blue: 0.918))   // hover, fields, secondary buttons
    static let line = both(.white.opacity(0.09), .black.opacity(0.10))
    static let track = both(.white.opacity(0.16), .black.opacity(0.14))                                                    // the empty part of a slider
    static let chip = both(.black.opacity(0.25), .white.opacity(0.65))                                                     // buttons that sit on artwork colours
    static let text = both(Color(red: 0.957, green: 0.961, blue: 0.973), Color(red: 0.086, green: 0.094, blue: 0.114))
    static let dim = both(Color(red: 0.655, green: 0.678, blue: 0.729), Color(red: 0.345, green: 0.365, blue: 0.412))
    static let accent = both(brand, Color(red: 0.690, green: 0.260, blue: 0.030))
    static let onAccent = both(onBrand, .white)
    /// The logo's own colours, the same in both.
    static let brand = Color(red: 1.0, green: 0.541, blue: 0.298), onBrand = Color(red: 0.13, green: 0.06, blue: 0.02)

    /// One colour for dark mode and one for light.
    static func both(_ dark: Color, _ light: Color) -> Color {
        let d = NSColor(dark), l = NSColor(light)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .aqua ? l : d })
    }
}
extension Color {
    /// The plain colour this is right now, for layers and drawing outside SwiftUI.
    func solid(_ e: EnvironmentValues) -> NSColor {
        let r = resolve(in: e)
        return NSColor(srgbRed: CGFloat(r.red), green: CGFloat(r.green), blue: CGFloat(r.blue), alpha: CGFloat(r.opacity))
    }
}
private struct AccentKey: EnvironmentKey { static let defaultValue = Ink.accent }
extension EnvironmentValues {
    /// Tangerine, except around the player, where it comes from the artwork.
    var accent: Color { get { self[AccentKey.self] } set { self[AccentKey.self] = newValue } }
}
enum Radius { static let card: CGFloat = 14, art: CGFloat = 10, small: CGFloat = 6 }

extension Font {
    static let hero = Font.system(size: 34, weight: .bold)
    static let page = Font.system(size: 26, weight: .bold)
    static let section = Font.system(size: 18, weight: .bold)
    static let item = Font.system(size: 13.5, weight: .medium)
    static let note = Font.system(size: 12)
}

func clock(_ ms: Int) -> String {
    let s = max(0, ms) / 1000
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Rounded text button.
struct PillButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .foregroundStyle(primary ? Ink.onAccent : Ink.text)
            .padding(.horizontal, 16).frame(height: 34)
            .background(primary ? Ink.accent : Ink.raised, in: Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1).contentShape(Capsule())
    }
}

struct IconButton: View {
    let symbol: String, label: String
    var size: CGFloat = 14, box: CGFloat = 32
    var on = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accent) private var accent
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .foregroundStyle(on ? accent : hover ? Ink.text : Ink.dim)
                .frame(width: box, height: box).background(hover && enabled ? Ink.raised : .clear, in: Circle())
                .opacity(enabled ? 1 : 0.4).contentShape(Circle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(label).accessibilityLabel(label)
    }
}

struct SaveButton: View {
    @ObservedObject var model: AppModel
    let track: Track
    var size: CGFloat = 13, box: CGFloat = 28
    var body: some View {
        let saved = model.savedURIs.contains(track.uri)
        if track.isLocal || track.isUnmatched || track.isRadio { Color.clear.frame(width: box, height: box) } else {
            IconButton(symbol: saved ? "heart.fill" : "heart", label: saved ? "Remove \(track.title) from Liked Songs" : "Save \(track.title) to Liked Songs", size: size, box: box, on: saved) { model.toggleSaved(track) }
        }
    }
}

// MARK: artwork
enum ArtStore {
    private static let cache: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 24 << 20; return c }()
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.httpMaximumConnectionsPerHost = 4
        c.timeoutIntervalForRequest = 15; c.timeoutIntervalForResource = 30        // station logos live on all sorts of servers
        return URLSession(configuration: c)
    }()
    /// Artwork from the web, or the picture embedded in a local song.
    private static func bytes(_ url: URL) async -> Data? {
        if url.isFileURL {
            guard let meta = try? await AVURLAsset(url: url).load(.commonMetadata),
                  let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: .commonIdentifierArtwork).first else { return nil }
            return try? await item.load(.dataValue)
        }
        guard url.scheme == "https" else { return nil }
        return try? await session.data(from: url).0
    }
    static func load(_ url: URL, _ px: Int) async -> CGImage? {
        let key = "\(px) \(url.absoluteString)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let data = await bytes(url), !Task.isCancelled,
              let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: px] as CFDictionary) else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
    /// A deep, muted version of the artwork's average colour, for page headers. White text stays readable on it.
    static func tint(_ url: URL?, seed: String) async -> Color {
        guard let url, let image = await load(url, 96) else { return header(Cover.angle(seed), 0.55, 0.36) }
        var p: [UInt8] = [0, 0, 0, 0]
        guard let c = CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Ink.raised }
        c.interpolationQuality = .medium; c.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let n = NSColor(red: CGFloat(p[0]) / 255, green: CGFloat(p[1]) / 255, blue: CGFloat(p[2]) / 255, alpha: 1)
        return header(n.hueComponent, min(0.65, n.saturationComponent * 1.2), min(0.40, max(0.22, n.brightnessComponent * 0.7)))
    }
    /// Deep in dark mode, pale in light, so the page's own text reads on either.
    static func header(_ hue: Double, _ sat: Double, _ bright: Double) -> Color {
        Ink.both(Color(hue: hue, saturation: sat, brightness: bright), Color(hue: hue, saturation: sat * 0.42, brightness: 0.95))
    }
}

/// What the player borrows from a cover: one lively colour that shows up on charcoal, and a soft run of its darker ones.
struct Palette {
    var accent = Ink.accent, wash: [Color] = []

    static func from(_ url: URL?, seed: String) async -> Palette {
        guard let url, let image = await ArtStore.load(url, 256) else { return Palette(accent: strong(hue: Cover.angle(seed), saturation: 0.55)) }
        return make(image)
    }
    static func make(_ image: CGImage) -> Palette {
        Palette(accent: accent(of: image), wash: wash(of: image))
    }
    private static func context(_ side: Int) -> CGContext? {
        let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.interpolationQuality = .high; return c
    }
    private static func accent(of image: CGImage) -> Color {
        let side = 32
        guard let c = context(side) else { return Ink.accent }
        c.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let p = c.data?.bindMemory(to: UInt8.self, capacity: side * side * 4) else { return Ink.accent }
        // Each pixel votes for its hue; strong, bright pixels count for more.
        var votes = [Double](repeating: 0, count: 24), hx = votes, hy = votes, sat = votes
        for i in 0..<(side * side) {
            let n = NSColor(red: CGFloat(p[i * 4]) / 255, green: CGFloat(p[i * 4 + 1]) / 255, blue: CGFloat(p[i * 4 + 2]) / 255, alpha: 1)
            let s = Double(n.saturationComponent), b = Double(n.brightnessComponent), h = Double(n.hueComponent)
            guard s > 0.2, b > 0.15 else { continue }
            let w = s * s * b, k = min(23, Int(h * 24))
            votes[k] += w; hx[k] += w * cos(h * 2 * .pi); hy[k] += w * sin(h * 2 * .pi); sat[k] += w * s
        }
        guard let k = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[k] > 4 else { return Ink.accent }      // a grey cover keeps the tangerine
        let h = atan2(hy[k], hx[k]) / (2 * .pi)
        return strong(hue: h < 0 ? h + 1 : h, saturation: sat[k] / votes[k])
    }
    static func strong(hue: Double, saturation: Double) -> Color { Ink.both(lively(hue: hue, saturation: saturation), deep(hue: hue, saturation: saturation)) }
    /// For light mode: dark enough to read on white and to carry white symbols, whatever the hue.
    static func deep(hue: Double, saturation: Double) -> Color {
        let s = min(0.9, max(0.6, saturation)); var b = 0.9
        while b > 0.2, luminance(hue, s, b) > 0.13 { b -= 0.02 }
        return Color(hue: hue, saturation: s, brightness: b)
    }
    /// Pale enough to read on charcoal and to carry dark symbols, whatever the hue.
    static func lively(hue: Double, saturation: Double) -> Color {
        var s = min(0.8, max(0.45, saturation))
        while s > 0.1, luminance(hue, s) < 0.38 { s -= 0.04 }
        return Color(hue: hue, saturation: s, brightness: 1)
    }
    static func luminance(_ h: Double, _ s: Double, _ b: Double = 1) -> Double {
        let n = NSColor(colorSpace: .sRGB, hue: h, saturation: s, brightness: b, alpha: 1)
        func l(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * l(n.redComponent) + 0.7152 * l(n.greenComponent) + 0.0722 * l(n.blueComponent)
    }
    /// Average colours from the cover's right edge to its left, so the bar carries on from where the picture ends. Dark enough for white text, or pale enough for dark text in light mode.
    private static func wash(of image: CGImage) -> [Color] {
        let n = 5
        guard let c = context(n) else { return [] }
        c.interpolationQuality = .medium; c.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let p = c.data?.bindMemory(to: UInt8.self, capacity: n * n * 4) else { return [] }
        return (0..<n).reversed().map { x in
            func mean(_ k: Int) -> CGFloat { CGFloat((0..<n).reduce(0) { $0 + Int(p[($1 * n + x) * 4 + k]) }) / CGFloat(n * 255) }
            let m = NSColor(red: mean(0), green: mean(1), blue: mean(2), alpha: 1)
            let s = min(0.75, m.saturationComponent * 1.25)
            return Ink.both(Color(hue: m.hueComponent, saturation: s, brightness: min(0.46, m.brightnessComponent * 0.8)), Color(hue: m.hueComponent, saturation: s * 0.5, brightness: 0.94))
        }
    }
}

/// Stand-in cover drawn from the title: two flat colours and an arc pattern, always the same for the same title.
struct Cover: View {
    let seed: String
    nonisolated static func number(_ s: String) -> Int { s.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF } }
    nonisolated static func angle(_ s: String) -> Double { Double(number(s) % 360) / 360 }
    nonisolated static func hue(_ s: String, _ sat: Double, _ bright: Double) -> Color { Color(hue: Double(number(s) % 360) / 360, saturation: sat, brightness: bright) }
    var body: some View {
        Canvas { g, size in
            let n = Cover.number(seed), w = size.width
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Cover.hue(seed, 0.55, 0.42)))
            let corner = CGPoint(x: n / 360 % 2 == 0 ? 0 : w, y: n / 720 % 2 == 0 ? size.height : 0)
            for i in 0..<3 {
                let r = w * (0.35 + 0.27 * CGFloat(i))
                g.stroke(Path(ellipseIn: CGRect(x: corner.x - r, y: corner.y - r, width: r * 2, height: r * 2)),
                         with: .color(Cover.hue(seed, 0.35, 0.92).opacity(0.85 - 0.22 * Double(i))), lineWidth: w * 0.09)
            }
        }
    }
}

/// Square artwork. Pass `side: nil` to fill the width offered (grids).
struct Artwork: View {
    let url: URL?, seed: String
    var side: CGFloat?
    var px = 320
    var radius: CGFloat = Radius.art
    @State private var image: CGImage?
    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() } else { Cover(seed: seed) } }
            .clipShape(RoundedRectangle(cornerRadius: radius)).frame(width: side, height: side).accessibilityHidden(true)
            .task(id: url) {
                image = nil
                guard let url else { return }
                let loaded = await ArtStore.load(url, side.map { min(640, Int($0 * 2)) } ?? px)
                if !Task.isCancelled { image = loaded }
            }
    }
}

// MARK: slider
/// Moves under the pointer at once, whatever the owner does with the value.
struct Slide: NSViewRepresentable {
    let value: Double                       // 0...1
    var step = 0.05, thickness: CGFloat = 4
    let label: String, spoken: String
    var changed: (Double) -> Void = { _ in } // while dragging
    let ended: (Double) -> Void              // on release, arrow key or accessibility action
    func makeNSView(context: Context) -> SlideView { SlideView(self) }
    func updateNSView(_ v: SlideView, context: Context) { let e = context.environment; v.apply(self, enabled: e.isEnabled, colors: [e.accent, Ink.track, Ink.dim, Ink.text].map { $0.solid(e) }) }
    func sizeThatFits(_ p: ProposedViewSize, nsView: SlideView, context: Context) -> CGSize? { CGSize(width: p.width ?? 100, height: 20) }
}

final class SlideView: NSView {
    private var spec: Slide
    private(set) var shown: Double
    private var dragging = false, hover = false, enabled = true, colors = [NSColor](repeating: .gray, count: 4)       // filled, empty, switched off, knob
    init(_ s: Slide) {
        spec = s; shown = s.value
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.slider)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    func apply(_ s: Slide, enabled e: Bool, colors c: [NSColor]) { spec = s; colors = c; enabled = e; if !dragging { shown = s.value }; needsDisplay = true }

    override func draw(_ dirty: NSRect) {
        let r: CGFloat = 6, w = max(1, bounds.width - 2 * r), x = r + w * min(1, max(0, shown)), y = bounds.midY
        func bar(_ to: CGFloat, _ c: NSColor) { c.setFill(); NSBezierPath(roundedRect: NSRect(x: r, y: y - spec.thickness / 2, width: max(0, to - r), height: spec.thickness), xRadius: spec.thickness / 2, yRadius: spec.thickness / 2).fill() }
        bar(r + w, colors[1])
        let active = enabled && (hover || dragging)
        bar(x, enabled ? colors[0] : colors[2])
        if enabled { colors[3].setFill(); let k: CGFloat = active ? r : spec.thickness / 2 + 2; NSBezierPath(ovalIn: NSRect(x: x - k, y: y - k, width: 2 * k, height: 2 * k)).fill() }
    }
    private func move(_ e: NSEvent) { shown = min(1, max(0, (convert(e.locationInWindow, from: nil).x - 6) / max(1, bounds.width - 12))); needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with e: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = false; needsDisplay = true }
    override func mouseDown(with e: NSEvent) { guard enabled else { return }; dragging = true; move(e); spec.changed(shown) }
    override func mouseDragged(with e: NSEvent) { guard dragging else { return }; move(e); spec.changed(shown) }
    override func mouseUp(with e: NSEvent) { guard dragging else { return }; move(e); dragging = false; spec.ended(shown) }
    private func nudge(_ d: Double) -> Bool { guard enabled else { return false }; shown = min(1, max(0, shown + d * spec.step)); needsDisplay = true; spec.ended(shown); return true }
    override var acceptsFirstResponder: Bool { enabled && NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }
    override func keyDown(with e: NSEvent) {
        switch e.specialKey { case .leftArrow?, .downArrow?: _ = nudge(-1); case .rightArrow?, .upArrow?: _ = nudge(1); default: super.keyDown(with: e) }
    }
    override func accessibilityLabel() -> String? { spec.label }
    override func accessibilityValue() -> Any? { spec.spoken }
    override func isAccessibilityEnabled() -> Bool { enabled }
    override func accessibilityPerformIncrement() -> Bool { nudge(1) }
    override func accessibilityPerformDecrement() -> Bool { nudge(-1) }
}
