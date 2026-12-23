import SwiftUI

/// A folder of playlists in the sidebar. Spotify keeps its own folders private to its apps, so these live on this Mac.
struct PlaylistFolder: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var name = ""
    var items: [String] = []        // playlist URIs, in order
    var open = true
}

extension AppModel {
    func isFolder(_ f: PlaylistFolder) -> Bool { folders.contains { $0.id == f.id } }
    func folder(holding c: Collection) -> PlaylistFolder? { folders.first { $0.items.contains(c.uri) } }
    /// What a folder shows. Pinned playlists stay under Pinned until they are unpinned.
    func contents(of f: PlaylistFolder) -> [Collection] {
        let all = Dictionary(playlists.map { ($0.uri, $0) }, uniquingKeysWith: { a, _ in a })
        return f.items.compactMap { pins.contains($0) ? nil : all[$0] }
    }
    /// Moves a playlist into a folder, or out of its folder when `f` is nil.
    func move(_ uri: String, to f: PlaylistFolder?) {
        guard playlists.contains(where: { $0.uri == uri }) else { return }
        var all = folders
        for i in all.indices where all[i].id != f?.id { all[i].items.removeAll { $0 == uri } }
        if let i = all.firstIndex(where: { $0.id == f?.id }) {
            if !all[i].items.contains(uri) { all[i].items.append(uri) }
            unpin(uri)
        }
        folders = all
    }
    /// Keeps a new or changed folder. A playlist is only ever in one folder.
    func keep(_ draft: PlaylistFolder) {
        var f = draft, all = folders
        f.name = f.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if f.name.isEmpty { f.name = "New folder" }
        let before = Set(all.first { $0.id == f.id }?.items ?? [])
        for u in f.items where !before.contains(u) { unpin(u) }
        for i in all.indices where all[i].id != f.id { all[i].items.removeAll { f.items.contains($0) } }
        if let i = all.firstIndex(where: { $0.id == f.id }) { all[i] = f } else { all.append(f) }
        folders = all
    }
    func toggle(_ f: PlaylistFolder) { if let i = folders.firstIndex(where: { $0.id == f.id }) { folders[i].open.toggle() } }
    func shift(_ f: PlaylistFolder, by step: Int) {
        guard let i = folders.firstIndex(where: { $0.id == f.id }), folders.indices.contains(i + step) else { return }
        folders.swapAt(i, i + step)
    }
    /// Only the folder goes. Its playlists return to the list.
    func delete(_ f: PlaylistFolder) { folders.removeAll { $0.id == f.id } }
}

/// "Move to folder" for a playlist's right-click menu.
struct FolderMenu: View {
    @ObservedObject var model: AppModel
    let item: Collection
    var body: some View {
        if item.kind == .playlist, model.canPin(item) {
            let current = model.folder(holding: item)
            Menu("Move to folder") {
                Button("New folder") { model.editingFolder = PlaylistFolder(items: [item.uri]) }
                if !model.folders.isEmpty { Divider() }
                ForEach(model.folders) { f in Button(f.name) { model.move(item.uri, to: f) }.disabled(f.id == current?.id) }
            }
            if let current { Button("Remove from \(current.name)") { model.move(item.uri, to: nil) } }
        }
    }
}

/// Names a folder and picks what goes in it, so many playlists can be put away at once.
struct FolderEditor: View {
    @ObservedObject var model: AppModel
    @State var draft: PlaylistFolder
    @State private var find = ""
    @FocusState private var naming: Bool

    private func done() { model.keep(draft); model.editingFolder = nil }
    var body: some View {
        let new = !model.isFolder(draft), q = find.trimmingCharacters(in: .whitespaces)
        let shown = model.playlists.filter { q.isEmpty || $0.title.localizedStandardContains(q) }
        VStack(alignment: .leading, spacing: 14) {
            Text(new ? "New folder" : "Edit folder").font(.section).accessibilityAddTraits(.isHeader)
            field("Folder name", $draft.name).focused($naming).onSubmit(done)
            HStack {
                Text(draft.items.isEmpty ? "Choose playlists" : "\(draft.items.count) chosen").font(.item).foregroundStyle(Ink.dim)
                Spacer()
                field("Find a playlist", $find).frame(width: 170)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(shown, id: \.uri) { row($0) }
                    if shown.isEmpty { Text(q.isEmpty ? "You have no playlists yet." : "No playlists match.").font(.note).foregroundStyle(Ink.dim).padding(12) }
                }
                .padding(6)
            }
            .frame(height: 300).background(Ink.base, in: RoundedRectangle(cornerRadius: Radius.art))
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { model.editingFolder = nil }.buttonStyle(PillButton()).keyboardShortcut(.cancelAction)
                Button(new ? "Create" : "Save", action: done).buttonStyle(PillButton(primary: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 420).background(Ink.card).foregroundStyle(Ink.text).tint(Ink.accent).preferredColorScheme(.dark)
        .onAppear { naming = true }
    }
    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text, prompt: Text(prompt).foregroundStyle(Ink.dim)).textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: 32).background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.art)).accessibilityLabel(prompt)
    }
    private func row(_ c: Collection) -> some View {
        let on = draft.items.contains(c.uri), other = model.folder(holding: c).flatMap { $0.id == draft.id ? nil : $0 }
        return Button { if on { draft.items.removeAll { $0 == c.uri } } else { draft.items.append(c.uri) } } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 15)).foregroundStyle(on ? Ink.accent : Ink.dim)
                Artwork(url: c.artworkURL, seed: c.title, side: 30, radius: Radius.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.title).font(.item)
                    Text(other.map { "In \($0.name)" } ?? (model.isPinned(c) ? "Pinned" : c.subtitle)).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 42).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
