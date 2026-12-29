import AppKit
import ContextDomain
import SwiftUI

/// The row at the bottom of a page while an AI has changes waiting there, for
/// all of its work at once; above it, for a moment, what an AI has just saved.
/// Nothing at all otherwise. While the AI is at it still, there is a Stop.
///
/// For lines that are only filled in below the person's it is a plain line of
/// the page that says which words are whose (board 2).
struct HeldRow: View {
    /// Of one pill, with the space above it, and the space below the last.
    private static let height: CGFloat = 60, below: CGFloat = 26
    /// What so many pills need at the foot of a page.
    static func room(_ rows: Int, isPlain: Bool = false) -> CGFloat { rows == 0 ? 0 : CGFloat(rows) * height + below + (isPlain ? lift + over : 0) }
    /// The plain line stands higher than a pill, and goes on past the text at
    /// the right, where there is room for it.
    private static let lift: CGFloat = 16
    /// What the plain line hides of the page above its buttons.
    private static let over: CGFloat = 12
    private static let beyond: CGFloat = 44

    /// As wide as a pill gets, and the space beside and in it.
    private static let width: CGFloat = 520, beside: CGFloat = 12, pad: CGFloat = 16

    let page: HeldPage
    /// For a page that is only read: leads to where the changes show.
    var show: (() -> Void)?
    /// From here to the bottom of the page, where words would show again below
    /// the plain line.
    var beneath: CGFloat = 0
    /// What there is for the row. It is measured once for a window size, not by
    /// trying what fits: that was done again with each key typed on the page.
    @State private var room: CGFloat = Self.width + 2 * Self.beside
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if page.rows > 0 {
            // Reading the theme here makes the row draw again when it changes.
            let _ = ContextTheme.current
            VStack(spacing: Self.height - CtxMetrics.pillHeight) {
                if let said = page.said {
                    pill("", []) { _, _ in
                        Text(said).font(.system(size: 13)).lineLimit(2).accessibilityIdentifier("held.said")
                    }
                }
                if let name = page.savedBy {
                    let what = page.savedInRow ? "a row" : "this note", words = page.savedIsWriting ? "Changed \(what), still writing" : "\(name) changed \(what)"
                    pill(words, page.savedIsWriting ? ["Stop", "Undo"] : ["Undo"]) { isSmall, _ in
                        initial(name)
                        Text(words)
                            .accessibilityLabel(page.savedIsWriting ? "\(name) changed \(what), still writing" : "\(name) changed \(what)")
                            .accessibilityIdentifier("held.saved")
                        Spacer(minLength: 4)
                        if page.savedIsWriting { button("Stop", id: "held.stop", isSmall) { page.stopSaved() } }
                        button("Undo", id: "held.saved.undo", isSmall) { page.undoSaved() }
                    }
                }
                ForEach(page.writers) { writer in
                    pill("Still writing", ["Stop"]) { isSmall, _ in
                        initial(writer.agent)
                        Text("Still writing")
                            .accessibilityLabel("\(writer.agent): still writing")
                            .accessibilityIdentifier("held.writer")
                        Spacer(minLength: 4)
                        button("Stop", id: "held.stop", isSmall) { page.stop(writer.agent) }
                    }
                    .help(writer.agent)
                }
                if let waiting = page.waiting, Self.isPlain(waiting), show == nil {
                    filledIn(waiting)
                } else if let waiting = page.waiting {
                    pill(Self.count(waiting), (waiting.isWriting ? ["Stop"] : []) + (waiting.changes == 0 ? [] : waiting.isElsewhere || show != nil ? ["Show"] : ["Undo", "Keep"])) { isSmall, isShort in
                        initial(waiting.agent)
                        // Stop says as much where there is no room for both.
                        Text(isShort ? Self.changes(waiting) ?? Self.count(waiting) : Self.count(waiting))
                            .accessibilityLabel("\(waiting.agent): \(Self.count(waiting))")
                            .accessibilityIdentifier("held.count")
                        Spacer(minLength: 4)
                        if waiting.isWriting { button("Stop", id: "held.stop", isSmall) { page.stop() } }
                        if waiting.changes > 0 {
                            if waiting.isElsewhere {
                                button("Show", id: "held.show", isSmall, isMain: true) { page.showElsewhere() }
                            } else if let show {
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
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .padding(.bottom, Self.below)
        }
    }

    static func isPlain(_ waiting: HeldPage.Waiting) -> Bool { waiting.isFillIn && !waiting.isWriting }

    /// From where the page's text begins, which the window centers.
    private func filledIn(_ waiting: HeldPage.Waiting) -> some View {
        let size = ContextSettings.shared.fontSize, ratio = page.openEditor.view?.look.columnRatio ?? CanvasTypography.columnWidthRatio
        let text = min(ratio * size, room - 2 * Self.beside), beyond = max(0, min(Self.beyond, (room - text) / 2 - Self.beside)), column = text + beyond, whole = Self.whose(isDark: scheme == .dark)
        func fits(_ words: String) -> Bool { ceil((words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14)]).width) + 72 * 2 + 3 * 8 <= column }
        return HStack(spacing: 8) {
            // The shorter one says as much beside the page itself.
            if let words = [whole, "Gray is what the AI added."].first(where: fits) {
                Text(words)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.secondary))
                    .lineLimit(1)
                    .accessibilityLabel("\(whole) \(Self.count(waiting)) by \(waiting.agent)")
                    .accessibilityIdentifier("held.whose")
            }
            Spacer(minLength: 8)
            button("Undo", id: "held.undoAll", false) { page.undoTurn() }
            button("Keep", id: "held.keepAll", false, isMain: true) { page.keepTurn() }
        }
        .frame(width: max(0, column), height: CtxMetrics.pillHeight)
        // Words that scroll below it don't mix with it, nor what is in the margin.
        .background(Color.ctx(.window).padding(.top, -6).padding(.bottom, -Self.below - Self.lift - beneath).padding(.horizontal, -FilledText.margin - 4))
        .padding(.leading, beyond)
        .padding(.bottom, Self.lift)
        .help(waiting.agent)
        .accessibilityElement(children: .contain)
    }

