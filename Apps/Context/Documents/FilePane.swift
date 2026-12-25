import ContextDocuments
import ContextDomain
import SwiftUI

/// What one kind of file is shown with. To add a kind, add a line to `make`.
@MainActor
struct FilePane {
    let view: AnyView
    /// Reads a changed file again and keeps the person's place. Without it
    /// the pane is made anew.
    var refresh: (() async -> Void)?
    /// Lets go of everything it holds. May be called more than once.
    var close: () async -> Void = {}

    static func make(for file: FoundFile, openOutside: @escaping () -> Void) -> FilePane {
        switch file.format.kind {
        case .table: table(file)
        // C18's PDF pane goes here: `case .pdf: …`
        // C18's picture pane goes here: `case .image: …`
        // W2's board goes here, in place of this sentence.
        case .board: facts(file, "Context can’t show boards yet, but it will soon.", openOutside)
        case .word, .pdf, .image, .note, .text, .code, .other: quickLook(file, openOutside)
        }
    }

    private static func table(_ file: FoundFile) -> FilePane {
        // The pane loads by itself, which can come after it was closed.
        let gate = Gate()
        let model = TablePaneModel { [url = file.url] in
            guard await !gate.isClosed else { throw CancellationError() }
            return try await TableFiles.open(url)
        }
        return FilePane(
            view: AnyView(TablePane(model: model, title: file.name)),
            refresh: {
                let (table, sort, filter) = (model.selectedTable, model.sort, model.filter)
                await model.close()
                guard !Task.isCancelled else { return }
                await model.load()
                guard let table, model.tables.contains(where: { $0.name == table }) else { return }
                if model.selectedTable != table { await model.selectTable(table) }
                let columns = Set(model.columns.map(\.name))
                if let filter, columns.contains(filter.column) { await model.applyFilter(filter) }
                if let sort, columns.contains(sort.column) { await model.applySort(sort) }
            },
            close: {
                gate.isClosed = true
                await model.close()
            })
    }

    @MainActor private final class Gate { var isClosed = false }

    private static func quickLook(_ file: FoundFile, _ openOutside: @escaping () -> Void) -> FilePane {
        guard let document = file.document else { return facts(file, nil, openOutside) }
        return FilePane(view: AnyView(VStack(spacing: 0) {
            FileTitle(name: file.name)
            QuickLookPane(file: document, externalButtonTitle: file.outsideTitle, onOpenExternally: openOutside)
        }))
    }

    private static func facts(_ file: FoundFile, _ sentence: String?, _ openOutside: @escaping () -> Void) -> FilePane {
        FilePane(view: AnyView(VStack(spacing: 0) {
            FileTitle(name: file.name)
            FileFacts(name: file.name, facts: file.summary, sentence: sentence)
            HStack {
                Spacer()
                Button(file.outsideTitle, action: openOutside).accessibilityIdentifier("library.file.outside")
            }
            .padding(8)
        }))
    }
}

/// The name at the top, as over a table.
struct FileTitle: View {
    let name: String

    var body: some View {
        Text(TableNames.shown(name))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 80) // clear of the window's buttons
            .accessibilityLabel("File \(TableNames.shown(name))")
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

    var body: some View {
        if let pane = host.pane {
            pane.view.id(host.shown)
        } else if let message = host.message {
            FileFacts(name: host.name, sentence: message)
        } else {
            VStack(spacing: 0) {
                FileTitle(name: host.name)
                Spacer()
            }
        }
    }
}
