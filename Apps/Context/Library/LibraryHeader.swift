import AppKit
import ContextDocuments
import ContextDomain
import SwiftUI

/// The title row of the Library for every kind of file and note, as on the
/// canvas: the file's name small and centered, three tiles at the right (the
/// eye, share, more), and nothing else at rest. The tiles show when the pointer
/// is near the top edge; hidden, they stay in the accessibility tree.
struct LibraryHeader: View {
    @Bindable var model: LibraryModel
    let isFile: Bool
    /// The width of the panel beside the canvas. The tiles are at the right of
    /// the window, so over that panel; the title is over the canvas.
    var side: CGFloat = 0
    @State private var shareAnchor = ViewBox()
    @FocusState private var focused: Bool

    private static let tilesWidth = 3 * CtxMetrics.tile + 2 * CtxMetrics.tileGap

    var body: some View {
        ZStack(alignment: .top) {
            if model.selection != nil { tiles.offset(x: side) }
            if isFile, model.file.isUnderCard {
                // The card of an ask has the place.
            } else if isFile, !model.file.name.isEmpty {
                let name = Self.name(ofFile: model.file.name, kind: model.file.kind, listed: model.listedFile)
                title(name.shown, spoken: name.spoken)
            } else if !isFile, let kind = LibraryKindViews.title(for: model.selection, text: model.text) {
                title(kind, spoken: kind)
            }
        }
        .frame(height: ZenMetrics.headerHeight)
        .background {
            // Empty header space drags the window, like a title bar. A file's
            // page reaches up behind it.
            (isFile ? Color.clear : Color.ctxEditorBackground)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsHitTesting(!model.file.isUnderCard)
        }
    }

    /// The name the list has for it. A board's goes without its ending, so
    /// VoiceOver says that it is one. `kind` is what the file is, whatever it
    /// is called; until it has been looked at, its name has to do.
    static func name(ofFile file: String, kind: DocumentKind?, listed: VaultFileItem? = nil) -> (shown: String, spoken: String) {
        let kind = kind ?? listed?.kind ?? (FileNames.isBoard(file) ? .board : .other)
        let same = listed.flatMap { $0.name == file && $0.kind == kind ? $0 : nil }
        let shown = same?.shownName ?? VaultFileItem.shown(file, kind)
        return (shown, "\(kind == .board ? "Board" : "File") \(shown)")
    }

    private func title(_ name: String, spoken: String) -> some View {
        Text(name)
            .font(.system(size: 13))
            .foregroundStyle(Color.ctx(.tertiary))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(height: 20)
            .padding(.horizontal, Self.tilesWidth + HeaderMetrics.tileTrailing + 12)
            .padding(.top, HeaderMetrics.titleTop)
            .allowsHitTesting(false)
            .accessibilityLabel(spoken)
    }

    private var tiles: some View {
        let visible = model.reveal.header && !model.file.isUnderCard
        return HStack(spacing: CtxMetrics.tileGap) {
            Spacer(minLength: 0)
            if model.selection != nil, !isFile, !model.showsKind {
                Button { model.toggleEditing() } label: {
                    Image(systemName: model.editing ? "book" : "pencil")
                        .frame(width: 22, height: 22)
                        .foregroundStyle(visible ? Color.ctx(.secondary) : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
                .help(model.editing ? "Read (⌘E)" : "Edit (⌘E)")
                .accessibilityLabel(model.editing ? "Read" : "Edit")
                .accessibilityIdentifier("library.mode")
            }
            ForEach(LibraryAccessories.all) { accessory in
                CtxHeaderTile(
                    icon: accessory.icon, label: accessory.label, help: accessory.tooltip, visible: visible,
                    lit: accessory.isOpen(model)
                ) { accessory.toggle(model) }
                    .accessibilityValue(accessory.isOpen(model) ? "Shown" : "Hidden")
                    .accessibilityIdentifier(accessory.identifier)
            }
            CtxHeaderTile(icon: .share, label: "Share", help: "Share…", visible: visible) {
                if let view = shareAnchor.view {
                    model.share(from: view, in: view.bounds)
                } else {
                    NSSound.beep()
                }
            }
            .background(ViewAnchor(box: shareAnchor))
            .accessibilityIdentifier("library.share")
            LibraryMoreTile(model: model, isFile: isFile, visible: visible)
        }
        .padding(.top, HeaderMetrics.tileTop)
        .padding(.trailing, HeaderMetrics.tileTrailing)
        .allowsHitTesting(visible)
    }
}

/// The ⋯ tile: the note's actions as a menu under it.
private struct LibraryMoreTile: View {
    @Bindable var model: LibraryModel
    let isFile: Bool
    let visible: Bool
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("New Note") { model.createNote() }.keyboardShortcut("n").accessibilityIdentifier("library.new")
            Button("Rename Note…") { model.renameNote() }.disabled(!model.canRename).accessibilityIdentifier("library.rename")
            Button("Move to The Void") { model.deleteNote() }.disabled(!model.canDelete).accessibilityIdentifier("library.trash")
            if !isFile, LibraryKindViews.replacesPage(model.selection, text: model.text),
               let kind = LibraryKindViews.title(for: model.selection, text: model.text) {
                Button(model.showsKind ? "Edit as Text" : "Show as \(kind)") { model.toggleEditing() }
                    .accessibilityIdentifier("library.kindText")
            }
            ForEach(LibraryAccessories.all) { accessory in
                Button(accessory.isOpen(model) ? "Hide \(accessory.label)" : accessory.label) { accessory.toggle(model) }
                    .accessibilityIdentifier("library.more.ai")
            }
            // Beside a page there is no room for the switch, as on the canvas.
            // A file that is kept says so in the panel, with the switch.
            if model.ai.showsPages {
                Button("Keep This Whole File from AIs") { model.ai.keepFromAIs(true) }
                    .accessibilityIdentifier("library.more.keep")
            }
            if !model.projects.isEmpty, !isFile {
                Menu("Add to Project") {
                    ForEach(model.projects, id: \.self) { p in Button(p) { model.addToProject(p) } }
                }
                .accessibilityIdentifier("library.addToProject")
            }
            if let file = model.selectedFile {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous)
                    .fill(visible ? Color.ctx(hovering ? .panelRaised : .panel) : .clear)
                CtxIconShape(icon: .more, color: visible ? Color.ctx(.text) : .clear)
            }
            .frame(width: CtxMetrics.tile, height: CtxMetrics.tile)
            .contentShape(RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(visible ? "More" : "")
        .accessibilityLabel("More")
        .accessibilityIdentifier("library.more")
    }
}
