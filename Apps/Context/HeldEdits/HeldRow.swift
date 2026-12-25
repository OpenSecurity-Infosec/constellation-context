import SwiftUI

/// The row at the bottom of a page while an AI has changes waiting there, for
/// all of its work at once; above it, for a moment, what an AI has just saved.
/// Nothing at all otherwise.
struct HeldRow: View {
    /// Of one pill, with the space around it.
    static let height: CGFloat = 40

    let page: HeldPage
    /// For a page that is only read: leads to where the changes show.
    var show: (() -> Void)?

    var body: some View {
        if page.waiting != nil || page.savedBy != nil || page.said != nil {
            VStack(spacing: 6) {
                if let said = page.said {
                    pill { Text(said).accessibilityIdentifier("held.said") }
                }
                if let name = page.savedBy {
                    pill {
                        initial(name)
                        Text("\(name) changed this note").accessibilityIdentifier("held.saved")
                        button("Undo", id: "held.saved.undo") { page.undoSaved() }
                    }
                }
                if let waiting = page.waiting {
                    pill {
                        initial(waiting.agent)
                        Text(Self.count(waiting))
                            .accessibilityLabel("\(waiting.agent): \(Self.count(waiting))")
                            .accessibilityIdentifier("held.count")
                        if let show {
                            button("Show", id: "held.show", isMain: true, action: show)
                        } else {
                            button("Undo", id: "held.undoAll") { page.undoTurn() }
                            button("Keep", id: "held.keepAll", isMain: true) { page.keepTurn() }
                        }
                    }
                    .help(waiting.agent)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    static func count(_ waiting: HeldPage.Waiting) -> String {
        let changes = waiting.changes == 1 ? "1 change" : "\(waiting.changes) changes"
        return waiting.notes > 1 ? "\(changes) in \(waiting.notes) notes" : changes
    }

    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10, content: content)
            .font(.system(size: 12))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .contain)
    }

    private func initial(_ name: String) -> some View {
        Text(name.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.ctxEditorBackground)
            .frame(width: 18, height: 18)
            .background(Color.ctxAccent, in: Circle())
            .accessibilityHidden(true)
    }

    private func button(_ title: String, id: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .fontWeight(.semibold)
            .foregroundStyle(isMain ? Color.ctxAccent : Color.secondary)
            .focusable(false)
            .accessibilityIdentifier(id)
    }
}
