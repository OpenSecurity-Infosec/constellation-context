import AppKit
import ContextDomain
import ContextStore
import SwiftUI

/// Which Library panels show. At rest the Library is the note alone. The
/// pointer at the left edge slides in the sources and the note list;
/// opening a note hides the sources; moving into the text hides the list.
struct LibraryReveal: Equatable {
    enum Panels: Equatable {
        case none
        case list
        case all
    }

    static let sourcesWidth: CGFloat = 190
    static let listWidth: CGFloat = 260
    /// Pointer within this distance of the left edge reveals the panels.
    static let edgeBand: CGFloat = 14
    /// How far into the text the pointer goes before the panels leave.
    static let leaveMargin: CGFloat = 24

    private(set) var panels: Panels = .none
    private(set) var header = false
    /// Set by the keyboard toggle, so the panels stay until toggled off.
    private var pinned = false

    var panelsWidth: CGFloat {
        switch panels {
        case .none: 0
        case .list: Self.listWidth
        case .all: Self.sourcesWidth + Self.listWidth
        }
    }

    /// `point` is measured from the window's top-left; nil means it left.
    mutating func pointer(_ point: CGPoint?, hasNote: Bool) {
        guard let point else {
            header = false
            return
        }
        if point.x <= Self.edgeBand {
            panels = .all
            pinned = false
        } else if hasNote, !pinned, panels != .none, point.x > panelsWidth + Self.leaveMargin {
            panels = .none
        }
        header = point.y <= ZenMetrics.headerBand && point.x > panelsWidth
    }

    /// Opening a note hides the sources at once; the list stays until the
    /// pointer moves into the text.
    mutating func openedNote() {
        if panels == .all { panels = .list }
    }

    /// With no note open there is nothing to read, so show where to look.
    mutating func showAll() {
        panels = .all
    }

    /// ⌃⌘S: show or hide the panels from the keyboard.
    mutating func toggle() {
        panels = panels == .none ? .all : .none
        pinned = panels != .none
    }
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @State private var width: CGFloat = 1040

