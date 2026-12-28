import AppKit
@testable import ContextAI
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// The page as the app has it: the writer, tables and properties, the list
/// over a tag and Stretch on one page, in that order. Each has its own suite;
/// here they must leave one another alone.
@MainActor
@Suite(.serialized) struct PageFeaturesTogetherTests {
    private static let page = "# Birch retest\n\nBirch \n\n\(stretchParagraph)\n\nask **Tom** about it\n"

    private func writer(_ transport: WriterTransport, _ settings: SettingsBox) -> WriterExtension {
        WriterExtension(WriterEnvironment(
            settings: { settings.value }, hasKey: { true },
            baseClient: { ModelClient(config: ModelConfig(baseURL: URL(string: "https://example.invalid/v1")!, model: "base"), apiKey: "k", transport: transport) },
            markOutcome: { _, _ in }, clock: QuickClock(), privacy: { WriterExtension.privacy(for: $0) }))
    }

    @Test func aTagASkillLeftOutAndAStretchOnOnePage() async throws {
        let (writing, stretching, settings) = (WriterTransport(), WriterTransport(), SettingsBox())
        stretching.reply = { _, _ in stretchAnswer() }
        let stretch = StretchDesk.make(stretching)
        let bench = try await TagBench(Self.page, before: [writer(writing, settings), NoteTableExtension()], after: [stretch])
        defer { bench.end() }
        let tv = bench.tv, storage = try #require(tv.textStorage)
        func range(_ words: String) -> NSRange { (tv.string as NSString).range(of: words) }
        func font(_ words: String) -> NSFont? {
            let place = range(words).location
            return place == NSNotFound ? nil : storage.attribute(.font, at: place, effectiveRange: nil) as? NSFont
        }
        /// The marks as the page draws them: the text itself keeps them.
        func areMarksHidden() -> Bool {
            let line = (tv.string as NSString).lineRange(for: range("**Tom"))
            guard let content = tv.textContentStorage,
                  let drawn = content.delegate?.textContentStorage?(content, textParagraphWith: line)?.attributedString else { return false }
            let mark = (drawn.string as NSString).range(of: "**")
            return (drawn.attribute(.font, at: mark.location, effectiveRange: nil) as? NSFont).map { $0.pointSize < 1 } ?? false
        }
        func looksCalm(_ when: String) {
            #expect(font("Birch retest") == ContextTheme.titleFont, "\(when): the title")
            #expect(areMarksHidden(), "\(when): marks")
            if range("skills-off").length > 0 { #expect(font("skills-off").map { $0.pointSize < 1 } == true, "\(when): the properties are folded away") }
        }
        tv.setSelectedRange(NSRange(location: NSMaxRange(range("\nBirch ")), length: 0))
        looksCalm("at first")

        // The list has Tab for as long as it is open, whatever the writer has.
        try await bench.open("#ret")
        bench.desk.pump(0.3)
        #expect(bench.list.isOpen)
        bench.click(skill: 0)
        try bench.key(48, "\t")
        let tagged = tv.string
        #expect(tagged.hasPrefix("---\n") && tagged.hasSuffix(Self.page.replacingOccurrences(of: "\nBirch \n", with: "\nBirch #retest\n")), "\(tagged)")
        #expect(bench.off == ["client-report"])
        #expect(tv.selectedRange() == NSRange(location: NSMaxRange(range("#retest")), length: 0))
        bench.desk.pump(0.1)
        looksCalm("after the tag")

        // What the writer writes from, over all of it: Esc takes only that away.
        let from = try #require(tv.extensions.lazy.compactMap { $0 as? WriterExtension }.first)
        #expect(from.openPanel() == nil && from.panel.isOpen)
        bench.desk.pump(0.1)
        looksCalm("with the panel")
        try bench.escape()
        #expect(!from.panel.isOpen && tv.string == tagged && tv.sideRoom == 0)

        // The paragraph below is pulled shorter; the front matter above it stays.
        StretchLedger.shared(for: bench.desk.vault).loadNow()
        #expect(stretch.open(range(stretchParagraph)))
        try await bench.until("the lengths") { stretch.stops.count == 3 && !stretch.isAsking && !stretching.bodies.isEmpty }
        #expect(!stretching.bodies.contains { $0.contains("skills-off") })
        let start = stretch.grip.frame.midY
        stretch.grab(at: start)
        let layout = try #require(stretch.layout())
        stretch.pull(to: start + layout.place(of: .keyPoints) - layout.box)
        stretch.letGo()
        stretch.finish()
        #expect(tv.string == tagged.replacingOccurrences(of: stretchParagraph, with: stretchPoints))
        bench.desk.pump(0.1)
        looksCalm("after the stretch")

        // Each is a step of its own, the last one first.
        tv.stepThroughHistory(undo: true)
        #expect(tv.string == tagged)
        bench.desk.pump(0.1)
        looksCalm("after the first undo")
        tv.stepThroughHistory(undo: true)
        #expect(bench.off.isEmpty && !tv.string.contains("skills-off"))
        #expect(tv.string == Self.page.replacingOccurrences(of: "\nBirch \n", with: "\nBirch #ret\n"))
        bench.desk.pump(0.1)
        looksCalm("after both")
    }
}
