import AppKit
import ContextAI
import ContextDomain
import ContextVault
import SwiftUI

/// What an AI would be given for a note, so the person can see it: the
/// note as it is typed, run through the same `TextGuard` the AI actions
/// use (private notes are refused, passwords and keys blacked out).
/// Nothing here is logged or kept.
struct AIGets: Equatable {
    enum Content: Equatable {
        /// No AI gets this note.
        case isPrivate
        /// A pack for the AIs on its list only.
        case clientData
        /// The file or its companion holds something back, so the app's AI
        /// actions, which send whole notes, refuse it.
        case heldBack
        case empty
        case text(String)
    }

    var content: Content

    init(text: String, textGuard: TextGuard, heldBack: Bool = false) {
        if !PackManifest.mayOpen(text, ai: nil) {
            content = .clientData
        } else if textGuard.isPrivate(text) {
            content = .isPrivate
        } else if heldBack {
            content = .heldBack
        } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = .empty
        } else {
            content = .text(textGuard.cover(text))
        }
    }

    /// The text an AI receives, or nil when it receives none.
    var text: String? {
        if case .text(let text) = content { return text }
        return nil
    }

    /// Rough size, a token being about four characters.
    var tokens: Int { ((text?.count ?? 0) + 3) / 4 }
}

/// Anything the header needs to point at, held weakly.
final class ViewBox {
    weak var view: NSView?
}

/// Fills `box` with the view it sits behind.
struct ViewAnchor: NSViewRepresentable {
    let box: ViewBox
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { box.view = view }
}

/// The popover's content: read-only, scrollable.
struct AIGetsView: View {
    let gets: AIGets

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What the AI gets")
                .font(.system(size: 12, weight: .semibold))
            switch gets.content {
            case .isPrivate:
                Text("This note is private. No AI gets it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .clientData:
                Text("This pack is marked Client data. Only the AIs on its list can open it. Context’s own AI won’t get it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .heldBack:
                Text("This note is marked private, or parts of it are left out. Context’s AI won’t get it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .empty:
                Text("The note is empty. Nothing is sent.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .text(let text):
                ScrollView {
                    Text(text)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("About \(gets.tokens) tokens")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 320, height: 240, alignment: .topLeading)
        .accessibilityIdentifier("overlay.aiGetsPopover")
    }
}

extension ContextWindowController {
    /// Opens the "What the AI gets" popover for the note as typed, after
    /// asking the file as well, as an AI action does before it sends.
    @discardableResult
    func showAIGets() -> Task<AIGets?, Never> {
        commitMarkedText()
        let (pad, id, workspace) = (pad, noteID, workspace)
        return Task { @MainActor [weak self] in
            let heldBack = await Self.isPrivateNow(pad, id, in: workspace)
            guard let self, self.pad == pad, noteID == id else { return nil }
            let gets = AIGets(text: note.text, textGuard: Self.textGuard(workspace.vault), heldBack: heldBack)
            chrome.aiGets = gets
            return gets
        }
    }

    /// Opens the share picker with the note's text as plain Markdown.
    func shareNote() {
        commitMarkedText()
        let text = note.text
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            NSSound.beep()
            return
        }
        if let view = chrome.shareAnchor.view, view.window != nil {
            sharePresenter(text, view, view.bounds)
        } else if let content = window.contentView {
            let rect = NSRect(x: content.bounds.maxX - 60, y: content.bounds.maxY - ZenMetrics.headerHeight, width: 24, height: 22)
            sharePresenter(text, content, rect)
        }
    }
}