    /// The person's words have the page's own color.
    static func whose(isDark: Bool) -> String { "\(isDark ? "White" : "Black") is yours. Gray is what the AI added." }

    /// "3 changes, still writing".
    static func count(_ waiting: HeldPage.Waiting) -> String {
        guard let changes = changes(waiting) else { return "Still writing" }
        return waiting.isWriting ? changes + ", still writing" : changes
    }

    private static func changes(_ waiting: HeldPage.Waiting) -> String? {
        guard waiting.changes > 0 else { return nil }
        let changes = waiting.changes == 1 ? "1 change" : "\(waiting.changes) changes"
        if waiting.isElsewhere, waiting.notes == 1 { return changes + " in another note" }
        return waiting.notes > 1 ? "\(changes) in \(waiting.notes) notes" : changes
    }

    /// With small buttons where the page is too narrow for the others, and
    /// fewer words where these don't leave enough either.
    private func pill(_ words: String, _ buttons: [String], @ViewBuilder _ content: (_ isSmall: Bool, _ isShort: Bool) -> some View) -> some View {
        let inside = min(Self.width, room - 2 * Self.beside) - 2 * Self.pad
        let isSmall = Self.need(words, buttons, isSmall: false) > inside
        return HStack(spacing: isSmall ? 6 : 8) { content(isSmall, isSmall && Self.need(words, buttons, isSmall: true) > inside) }
        .frame(maxWidth: Self.width - 2 * Self.pad)
        .font(.system(size: 15))
        .foregroundStyle(Color.ctx(.text))
        .lineLimit(1)
        .padding(.horizontal, Self.pad)
        .frame(height: CtxMetrics.pillHeight)
        .ctxPanel(radius: CtxMetrics.pillHeight / 2)
        .padding(.horizontal, Self.beside)
        .accessibilityElement(children: .contain)
    }

    /// How wide the letter, the words and the buttons are side by side.
    static func need(_ words: String, _ buttons: [String], isSmall: Bool) -> CGFloat {
        func width(_ text: String, _ size: CGFloat) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width) }
        let all = buttons.reduce(0) { $0 + (isSmall ? width($1, 13) + 18 : max(72, width($1, 14) + 32)) }
        return 20 + width(words, 15) + 4 + all + CGFloat(buttons.count + 2) * (isSmall ? 6 : 8)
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
