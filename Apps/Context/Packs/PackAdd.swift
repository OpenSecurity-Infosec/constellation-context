import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// Something that can go into a pack.
struct PackChoice: Identifiable, Equatable {
    var item: PackItem
    var title: String
    var place: String
    var id: String { item.path ?? title }

    /// All notes and files of the vault, newest first. Private ones are here
    /// too: their row then says that they stay behind.
    @MainActor
    static func all(in library: LibraryModel, but path: String?) async -> [PackChoice] {
        let vault = library.workspace().vault, files = library.listing.files, notNotes = library.listing.notNotes
        let notes = (try? await library.workspace().baseConnector.list()) ?? []
        return await Task.detached {
            var found: [(PackChoice, Date)] = notes.compactMap { note in
                let id = note.ref.noteID
                guard id != path, !notNotes.contains(id), !id.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
                let item = PackModel.item(at: id, kind: .note)
                return (PackChoice(item: item, title: PackReader.title(item, in: vault), place: (id as NSString).deletingLastPathComponent), note.modified ?? .distantPast)
            }
            let known = Set(found.compactMap(\.0.item.path))
            found += files.filter { !known.contains($0.path) && $0.path != path }.map { file in
                let item = PackModel.item(at: file.path, kind: file.kind)
                return (PackChoice(item: item, title: file.kind == .board ? file.shownName : PackReader.title(item, in: vault), place: file.folder), file.modified)
            }
            return found.sorted { $0.1 > $1.1 }.map(\.0)
        }.value
    }

    /// Words in any order, anywhere in the name or the folder. A tag is
    /// offered as it is typed.
    static func matching(_ query: String, in all: [PackChoice]) -> [PackChoice] {
        let query = query.trimmingCharacters(in: .whitespaces)
        var tags: [PackChoice] = []
        if query.hasPrefix("#"), query.count > 1, !query.contains(" ") {
            tags = [PackChoice(item: .tag(query, limit: nil), title: "Everything tagged \(query)", place: "as it is each time")]
        }
        let words = query.split(separator: " ")
        return tags + all.filter { choice in
            words.allSatisfy { choice.title.localizedCaseInsensitiveContains($0) || choice.place.localizedCaseInsensitiveContains($0) }
        }
    }
}

struct PackAdd: View {
    var model: PackModel
    var done: () -> Void
    @State private var query = ""
    @State private var all: [PackChoice]?
    @FocusState private var isTyping: Bool

    var body: some View {
        let found = PackChoice.matching(query, in: all ?? [])
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find a note, file or board, or type a #tag", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($isTyping)
                .onSubmit { if let first = found.first { pick(first) } }
                .padding(.horizontal, 10).padding(.top, 4)
                .accessibilityIdentifier("pack.add.search")
            Rectangle().fill(Color.ctx(.lineSoft)).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found.prefix(200)) { choice in PackPick(icon: PackReader.plainIcon(choice.item), title: choice.title, detail: choice.place) { pick(choice) } }
                    if all != nil, found.isEmpty {
                        Text("Nothing has that name.").ctxLine(14, .tertiary).padding(10)
                    }
                }
            }
            .frame(height: 280)
        }
        .padding(8)
        .frame(width: 380)
        .background(Color.ctx(.panel))
        .task { all = await PackChoice.all(in: model.library, but: model.path) }
        .onAppear { isTyping = true }
    }

    private func pick(_ choice: PackChoice) {
        model.add(choice.item)
        done()
    }
}

/// Which AI may open the pack: one that Context knows, or a name typed in.
struct PackAddAI: View {
    var model: PackModel
    var done: () -> Void
    @State private var name = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.knownAIs.prefix(8), id: \.self) { ai in
                Button { pick(ai) } label: {
                    HStack(spacing: 8) {
                        AgentDot(name: ai, shown: AgentLabel.title(ai))
                        Text(AgentLabel.title(ai)).ctxLine(15)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).ctxFocusRing(radius: 6)
            }
            TextField("Another AI, by the name its app gives", text: $name)
                .textFieldStyle(.plain).font(.system(size: 15))
                .focused($isTyping)
                .onSubmit { if !name.trimmingCharacters(in: .whitespaces).isEmpty { pick(name) } }
                .padding(.horizontal, 6).frame(height: 30)
                .accessibilityIdentifier("pack.ai.name")
        }
        .padding(10)
        .frame(width: 300)
        .background(Color.ctx(.panel))
        .onAppear { isTyping = true }
    }

    private func pick(_ ai: String) {
        model.list(ai)
        done()
    }
}

struct PackPick: View {
    var icon: KindIcon
    var title: String
    var detail: String
    var pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 10) {
                Image(nsImage: icon.image(16)).foregroundStyle(Color.ctx(.secondary))
                Text(title).ctxLine(14).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(detail).ctxLine(13, .tertiary).lineLimit(1).truncationMode(.head)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Color.ctx(.panelRaised) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