    var body: some View {
        HStack(spacing: 0) {
            if model.reveal.panels == .all {
                sources
                    .frame(width: LibraryReveal.sourcesWidth)
                    .transition(.move(edge: .leading))
            }
            if model.reveal.panels != .none {
                notes
                    .frame(width: LibraryReveal.listWidth)
                    .transition(.move(edge: .leading))
            }
            LibraryCanvas(model: model)
            if model.ai.isOpen {
                AIReadingPanel(model: model.ai)
                    .frame(width: AIReadingPanel.width(in: width))
                    .transition(.move(edge: .trailing))
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .contextMenu {
            Button("New Note") { model.createNote() }.keyboardShortcut("n")
                .accessibilityIdentifier("library.context.new")
            Button("Rename Note…") { model.renameNote() }.disabled(!model.canRename)
                .accessibilityIdentifier("library.context.rename")
            Button("Move to The Void") { model.deleteNote() }.disabled(!model.canDelete)
                .accessibilityIdentifier("library.context.trash")
            Divider()
            Button(model.ai.isOpen ? "Hide What the AI Reads" : "What the AI Reads") { model.toggleAIReading() }
                .accessibilityIdentifier("library.context.ai")
        }
        .animation(.easeOut(duration: 0.2), value: model.reveal)
        .animation(.easeOut(duration: 0.2), value: model.ai.isOpen)
        .background(Color.ctxEditorBackground)
        .ctxWindowBorder()
        .ignoresSafeArea()
        .frame(minWidth: 520, minHeight: 360)
        .background {
            Button("New Note") { model.createNote() }.keyboardShortcut("n").accessibilityIdentifier("library.new").hidden()
            Button("Toggle Sidebar") { model.reveal.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .opacity(0)
                .accessibilityHidden(true)
            // The key that opens the overlay's side panel.
            Button("What the AI Reads") { model.toggleAIReading() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var sources: some View {
        List(selection: $model.source) {
            Section("Context") {
                Label("Base Vault", systemImage: "books.vertical")
                    .tag(LibrarySource.linked(Workspace.baseSourceID))
                folderRows(Workspace.baseSourceID)
                Label("Scratch", systemImage: "note.text").tag(LibrarySource.pad(.scratch))
                Label("Clipboard", systemImage: "doc.on.clipboard").tag(LibrarySource.pad(.clipboard))
            }
            if !model.projects.isEmpty {
                Section("Projects") {
                    ForEach(model.projects, id: \.self) { name in
                        Label(name, systemImage: "folder").tag(LibrarySource.pad(.project(name)))
                    }
                }
            }
            if !model.linked.isEmpty {
                Section("Linked") {
                    ForEach(model.linked) { vault in
                        Label(vault.name, systemImage: vault.kind == .anytype ? "square.stack" : "books.vertical")
                            .tag(LibrarySource.linked(vault.id))
                        folderRows(vault.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .padding(.top, 32)
        .background(Color.ctxPanelBackground)
        .accessibilityIdentifier("library.sources")
    }

    private func folderRows(_ id: String) -> some View {
        ForEach(model.folders[id] ?? [], id: \.self) { folder in
            Label(folder, systemImage: "folder")
                .padding(.leading, 12)
                .tag(LibrarySource.linkedFolder(id, folder))
                .accessibilityIdentifier("library.folder.\(id).\(folder)")
        }
    }

    private var notes: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary)
                TextField("Search everything", text: $model.query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("library.search")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 14)
            .padding(.top, 38)
            .padding(.bottom, 8)
            List(model.items, selection: $model.selection) { item in
                VStack(alignment: .leading, spacing: 2) {
                    if let kind = item.kind {
                        FileRow(item: item, kind: kind)
                    } else {
                        Text(item.title).lineLimit(1)
                    }
                    if !item.snippet.isEmpty {
                        Text(item.snippet).font(.caption).foregroundStyle(Color.ctx(.secondary)).lineLimit(2)
                    }
                    if !model.query.isEmpty {
                        Text(item.source).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
                .tag(item.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .background(Color.ctxEditorBackground)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.ctx(.lineSoft)).frame(width: 0.5)
        }
        .accessibilityIdentifier("library.notes")
    }
}

/// A file in the list: its sign and name, its kind on the right, and the day.
private struct FileRow: View {
    let item: LibraryItem
    let kind: DocumentKind

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: VaultFileItem.sign(kind)).foregroundStyle(Color.ctx(.secondary)).frame(width: 20)
                Text(item.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(VaultFileItem.kindName(kind)).font(.caption).foregroundStyle(Color.ctx(.secondary)).fixedSize()
            }
            if let modified = item.modified {
                Text(VaultFileItem.day(modified)).font(.caption).foregroundStyle(Color.ctx(.secondary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spokenFile ?? item.title)
    }
}

/// The open note. Read mode renders Markdown with images inline; Edit mode
/// is the raw Markdown. The file on disk is always exactly the Markdown.
/// Controls live in a header that fades in at the top edge.
struct LibraryCanvas: View {
    @Bindable var model: LibraryModel
    @State private var vim = VimStatus()

    var body: some View {
        ZStack(alignment: .top) {
            content
            header
                .opacity(model.reveal.header ? 1 : 0)
                .allowsHitTesting(model.reveal.header)
            if let status = model.status {
                VStack {
                    Spacer()
                    Text(status)
                        .font(.caption).foregroundStyle(Color.ctx(.secondary)).lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 12)
                }
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.reveal.header)
        .background(Color.ctxEditorBackground)
        .background {
            Button("Toggle Edit") { model.editing.toggle() }
                .disabled(isFile)
                .keyboardShortcut("e", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var content: some View {
        if isFile {
            FileHostView(host: model.file, window: model.editor.window)
        } else if model.selection == nil {
            Color.clear
        } else if model.editing {
            VStack(spacing: 0) {
                PlainTextEditor(editor: model.editor, vim: vim)
                    .accessibilityIdentifier("library.editor")
                    .overlay(alignment: .bottom) { heldRow() }
                    .belowHeader()
                VimLine(status: vim)
            }
        } else {
            GeometryReader { proxy in
                // The same column and top space as the editor and the overlay.
                let page = CanvasTypography.page(
                    width: proxy.size.width, height: proxy.size.height + ZenMetrics.headerHeight,
                    textSize: ContextSettings.shared.fontSize
                )
                ScrollView {
                    CanvasReader(text: model.text, imageURL: model.imageURL, followLink: model.followLink)
                        .frame(width: page.column, alignment: .leading)
                        .padding(.top, max(ZenMetrics.textInset.height, page.titleTop - ZenMetrics.headerHeight))
                        .padding(.bottom, ZenMetrics.textInset.width)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityIdentifier("library.reader")
            // The changes themselves show while editing.
            .overlay(alignment: .bottom) { heldRow { model.editing = true } }
            .belowHeader()
        }
    }

    private func heldRow(show: (() -> Void)? = nil) -> some View {
        HeldRow(page: model.editor.held, show: show).padding(.bottom, model.status == nil ? 14 : 44)
    }

    /// A board stays until it is saved, whatever is selected by then.
    private var isFile: Bool { model.file.isOpen || model.selection?.filePath != nil }

    private var header: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            if model.selection != nil, !isFile {
                Button {
                    model.editing.toggle()
                } label: {
                    Image(systemName: model.editing ? "book" : "pencil")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.editing ? "Read (⌘E)" : "Edit (⌘E)")
                .accessibilityIdentifier("library.mode")
            }
            if model.selection != nil {
                Button { model.toggleAIReading() } label: {
                    Image(systemName: "eye")
                        .foregroundStyle(model.ai.isOpen ? Color.ctxAccent : .secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("What the AI reads (⌥⌘I)")
                .accessibilityLabel("What the AI reads")
                .accessibilityValue(model.ai.isOpen ? "Shown" : "Hidden")
                .accessibilityIdentifier("library.ai.button")
                Menu {
                    Button("New Note") { model.createNote() }.keyboardShortcut("n").accessibilityIdentifier("library.new")
                    Button("Rename Note…") { model.renameNote() }.disabled(!model.canRename).accessibilityIdentifier("library.rename")
                    Button("Move to The Void") { model.deleteNote() }.disabled(!model.canDelete).accessibilityIdentifier("library.trash")
                    Button(model.ai.isOpen ? "Hide What the AI Reads" : "What the AI Reads") { model.toggleAIReading() }
                        .accessibilityIdentifier("library.more.ai")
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
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
                .accessibilityIdentifier("library.more")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color.ctx(.secondary))
        .padding(.horizontal, 12)
        .frame(height: ZenMetrics.headerHeight)
        .background {
            // A file's name stays readable under it.
            (isFile ? Color.clear : Color.ctxEditorBackground)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
        }
    }
}
