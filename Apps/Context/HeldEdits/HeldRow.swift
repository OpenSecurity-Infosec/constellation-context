import ContextDomain
import SwiftUI

/// The row at the bottom of a page while an AI has changes waiting there, for
/// all of its work at once; above it, for a moment, what an AI has just saved.
/// Nothing at all otherwise. While the AI is at it still, there is a Stop.
struct HeldRow: View {
    /// Of one pill, with the space above it, and the space below the last.
    private static let height: CGFloat = 60, below: CGFloat = 26
    /// What so many pills need at the foot of a page.
    static func room(_ rows: Int) -> CGFloat { rows == 0 ? 0 : CGFloat(rows) * height + below }

    /// As wide as a pill gets.
    private static let width: CGFloat = 520

    let page: HeldPage
    /// For a page that is only read: leads to where the changes show.
    var show: (() -> Void)?

    var body: some View {
        if page.waiting != nil || page.savedBy != nil || page.said != nil {
            // Reading the theme here makes the row draw again when it changes.
            let _ = ContextTheme.current
            VStack(spacing: Self.height - CtxMetrics.pillHeight) {
                if let said = page.said {
                    pill { _ in
                        Text(said).font(.system(size: 13)).lineLimit(2).accessibilityIdentifier("held.said")
                    }
                }
                if let name = page.savedBy {
                    pill { isSmall in
                        initial(name)
                        Text(page.savedIsWriting ? "Changed this note, still writing" : "\(name) changed this note")
                            .accessibilityLabel(page.savedIsWriting ? "\(name) changed this note, still writing" : "\(name) changed this note")
                            .accessibilityIdentifier("held.saved")
                        Spacer(minLength: 4)
                        if page.savedIsWriting { button("Stop", id: "held.stop", isSmall) { page.stop() } }
                        button("Undo", id: "held.saved.undo", isSmall) { page.undoSaved() }
                    }
                }
                if let waiting = page.waiting {
                    pill { isSmall in
                        initial(waiting.agent)
                        // Stop says as much where there is no room for both.
                        ViewThatFits(in: .horizontal) {
                            Text(Self.count(waiting))
                            Text(Self.changes(waiting) ?? Self.count(waiting))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(waiting.agent): \(Self.count(waiting))")
                        .accessibilityIdentifier("held.count")
                        Spacer(minLength: 4)
                        if waiting.isWriting { button("Stop", id: "held.stop", isSmall) { page.stop() } }
                        if waiting.changes > 0 {
                            if let show {
                                button("Show", id: "held.show", isSmall, isMain: true, action: show)
                            } else {
                                button("Undo", id: "held.undoAll", isSmall) { page.undoTurn() }
                                button("Keep", id: "held.keepAll", isSmall, isMain: true) { page.keepTurn() }
                            }
                        }
                    }
                    .help(waiting.agent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, Self.below)
        }
    }

    /// "3 changes, still writing".
    static func count(_ waiting: HeldPage.Waiting) -> String {
        guard let changes = changes(waiting) else { return "Still writing" }
        return waiting.isWriting ? changes + ", still writing" : changes
    }

    private static func changes(_ waiting: HeldPage.Waiting) -> String? {
        guard waiting.changes > 0 else { return nil }
        let changes = waiting.changes == 1 ? "1 change" : "\(waiting.changes) changes"
        return waiting.notes > 1 ? "\(changes) in \(waiting.notes) notes" : changes
    }

    /// With small buttons where the page is too narrow for the others.
    private func pill(@ViewBuilder _ content: @escaping (_ isSmall: Bool) -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content(false) }.frame(width: Self.width - 32)
            HStack(spacing: 8) { content(false) }
            HStack(spacing: 6) { content(true) }
        }
        .font(.system(size: 15))
        .foregroundStyle(Color.ctx(.text))
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: CtxMetrics.pillHeight)
        .ctxPanel(radius: CtxMetrics.pillHeight / 2)
        .accessibilityElement(children: .contain)
    }

    private func initial(_ name: String) -> some View {
        Text(HeldAgent.letter(name))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.ctx(.deep))
            .frame(width: 20, height: 20)
            .background(Color.ctx(HeldAgent.token(name)), in: Circle())
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func button(_ title: String, id: String, _ isSmall: Bool, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        let button = Button(title, action: action).focusable(false).fixedSize().accessibilityIdentifier(id)
        if isSmall { button.buttonStyle(HeldSmallButton(isMain: isMain)) } else if isMain { button.buttonStyle(.ctxPrimary) } else { button.buttonStyle(.ctxOutline) }
    }
}

/// The page's buttons, for a narrow window.
private struct HeldSmallButton: ButtonStyle {
    var isMain: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
        configuration.label
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .foregroundStyle(Color.ctx(isMain ? .deep : .text))
            .background(shape.fill(isMain ? Color.ctx(.text) : .clear))
            .overlay(shape.strokeBorder(Color.ctx(isMain ? .text : .faint), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
    }
}
