import ContextDomain
import Foundation

/// Review just the direct checkbox children of a handed Plan: line. The
/// saved note determines order. Only a digest goes in the progress record.
struct HandedPlan {
    struct Step {
        let id: String
        let text: String

        var isDraft: Bool {
            guard text.hasPrefix("Draft: ") else { return false }
            let topic = text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
            return !topic.isEmpty && !topic.hasPrefix("!")
        }
    }

    static func isTitle(_ words: String) -> Bool {
        words.lowercased().hasPrefix("plan: ") && words.utf8.count <= 512
    }

    static func next(in note: NoteLines, at index: Int, for line: HandedLine) throws -> Step? {
        let title = note.lines[index]
        let base = NoteLines(Array(line.base))
        guard base.lines.indices.contains(line.line), title.box == .open, isTitle(title.words), !title.words.contains("~~"),
              !title.words.contains(BlackOut.mark),
              note.lines.count(where: { $0.words == title.words }) == 1,
              base.lines[line.line].words == title.words else { throw HandedLineError.lineGone }
        let covered = Set(line.reports.compactMap { $0.placed ? $0.step : nil })
        var seen: Set<String> = [], next: Step?
        let indent = title.indent + 2
        for child in note.lines.dropFirst(index + 1) where !child.isBlank {
            guard child.indent > title.indent else { break }
            // A nested list in a progress report never becomes a step.
            guard child.indent == indent else { continue }
            let text = child.words
            guard child.box != .none else {
                // Do not treat an example inside a code block as a task.
                if text.contains("```") || text.contains("~~~") { throw HandedLineError.lineGone }
                continue
            }
            guard child.box == .open else { continue }
            if text.contains("~~"), !text.hasPrefix("!") {
                guard text.hasPrefix("~~"), text.hasSuffix("~~"), text.count > 4,
                      !text.dropFirst(2).dropLast(2).contains("~~") else { throw HandedLineError.lineGone }
                continue
            }
            guard !text.isEmpty, text.utf8.count <= 1024, !text.contains(BlackOut.mark),
                  seen.count < 100, seen.insert(text).inserted else { throw HandedLineError.lineGone }
            let id = NoteVersion.fullHash(text.precomposedStringWithCanonicalMapping.utf8)
            if next == nil, !covered.contains(id) { next = Step(id: id, text: text) }
        }
        return next
    }
}
