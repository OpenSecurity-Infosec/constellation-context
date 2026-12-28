import AppKit
import ContextDomain
import ContextVault

/// The right half for a skill, prompt, voice, pack or rules file: what it is
/// for, what it comes with and where it lives. Only what Context knows: no
/// row is drawn for a fact it does not have.
struct FinderKindFacts: Equatable, Sendable {
    var summary: String
    /// Tags without their #.
    var tags: [String]
    /// Folders a skill comes with, for all notes in them.
    var folders: [String] = []
    /// "the original": every file Context holds is the original.
    var livesIn: [(name: String, state: String)] = [("Context", "the original")]

    /// "14 times this month, last on Larkspur summary". Empty when no use of it
    /// is known.
    var used = ""
    /// About how much of an AI's reading it takes, in tokens.
    var tokens = 0

    static func == (a: Self, b: Self) -> Bool {
        a.summary == b.summary && a.tags == b.tags && a.folders == b.folders && a.used == b.used && a.tokens == b.tokens
            && a.livesIn.map(\.name) == b.livesIn.map(\.name) && a.livesIn.map(\.state) == b.livesIn.map(\.state)
    }

    /// What brings it along, as it is written: `#report`, `Clients/`.
    var comesWith: [String] { tags.map { "#" + $0 } + folders.map { $0 + "/" } }

    /// The first paragraph that is words, not a heading, and not too long.
    static func summary(of body: String) -> String {
        for block in body.components(separatedBy: "\n\n") {
            let text = block.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.hasPrefix("#"), !text.hasPrefix("```") else { continue }
            return shortened(text)
        }
        return ""
    }

    private static func shortened(_ text: String) -> String {
        let one = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return one.count > 240 ? String(one.prefix(240)) + "…" : one
    }
}

extension FinderKindFacts {
    /// What Context wrote down about a skill: the apps with a copy, and who
    /// read it. Without anything written down no line is added.
    mutating func add(_ standing: SkillStanding) {
        livesIn += standing.copies.map { copy in (copy.name, copy.state == .same ? "same" : copy.words) }
        guard let last = standing.last else { return }
        let times = switch standing.usedThisMonth {
        case 0: "Not this month"
        case 1: "Once this month"
        case 2: "Twice this month"
        default: "\(standing.usedThisMonth.formatted()) times this month"
        }
        used = times + (last.note.map { ", last on " + SkillPlacesColumn.title($0) } ?? ", last on its own")
    }

    /// A skill comes along by what its own front matter says, and by nothing
    /// else: a tag in its text brings nothing. One that is not right by the
    /// format comes with nothing at all.
    init(of document: MarkdownDocument, isSkill: Bool, path: String, text: String) {
        self.init(summary: Self.summary(of: document.body), tags: isSkill ? [] : document.tags)
        guard isSkill, let skill = SkillFile(parsing: text) else { return }
        if !skill.description.isEmpty { summary = Self.shortened(skill.description) }
        if skill.isValid(folder: ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent) {
            (tags, folders) = (skill.contextTags, skill.contextFolders)
        }
    }
}

/// Drawn as one picture: it holds a few lines, and no file is read here.
final class FinderKindPane: NSView {
    private var title = ""
    private var kind = ""
    private var facts = FinderKindFacts(summary: "", tags: [])

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Preview")
        setAccessibilityIdentifier("finder.kindPane")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(title: String, kind: String, _ facts: FinderKindFacts) {
        (self.title, self.kind, self.facts) = (title, kind, facts)
        let spoken = [title, kind, facts.summary,
                      facts.comesWith.isEmpty ? "" : "Comes with " + facts.comesWith.joined(separator: ", "),
                      facts.livesIn.isEmpty ? "" : "Lives in " + facts.livesIn.map { "\($0.name), \($0.state)" }.joined(separator: ", "),
                      facts.used.isEmpty ? "" : "Used " + facts.used, cost ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ". ")
        setAccessibilityValue(spoken)
        needsDisplay = true
    }

    private var cost: String? {
        facts.tokens > 0 ? "Costs about \(facts.tokens.formatted()) tokens each time it\u{2019}s read" : nil
    }

    private static func text(_ string: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular,
                             lines: CGFloat = 1, line: CGFloat) -> (NSAttributedString, CGFloat) {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = line
        style.maximumLineHeight = line
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        return (NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style,
        ]), line)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.clip(to: bounds)
        defer { context.restoreGState() }
        let left: CGFloat = 31, width = max(0, bounds.width - left - 33)
        let ink = ContextTheme.ink, soft = ContextTheme.color(.secondary)
        var y: CGFloat = 17
        func line(_ string: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .regular, height: CGFloat) {
            Self.text(string, size, color, weight: weight, line: height).0
                .draw(with: NSRect(x: left, y: y, width: width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        line(title, 18, ink, weight: .semibold, height: 27)
        y += 30
        if !facts.summary.isEmpty {
            let (summary, _) = Self.text(facts.summary, 15, soft, lines: 3, line: 23)
            let box = summary.boundingRect(with: NSSize(width: width, height: 23 * 4), options: [.usesLineFragmentOrigin])
            let height = min(ceil(box.height), 23 * 4)
            summary.draw(with: NSRect(x: left, y: y, width: width, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y += height + 19
        } else {
            y += 18
        }
        if !facts.comesWith.isEmpty {
            line("Comes with", 13, soft, height: 20)
            y += 24
            var x = left
            for one in facts.comesWith.prefix(8) {
                let label = Self.text(one, 14, ink, line: 22).0
                let chip = ceil(label.size().width) + 24
                if x + chip > left + width, x > left { x = left; y += 36 }
                let box = NSRect(x: x, y: y, width: min(chip, width), height: 28)
                ContextTheme.color(.panel).setFill()
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
                path.fill()
                ContextTheme.color(.faint).setStroke()
                path.stroke()
                label.draw(with: NSRect(x: box.minX + 12, y: box.minY + 1, width: box.width - 24, height: 22), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                x += chip + 8
            }
            y += 50
        }
        if !facts.livesIn.isEmpty {
            line("Lives in", 13, soft, height: 20)
            y += 26
            for place in facts.livesIn {
                line(place.name, 15, ink, height: 22)
                // The original is only said; a copy says whether it is the same.
                let color = place.state == "the original" ? soft : ContextTheme.color(place.state == "same" ? .good : .live)
                let state = Self.text(place.state, 14, color, line: 22).0
                let size = ceil(state.size().width)
                state.draw(with: NSRect(x: left + width - size - 1, y: y, width: size + 1, height: 22), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                y += 30
            }
            y += 12
        }
        if !facts.used.isEmpty {
            line("Used", 13, soft, height: 20)
            y += 24
            line(facts.used, 15, ink, height: 22)
            y += 30
        }
        if let cost { line(cost, 14, soft, height: 22) }
    }
}
