import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// At the bottom of a note another app has just opened: what the person had
/// asked for, and who opened it.
struct OpenerPill: View {
    /// Above the window's bottom edge, and the space kept clear above the pill.
    static let bottom: CGFloat = 43, above: CGFloat = 8

    private static let shape = RoundedRectangle(cornerRadius: CtxMetrics.pillHeight / 2, style: .circular)

    var request: String?
    var name: String

    var body: some View {
        HStack(spacing: 14) {
            Circle().fill(Color.ctx(.good)).frame(width: 8, height: 8).accessibilityHidden(true)
            if let request {
                Text("“\(request)”")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.ctx(.secondary))
                    .truncationMode(.tail)
                    .help(request)
                    .accessibilityIdentifier("overlay.request")
                Spacer(minLength: 10)
            }
            Text("Opened by \(name)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.ctx(.text))
                .truncationMode(.middle)
                .layoutPriority(1)
                .accessibilityIdentifier("overlay.openedBy")
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
        .frame(height: CtxMetrics.pillHeight)
        .frame(maxWidth: request == nil ? nil : 500)
        .background(Self.shape.fill(Color.ctx(.panel)))
        .overlay(Self.shape.strokeBorder(Color.ctx(.faint), lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Who opened the note on the page. It is of that note only.
struct NoteOpener: Equatable {
    var pad: Pad
    var note: UUID
    var name: String
}

extension ContextWindowController {
    /// Nil also while an AI's proposal has the place of the pill.
    var shownOpener: NoteOpener? { aiState == .idle ? opener : nil }

    /// How far up from the window's bottom edge the pill reaches, with the
    /// space above it. Nil without one.
    var openerRoom: CGFloat? {
        guard shownOpener != nil else { return nil }
        let below = editor.view?.vimStatus.mode == nil ? OpenerPill.bottom : VimLine.height + 8
        return below + CtxMetrics.pillHeight + OpenerPill.above
    }

    var sourceActions: SourceActions {
        SourceActions(
            find: { [weak self] targets in
                guard let vault = self?.workspace.vault else { return [] }
                return targets.map { SourceLink.find($0, in: vault) }
            },
            open: { [weak self] in self?.openSource($0) })
    }

    /// Always inside Context, whatever the file is. It is looked at again
    /// first, because it may have changed since the link was drawn.
    func openSource(_ link: SourceLink) {
        guard let path = link.path.flatMap({ SourceLink.safe($0, in: workspace.vault) }) else {
            return sayMissing("That file isn't in Context anymore.")
        }
        openInContext(path: path, isNote: isNote(path))
    }

    /// Obsidian's boards are Markdown files too.
    private func isNote(_ path: String) -> Bool {
        let name = path.lowercased()
        guard name.hasSuffix(".md"), !name.hasSuffix(".excalidraw.md") else { return false }
        return (try? DocumentRecognizer.recognize(workspace.vault.url(forRelativePath: path)).kind) ?? .note == .note
    }
}
