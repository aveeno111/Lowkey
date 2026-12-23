import AppKit
import SwiftUI

/// The small player that drops down from the menu bar icon. It only exists while it's open.
@MainActor final class MenuPanel {
    final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private(set) var panel: Panel?
    private var monitors: [Any] = [], watchers: [NSObjectProtocol] = [], closed = Date.distantPast
    private weak var button: NSStatusBarButton?
    let model: AppModel, openApp: () -> Void
    init(model: AppModel, openApp: @escaping () -> Void) { self.model = model; self.openApp = openApp }

    func toggle(from b: NSStatusBarButton) {
        if panel != nil { close(); return }
        guard Date().timeIntervalSince(closed) > 0.25, let w = b.window else { return }        // the click that closed it
        button = b; show(under: w.convertToScreen(b.convert(b.bounds, to: nil)), on: w.screen ?? NSScreen.main)
        DispatchQueue.main.async { [weak self] in if self?.panel != nil { b.highlight(true) } }
    }
    func show(under icon: NSRect, on screen: NSScreen?) {
        let v = NSHostingView(rootView: MiniPlayer(model: model, open: { [weak self] in self?.close(); self?.openApp() }))
        let size = v.fittingSize
        let p = Panel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.title = "Lowkey player"; p.contentView = v
        let area = screen?.visibleFrame ?? icon
        p.setFrameOrigin(NSPoint(x: min(max(area.minX + 8, icon.midX - size.width / 2), area.maxX - size.width - 8), y: icon.minY - size.height - 6))
        panel = p; p.makeKeyAndOrderFront(nil)
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in MainActor.assumeIsolated { self?.close() } }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let p = self.panel else { return e }
                if e.type == .keyDown {
                    guard e.window === p else { return e }
                    if e.keyCode == 53 { self.close(); return nil }
                    if e.charactersIgnoringModifiers == " ", !e.isARepeat, self.model.now != nil { self.model.togglePlay(); return nil }
                    return e
                }
                if e.window !== p, e.window == nil || e.window !== self.button?.window { self.close() }
                return e
            }
        }) { monitors.append(m) }
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            watchers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.close() } })
        }
    }
    func close() {
        guard let p = panel else { return }
        panel = nil; closed = Date(); button?.highlight(false)
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        watchers.forEach(NSWorkspace.shared.notificationCenter.removeObserver); watchers = []
        p.orderOut(nil)
        DispatchQueue.main.async { p.contentView = nil }
    }
}

struct MiniPlayer: View {
    @ObservedObject var model: AppModel
    let open: () -> Void
    @State private var palette = Palette()
    static let width: CGFloat = 320

    private var onAir: Bool { model.now?.track.isRadio == true }
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                song
                VStack(spacing: 8) {
                    if onAir { LiveRow(on: model.now?.paused == false, connected: model.now?.paused == false && (model.radio.connected || model.demo)) } else { SeekRow(model: model, now: model.now, ticking: true).id(model.now?.track.uri) }
                    Transport(model: model)
                }
                .disabled(!model.canControl || model.now == nil)
                VolumeControl(model: model, volume: model.volume, width: nil).disabled(!model.canControl)
            }
            .padding(16)
            .background {
                LinearGradient(colors: palette.wash.count > 1 ? palette.wash : [palette.accent.opacity(0.35), palette.accent.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(model.now == nil ? 0 : 0.75).allowsHitTesting(false)
            }
            Ink.line.frame(height: 1)
            HStack(spacing: 8) {
                Button(action: open) { Text("Open Lowkey").frame(maxWidth: .infinity) }.buttonStyle(PillButton())
                IconButton(symbol: "power", label: "Quit Lowkey", size: 13, box: 34) { NSApp.terminate(nil) }
            }
            .padding(12)
        }
        .frame(width: Self.width).background(Ink.card).foregroundStyle(Ink.text).environment(\.accent, palette.accent).tint(Ink.accent)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Ink.line).allowsHitTesting(false) }
        .preferredColorScheme(model.light ? .light : .dark)
        .task(id: [model.now?.track.uri, model.now?.track.artworkURL?.absoluteString]) {
            guard let t = model.now?.track else { palette = Palette(); return }
            let p = await Palette.from(t.artworkURL, seed: t.title)
            if !Task.isCancelled { palette = p }
        }
    }

    private var song: some View {
        HStack(spacing: 14) {
            if let t = model.now?.track {
                Group { if onAir, model.radioSong == nil, let s = model.radio.station { StationArt(station: s, side: 76, radius: Radius.art) } else { Artwork(url: t.artworkURL, seed: t.title, side: 76) } }
                VStack(alignment: .leading, spacing: 3) {
                    ScrollingText(text: t.title, font: .systemFont(ofSize: 15.5, weight: .bold), color: Ink.text)
                    ScrollingText(text: t.artist, font: .systemFont(ofSize: 13), color: Ink.text.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore).accessibilityLabel("\(t.title), \(t.artist)")
                SaveButton(model: model, track: (onAir ? model.radioSong : nil) ?? t, size: 15, box: 32)
            } else {
                RoundedRectangle(cornerRadius: Radius.art).fill(Ink.raised).frame(width: 76, height: 76)
                    .overlay { LowMark().frame(width: 38, height: 38) }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(!model.signedIn ? "Not signed in" : model.canControl ? "Nothing playing" : "Starting player").font(.system(size: 15.5, weight: .bold))
                    Text(!model.signedIn ? "Open Lowkey to sign in" : model.canControl ? "Pick a song in Lowkey" : "This takes a moment").font(.system(size: 13)).foregroundStyle(Ink.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            }
        }
        .frame(height: 76)
    }
}
