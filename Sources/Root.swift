import AppKit
import SwiftUI

/// Sidebar card on the left, page in the middle, optional queue card on the right, player card along the bottom.
struct RootView: View {
    @ObservedObject var model: AppModel
    @State private var visible = true
    @State private var palette = Palette()
    @State private var playlistName = ""
    init(model: AppModel) { self.model = model }

    var body: some View {
        Group {
            if model.signedIn {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Sidebar(model: model).frame(width: model.sidebarFolded ? Sidebar.folded : Sidebar.width).card()
                        Group { if model.lyricsOpen { LyricsPage(model: model, store: model.lyrics, visible: visible, wash: palette.wash) } else { page } }
                            .frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .bottom) { VStack(spacing: 0) { noticeLine; errorLine } }
                        if model.queueOpen { QueuePanel(model: model).frame(width: 268).card().environment(\.accent, palette.accent) }
                    }
                    PlayerBar(model: model, ticking: visible, wash: palette.wash).frame(height: PlayerBar.height).card().environment(\.accent, palette.accent)
                        .task(id: [model.now?.track.uri, model.now?.track.artworkURL?.absoluteString]) {
                            guard let t = model.now?.track else { palette = Palette(); return }
                            let p = await Palette.from(t.artworkURL, seed: t.title)
                            if !Task.isCancelled { palette = p }
                        }
                }
                .padding(8)
            } else { SignInPage(model: model) }
        }
        .alert("New playlist", isPresented: Binding(get: { model.naming != nil }, set: { if !$0 { model.naming = nil } }), presenting: model.naming) { t in
            TextField("Name", text: $playlistName)
            Button("Create") { model.createPlaylist(playlistName, with: t); playlistName = "" }
            Button("Cancel", role: .cancel) { playlistName = "" }
        } message: { Text("\($0.title) will be added to it.") }
        .sheet(item: $model.editingFolder) { FolderEditor(model: model, draft: $0) }
        .frame(minWidth: 900, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .background(Ink.base).foregroundStyle(Ink.text).tint(Ink.accent).preferredColorScheme(model.light ? .light : .dark)
        .background(WindowHooks(onSpace: { guard model.signedIn, model.now != nil else { return false }; model.togglePlay(); return true }, onVisible: { visible = $0 }))
    }

    @ViewBuilder private var page: some View {
        switch model.screen {
        case .home: HomePage(model: model)
        case .search: SearchPage(model: model)
        case .playlists: GridPage(model: model, title: "Playlists", items: model.playlists)
        case .albums: GridPage(model: model, title: "Albums", items: model.albums, back: true)
        case .charts: ChartsPage(model: model, store: model.charts)
        case .radio: RadioPage(model: model, store: model.stations)
        case .liked: TracksPage(model: model, collection: nil)
        case .collection(let c): TracksPage(model: model, collection: c).id(c.uri)
        case .artist(let a): ArtistPage(model: model, artist: a).id(a.id)
        case .similar(let t): SimilarPage(model: model, store: model.similar, track: t).id(t.uri)
        case .local: LocalPage(model: model, library: model.local)
        case .settings: SettingsPage(model: model)
        }
    }

    @ViewBuilder private var noticeLine: some View {
        if let n = model.notice {
            Label(n, systemImage: "checkmark.circle.fill").font(.item).lineLimit(1).foregroundStyle(Ink.onAccent)
                .padding(.horizontal, 16).frame(height: 36).background(Ink.accent, in: Capsule()).padding(.bottom, 16).allowsHitTesting(false)
        }
    }

    @ViewBuilder private var errorLine: some View {
        if let e = model.error {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Ink.accent)
                Text(e).font(.note).fixedSize(horizontal: false, vertical: true)
                IconButton(symbol: "xmark", label: "Dismiss message", size: 11, box: 24) { model.error = nil }
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.art)).padding(16)
        }
    }
}

extension View {
    func card() -> some View { background(Ink.card).clipShape(RoundedRectangle(cornerRadius: Radius.card)) }
}

private struct WindowHooks: NSViewRepresentable {
    let onSpace: () -> Bool
    let onVisible: (Bool) -> Void
    func makeNSView(context: Context) -> HookView { HookView() }
    func updateNSView(_ v: HookView, context: Context) { v.onSpace = onSpace; v.onVisible = onVisible }
    static func dismantleNSView(_ v: HookView, coordinator: ()) { v.detach() }

    final class HookView: NSView {
        var onSpace: () -> Bool = { false }
        var onVisible: (Bool) -> Void = { _ in }
        private var monitor: Any?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let w = self.window, e.window === w, e.charactersIgnoringModifiers == " ",
                      e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      !(w.firstResponder is NSText) else { return e }
                return e.isARepeat || self.onSpace() ? nil : e
            }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                self?.report()
            }
            DispatchQueue.main.async { [weak self] in self?.report() }
        }
        private func report() { if let window { onVisible(window.occlusionState.contains(.visible)) } }
        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            monitor = nil; observer = nil
        }
        deinit { detach() }
    }
}
