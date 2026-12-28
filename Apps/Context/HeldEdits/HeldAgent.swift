import AppKit
import ContextAutomation
import ContextDomain
import ContextStore
import ContextVault

/// An AI as the page shows it: its name, its letter and its one color, the
/// same as in "What the AIs changed".
enum HeldAgent {
    /// "claude-code" is Claude Code. One Context doesn't know goes by the name
    /// it gave itself.
    static func name(_ turn: AgentTurn) -> String {
        let name = AIHistoryReader.agentName(turn)
        return ClientApp.written(name)?.title ?? name
    }

    static func token(_ name: String) -> ThemeToken { AIHistoryColors.token(name) }
    static func letter(_ name: String) -> String { name.first.map { String($0).uppercased() } ?? "?" }

    /// The round letter, on the page.
    static func drawLetter(_ name: String, in circle: NSRect, size: CGFloat) {
        ContextTheme.color(token(name)).setFill()
        NSBezierPath(ovalIn: circle).fill()
        let letter = NSAttributedString(string: letter(name), attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: ContextTheme.color(.deep)])
        let box = letter.size()
        letter.draw(at: NSPoint(x: circle.midX - box.width / 2, y: circle.midY - box.height / 2))
    }
}

/// What an AI would change in the front matter of another note, for a table
/// on this page that has a cell for it.
struct HeldCell: Hashable, Sendable {
    var key: HeldKey
    var agent: String
    var why: String
    /// The note the row stands for.
    var path: String
    /// In small letters, as a table compares its columns.
    var property: String
    var new: [String]
    /// The change does more than a table can show, such as words in the note.
    var hasMore = false

    /// The properties a waiting change would leave with another value. `text`
    /// is the note's file.
    static func all(of turn: AgentTurn, at path: String, in text: String) -> [HeldCell] {
        let text = LineEndings.plain(text), before = MarkdownDocument(parsing: text)
        guard before.header != nil else { return [] }
        let name = HeldAgent.name(turn)
        return Workspace.agentMarks(for: path, in: text, turns: [turn]).filter { !$0.isConflicted }.flatMap { mark -> [HeldCell] in
            let after = MarkdownDocument(parsing: (text as NSString).replacingCharacters(in: mark.range, with: LineEndings.plain(mark.replacement)))
            var hasMore = after.body != before.body
            var cells = Set(after.keys + before.keys).sorted().compactMap { property -> HeldCell? in
                let now = NoteTableSource.held(after, [property])
                // A value a cell can't show in full is not shown as one.
                guard now != .more else {
                    if after.lines(for: property) != before.lines(for: property) { hasMore = true }
                    return nil
                }
                guard now.items != NoteTableSource.held(before, [property]).items else { return nil }
                return HeldCell(
                    key: HeldKey(turn: mark.turn, change: mark.change), agent: name, why: CleanText.line(mark.why, limit: 240),
                    path: path, property: property.lowercased(), new: now.items.map { CleanText.line($0, limit: 120) }
                )
            }
            for index in cells.indices { cells[index].hasMore = hasMore }
            return cells
        }
    }
}

/// Which changes to other notes a page shows.
struct HeldShown: Equatable, Sendable {
    /// All they would do is on the page, so they can be decided there.
    var full: Set<HeldKey> = []
    /// They do more than the page shows, such as words in the note itself.
    var partly: Set<HeldKey> = []

    var isEmpty: Bool { full.isEmpty && partly.isEmpty }
}

/// A part of the page that shows changes to other notes, such as a table.
@MainActor
protocol HeldFollower: AnyObject {
    func follow(_ cells: [HeldCell], on page: HeldPage) -> HeldShown
    /// The notes it has on the page.
    var paths: Set<String> { get }
    /// These were just kept, and are in their notes now. `takeBack` has them
    /// wait again, for ⌘Z.
    func kept(_ keys: Set<HeldKey>, takeBack: @escaping @MainActor (Set<HeldKey>) throws -> Void)
}
