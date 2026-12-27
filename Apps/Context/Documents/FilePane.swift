import AppKit
import ContextDocuments
import ContextDomain
import SwiftUI

/// What one kind of file is shown with. To add a kind, add a line to `make`.
@MainActor
struct FilePane {
    let view: AnyView
    /// It takes the keyboard when it appears, also from a list the person is
    /// going through with the arrow keys.
    var takesKeys = false
    /// Reads a changed file again and keeps the person's place. Without it,
    /// or when it says that it can't, the pane is made anew.
    var refresh: (() async -> Bool)?
    /// For a pane that is typed in, before it goes because its file is gone or
    /// another kind: puts what was typed in a file. False when none takes it.
    /// When typing goes on in a copy, it says so through `FileHost.follower`.
    var settle: (() async -> Bool)?
    /// Lets go of everything it holds. May be called more than once.
    var close: () async -> Void = {}
    /// Unlike the others it can be changed, so it is saved before it goes.
    var board: OpenBoard?
    /// The table's rows, filter and sort, when it is one.
    var table: TablePaneModel?
    /// The PDF as it was read, and the size of its pages, when it is one.
    var pdf: (document: OpenedDocument, sizes: [CGSize])?

    static func make(
        for file: FoundFile, marks: AIReadingModel, openOutside: @escaping () -> Void, onRetry: @escaping () -> Void = {},
        host: FileHost? = nil,
        board: (FoundBoard) -> FilePane
    ) -> FilePane {
        // A kind that a feature registered comes first.
        if let host, let made = FilePaneMakers.pane(for: file, host: host) { return made }
        return switch file.format.kind {
        case .table: table(file)
        case .board: if case .board(let found) = file.content { board(found) } else { facts(file, file.problem, openOutside) }
        case .pdf: pdf(file, marks, openOutside, onRetry)
        case .image: picture(file, marks, openOutside, onRetry)
        case .word: quickLook(file, openOutside)
        case .note, .text, .code, .other: facts(file, nil, openOutside)
        }
    }

    static func board(_ board: OpenBoard, in host: FileHost) -> FilePane {
        FilePane(view: AnyView(BoardPane(board: board, host: host)), close: {
            if board.isTouched { _ = await board.settle() } else { board.discard() }
        }, board: board)
    }

    private static func table(_ file: FoundFile) -> FilePane {
        // The pane loads by itself, which can come after it was closed.
        let gate = Gate()
        let model = TablePaneModel { [url = file.url] in
            guard await !gate.isClosed else { throw CancellationError() }
            return try await TableFiles.open(url)
        }
        return FilePane(
            // Its list of tables reaches the top of the window, and its own
            // measures leave room for the title and the tiles.
            view: AnyView(TablePane(model: model, title: "")),
            refresh: {
                let (table, sort, filter) = (model.selectedTable, model.sort, model.filter)
                await model.close()
                guard !Task.isCancelled else { return true }
                await model.load()
                guard let table, model.tables.contains(where: { $0.name == table }) else { return true }
                if model.selectedTable != table { await model.selectTable(table) }
                let columns = Set(model.columns.map(\.name))
                if let filter, columns.contains(filter.column) { await model.applyFilter(filter) }
                if let sort, columns.contains(sort.column) { await model.applySort(sort) }
                return true
            },
            close: {
                gate.isClosed = true
                await model.close()
            },
            table: model)
    }

    @MainActor private final class Gate { var isClosed = false }

    private static func quickLook(_ file: FoundFile, _ openOutside: @escaping () -> Void) -> FilePane {
        guard case .quickLook(let document) = file.content else { return facts(file, nil, openOutside) }
        return FilePane(view: AnyView(VStack(spacing: 0) {
            FileTitle(name: file.name)
            QuickLookPane(file: document, externalButtonTitle: file.outsideTitle, onOpenExternally: openOutside)
        }))
    }

    private static func pdf(
        _ file: FoundFile, _ marks: AIReadingModel, _ openOutside: @escaping () -> Void, _ onRetry: @escaping () -> Void = {}
    ) -> FilePane {
        guard case .pdf(let document, let pageSizes) = file.content else { return facts(file, file.problem, openOutside, retry: onRetry) }
        let place = marks.pdf.place
        place.reset()
        return FilePane(view: AnyView(VStack(spacing: 0) {
            FileTitle(name: file.name).zIndex(1) // the pane's background reaches up behind the title
            Marked(marks: marks) { passages, leftOut in
                PDFPane(
                    title: TableNames.shown(file.name), pageSizes: pageSizes, passages: passages, leftOutIDs: leftOut, selection: marks.selection,
                    place: place, loadPage: { try await ReaderHelper().picture(ofPage: $0, in: document, longSide: $1) },
                    onOpenLink: { NSWorkspace.shared.open($0) }, onToggleLeaveOut: { marks.toggle($0.id) })
            }
        }), takesKeys: true, pdf: (document, pageSizes))
    }

    private static func picture(
        _ file: FoundFile, _ marks: AIReadingModel, _ openOutside: @escaping () -> Void, _ onRetry: @escaping () -> Void = {}
    ) -> FilePane {
        guard case .picture(_, let picture) = file.content else { return facts(file, file.problem, openOutside, retry: onRetry) }
        return FilePane(view: AnyView(VStack(spacing: 0) {
            FileTitle(name: file.name).zIndex(1) // the pane's background reaches up behind the title
            Marked(marks: marks) { passages, leftOut in
                ImagePane(
                    title: TableNames.shown(file.name), picture: picture, passages: passages.all, leftOutIDs: leftOut,
                    selection: marks.selection, onToggleLeaveOut: { marks.toggle($0.id) })
            }
        }), takesKeys: true)
    }

    private static func facts(
        _ file: FoundFile, _ sentence: String?, _ openOutside: @escaping () -> Void,
        retry: (() -> Void)? = nil
    ) -> FilePane {
        FilePane(view: AnyView(VStack(spacing: 0) {
            FileTitle(name: file.name)
            FileFacts(name: file.name, facts: file.summary, sentence: sentence)
            HStack {
                Spacer()
                if let retry, sentence != nil {
                    Button("Try again", action: retry)
                        .accessibilityIdentifier("library.file.retry")
                }
                Button(file.outsideTitle, action: openOutside).accessibilityIdentifier("library.file.outside")
            }
            .padding(8)
        }))
    }
}

/// Follows the marks. While the side panel is closed there are none, so
/// nothing on a page looks as if it could be left out.
private struct Marked<Pane: View>: View {
    let marks: AIReadingModel
    @ViewBuilder let pane: (PagePassages, Set<String>) -> Pane

    var body: some View { pane(marks.markable, marks.leftOut) }
}

/// Room for the Library's header. The file's name is drawn there, small and
/// centered between the window's buttons and the tiles (`LibraryHeader`).
struct FileTitle: View {
    let name: String

    var body: some View {
        Color.clear
            .frame(height: ZenMetrics.headerHeight - 12)
            .accessibilityHidden(true)
    }
}

/// All there is to say about a file that isn't shown.
struct FileFacts: View {
    let name: String
    var facts: String?
    var sentence: String?

    var body: some View {
        VStack(spacing: 6) {
            Text(TableNames.shown(name)).font(.headline).lineLimit(2).truncationMode(.middle)
            if let facts { Text(facts).foregroundStyle(.secondary) }
            if let sentence { Text(sentence).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("library.file.facts")
    }
}

/// The Library's canvas while a file is open.
struct FileHostView: View {
    let host: FileHost
    let window: NSWindow?

    var body: some View {
        if let pane = host.pane {
            pane.view.modifier(ArrivesQuietly(window: pane.takesKeys ? window : nil)).id(host.shown)
        } else if let message = host.message {
            FileFacts(name: host.name, sentence: message)
        } else {
            VStack(spacing: 0) {
                FileTitle(name: host.name)
                Spacer()
                if host.isSlow { Text(host.slowSentence).foregroundStyle(.secondary) }
                Spacer()
            }
        }
    }
}

/// Gives the keyboard back to a list that had it, once the pane has taken it.
private struct ArrivesQuietly: ViewModifier {
    let window: NSWindow?
    @State private var keeper: KeyKeeper?

    func body(content: Content) -> some View {
        content
            .onAppear { keeper = window.flatMap(KeyKeeper.init) }
            .onDisappear { keeper = nil }
    }
}

/// Watches for the one time that the keyboard leaves the list. On a busy Mac
/// that can be long after the pane has appeared. When the person moved it, with
/// a click, Tab or a shortcut, it stays where they put it.
@MainActor
final class KeyKeeper {
    private var watch: NSKeyValueObservation?
    private let began = ProcessInfo.processInfo.systemUptime

    /// Nil when no list has the keyboard.
    init?(window: NSWindow) {
        guard let list = window.firstResponder as? NSTableView else { return nil }
        watch = window.observe(\.firstResponder) { [weak self, weak list] window, _ in
            MainActor.assumeIsolated {
                // While it changes hands, the window itself has it for a moment.
                guard let self, let list, window.firstResponder !== list, window.firstResponder !== window else { return }
                self.watch = nil
                guard !self.isByHand(NSApp?.currentEvent, list) else { return }
                Task { @MainActor in
                    if list.window === window { window.makeFirstResponder(list) }
                }
            }
        }
    }

    func isByHand(_ event: NSEvent?, _ list: NSTableView) -> Bool {
        guard let event, event.timestamp >= began else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // A click in the list is what opens files.
            return event.window !== list.window || !list.visibleRect.contains(list.convert(event.locationInWindow, from: nil))
        case .keyDown:
            return event.keyCode == 48 /* Tab */ || !event.modifierFlags.isDisjoint(with: [.command, .control])
        default: return false
        }
    }
}
