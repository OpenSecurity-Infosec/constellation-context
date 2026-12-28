import AppKit
@testable import ContextApp
import ContextDomain
import Foundation
import Testing

/// A page of finished writing has its own type, and the paragraphs around the
/// one being written step back. Its text is never touched.
@MainActor
@Suite(.serialized) struct WritingLookTests {
    static let report = """
    # What we found at Larkspur
    #report
    We spent two weeks inside Larkspur's web app.
    Two things **didn't** hold up, and `one` more is close.

    ## What to do
    - end the old links
    - hide the version

    | Finding | Severity |
    | --- | --- |
    | Old links | High |

    Last words.

    """

    private let marks = EditorQuietMarksTests()

    private func open(_ text: String = report, focus: WritingFocus? = nil) throws -> (desk: Desk, tv: ContextTextView) {
        let desk = try Desk(text)
        desk.controller.window.setContentSize(NSSize(width: 1180, height: 760))
        let tv = try desk.overlayView()
        if let focus { tv.install([focus], scroll: try #require(tv.enclosingScrollView)) }
        tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        desk.pump(0.2)
        return (desk, tv)
    }

    private func font(_ tv: ContextTextView, _ words: String) throws -> NSFont {
        let place = (tv.string as NSString).range(of: words)
        return try #require(tv.textStorage?.attribute(.font, at: place.location, effectiveRange: nil) as? NSFont)
    }

    private func isSerif(_ font: NSFont) -> Bool { font.fontName.contains("NewYork") || font.familyName?.contains("New York") == true }

    // MARK: - Which pages

    @Test func aPageOfFinishedWritingIsSetInTheSerif() throws {
        try marks.sized(18) {
            let (desk, tv) = try open()
            defer { desk.close() }
            #expect(tv.look.isWriting)
            for words in ["We spent", "didn't", "end the old", "Last words"] {
                #expect(try isSerif(font(tv, words)) && font(tv, words).pointSize == 21, "\(words)")
            }
            #expect(try isSerif(font(tv, "What to do")) && font(tv, "What to do").pointSize > 21)
            #expect(try font(tv, "one").isFixedPitch && !isSerif(font(tv, "Old links")))
            #expect(abs(try #require(tv.textContainer).size.width - 680) < 0.5)
            #expect(tv.string == Self.report)
        }
    }

    /// Boards 37 and 38: the title's line at 96 to 142, the first paragraph at
    /// 176, lines 36 apart, and 28 more between paragraphs.
    @Test func theLinesAreWhereTheBoardHasThem() throws {
        try marks.sized(18) {
            let long = String(repeating: "words that go on for two lines ", count: 3)
            let (desk, tv) = try open("# Title\n\(long)\n\(long)\nend #report")
            defer { desk.close() }
            let frames = marks.frames(tv), title = try #require(tv.rect(forCharacterRange: NSRange(location: 2, length: 1)))
            let first = (tv.string as NSString).range(of: "words"), one = try #require(tv.rect(forCharacterRange: first))
            #expect(abs(frames[1].height - (72 + 28)) < 1, "\(frames)")
            // From the middle of the title's line to the middle of the first one.
            #expect(abs((one.midY - title.midY) - (23 + 34 + 18)) < 2.5, "\(title) \(one)")
        }
    }

    @Test(arguments: [
        ("# Title\nwords", false), ("# Title\n#report\nwords", true), ("# Title\nsee #Report/2026 for it", true), ("# Title\n#reporting\n", false),
        ("# Title\na#report\n", false), ("---\ntags: [report, client]\n---\n# Title\nwords", true), ("---\ntag: blog\n---\n# Title\nwords", true),
        ("---\ntags: notes\n---\n# Title\nwords", false), ("---\nabout: report\n---\n# Title\nwords", false), ("# Title\n#blog", true),
    ]) func onlyPagesWithATagToLearnFrom(text: String, isWriting: Bool) throws {
        let (desk, tv) = try open(text)
        defer { desk.close() }
        #expect(tv.look.isWriting == isWriting)
        #expect(tv.string == text)
        #expect(abs(try #require(tv.textContainer).size.width / ContextSettings.shared.fontSize - (isWriting ? 680 : 640) / 18) < 0.1)
    }

    @Test func theTagsAreThoseOfSettings() throws {
        let was = ContextSettings.shared.writing.learnFrom
        defer { ContextSettings.shared.writing.learnFrom = was }
        ContextSettings.shared.writing.learnFrom = ["#letter"]
        let (desk, tv) = try open("# Title\n#report\nwords")
        defer { desk.close() }
        #expect(!tv.look.isWriting)
        let key = ContextTheme.typographyKey
        ContextSettings.shared.writing.learnFrom = ["#letter", "report"]
        #expect(ContextTheme.typographyKey != key, "the open page is set again")
        tv.restyleInPlace()
        #expect(tv.look.isWriting)
        ContextSettings.shared.writing.learnFrom = []
        tv.restyleInPlace()
        #expect(!tv.look.isWriting)
    }

    /// The page doesn't change under the letters of a tag.
    @Test func aTagCountsWhenItIsWritten() throws {
        let (desk, tv) = try open("# Title\nwords\n")
        defer { desk.close() }
        desk.type("#report", into: tv)
        #expect(!tv.look.isWriting)
        desk.type("ing", into: tv)
        #expect(!tv.look.isWriting)
        desk.type(" ", into: tv)
        #expect(!tv.look.isWriting)
        desk.type("#report ", into: tv)
        #expect(tv.look.isWriting)
        #expect(try isSerif(font(tv, "words")))
        // Changed, it holds until the caret has left it.
        marks.put(tv, "#report ", after: 7)
        tv.deleteBackward(nil)
        #expect(tv.look.isWriting)
        marks.put(tv, "words", after: 1)
        #expect(!tv.look.isWriting)
        #expect(try !isSerif(font(tv, "words")))
        tv.stepThroughHistory(undo: true)
        marks.put(tv, "words", after: 1)
        #expect(tv.look.isWriting)
        // And taken away as a whole.
        tv.insertText("", replacementRange: (tv.string as NSString).range(of: "#report "))
        marks.put(tv, "words", after: 1)
        #expect(!tv.look.isWriting)
    }

    @Test func aChangeOfTheLookMovesNothing() throws {
        let text = "# Title\n" + (0..<300).map { "\($0) a line with **bold** words that goes on for some more of them\n" }.joined()
        let (desk, tv) = try open(text)
        defer { desk.close() }
        let clip = try #require(tv.enclosingScrollView?.contentView)
        marks.put(tv, "\n150 a line", after: 12)
        tv.scrollRangeToVisible(tv.selectedRange())
        desk.pump(0.2)
        func top() throws -> CGFloat { try #require(tv.top(of: tv.selectedRange().location)) - clip.bounds.minY }
        let before = try top()
        for word in [" #blog ", nil] {
            if let word { desk.type(word, into: tv) } else { tv.stepThroughHistory(undo: true) }
            desk.pump(0.1)
            #expect(tv.look.isWriting == (word != nil))
            let after = try top()
            #expect(abs(after - before) < 30, "\(before) \(after)")
        }
        #expect(tv.string == text)
    }

    @Test(arguments: [1, 2]) func aPageThatIsWorkedOnLooksLikeAFreshOne(seed: UInt64) throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15
        func random(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(1, limit)))
        }
        func looks(_ tv: ContextTextView) -> [String] {
            guard let storage = tv.textStorage else { return [] }
            var out: [String] = []
            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
                let font = attributes[.font] as? NSFont, style = attributes[.paragraphStyle] as? NSParagraphStyle
                let line = "\(font?.fontName ?? "") \(font?.pointSize ?? 0) \(style?.paragraphSpacing ?? 0) \(style?.paragraphSpacingBefore ?? 0)"
                if let last = out.last, last.hasSuffix(line) { return }
                out.append("\(range.location) \(line)")
            }
            return out
        }
        let tv = marks.page(Self.report)
        let pieces = ["#", "report", " ", "\n", "#blog ", "| a |", "words", "**", "- ", "\n\n", "|---|\n"]
        for step in 0..<150 {
            let length = (tv.string as NSString).length
            switch random(5) {
            case 0, 1: tv.insertText(pieces[random(pieces.count)], replacementRange: tv.selectedRange())
            case 2: tv.deleteBackward(nil)
            case 3: tv.stepThroughHistory(undo: true)
            default: tv.setSelectedRange(NSRange(location: random(length), length: 0))
            }
            guard !tv.pageTag.isWaiting else { continue }
            let fresh = marks.page("")
            fresh.string = tv.string
            fresh.refreshStyling()
            #expect(tv.look == fresh.look, "seed \(seed), step \(step)")
            #expect(looks(tv) == looks(fresh), "seed \(seed), step \(step)")
            guard tv.look == fresh.look, looks(tv) == looks(fresh) else { return }
        }
    }

    // MARK: - Stepping back

    private static let calm = WritingFocus.Needs(everythingClear: false, noMotion: true)

    private func box(_ tv: ContextTextView, _ words: String) throws -> NSRect { try #require(tv.rect(forCharacterRange: (tv.string as NSString).range(of: words))) }

    @Test func theOtherParagraphsStepBackWhileOneIsWritten() throws {
        let focus = WritingFocus(needs: { Self.calm })
        let (desk, tv) = try open(focus: focus)
        defer { desk.close() }
        func isDimmed(_ words: String) throws -> Bool { let box = try box(tv, words); return focus.sheets.contains { $0.contains(NSPoint(x: box.midX, y: box.midY)) } }
        marks.put(tv, "Two things", after: 3)
        desk.pump(0.05)
        #expect(focus.sheets.isEmpty, "not before a key")
        desk.type("x", into: tv)
        desk.pump(0.05)
        #expect(try isDimmed("We spent") && isDimmed("Last words") && isDimmed("#report"))
        #expect(try !isDimmed("things") && !isDimmed("What we found"), "the title stays")
        // It goes along.
        marks.put(tv, "Last words", after: 4)
        desk.pump(0.05)
        #expect(focus.isOn)
        #expect(try isDimmed("things") && !isDimmed("Last words"))
        // Not while words are selected.
        tv.setSelectedRange((tv.string as NSString).range(of: "Last words"))
        #expect(!focus.isOn && focus.sheets.isEmpty)
        desk.type("y", into: tv)
        #expect(focus.isOn)
        // Nor when the page is left.
        tv.window?.makeFirstResponder(nil)
        #expect(!focus.isOn)
    }

    /// In another note nobody has written yet.
    @Test func anotherNoteOpensClear() throws {
        let focus = WritingFocus(needs: { .init(everythingClear: false, noMotion: false) })
        let (desk, tv) = try open(focus: focus)
        defer { desk.close() }
        desk.type("x", into: tv)
        #expect(focus.isOn)
        tv.load("# Another\n#report\nwords of it\nand more")
        #expect(tv.look.isWriting && !focus.isOn && focus.sheets.isEmpty)
        #expect(!tv.subviews.contains { $0 is WritingVeil && !$0.isHidden }, "at once")
        desk.type("x", into: tv)
        #expect(focus.isOn)
    }

    @Test func theSheetsTakeNoClickAndSayNothing() throws {
        let focus = WritingFocus(needs: { Self.calm })
        let (desk, tv) = try open(focus: focus)
        defer { desk.close() }
        desk.type("x", into: tv)
        desk.pump(0.05)
        let veils = tv.subviews.compactMap { $0 as? WritingVeil }.filter { !$0.isHidden }
        #expect(!veils.isEmpty)
        for veil in veils { #expect(veil.hitTest(NSPoint(x: veil.frame.midX, y: veil.frame.midY)) == nil && !veil.isAccessibilityElement()) }
    }

    @Test func nothingStepsBackForVoiceOverOrMoreContrastOrOnOtherPages() throws {
        let clear = WritingFocus(needs: { .init(everythingClear: true, noMotion: false) })
        let (desk, tv) = try open(focus: clear)
        desk.type("x", into: tv)
        #expect(!clear.isOn)
        desk.close()
        let focus = WritingFocus(needs: { Self.calm })
        let (other, page) = try open("# Title\nwords\nmore", focus: focus)
        defer { other.close() }
        other.type("x", into: page)
        #expect(!focus.isOn)
    }

    /// VoiceOver comes on while someone writes. macOS says so to whoever
    /// watches that property.
    @Test func thePageIsClearWhenVoiceOverComesOn() async throws {
        var isOn = false
        let focus = WritingFocus(needs: { .init(everythingClear: isOn, noMotion: true) })
        let (desk, tv) = try open(focus: focus)
        defer { desk.close() }
        desk.type("x", into: tv)
        #expect(focus.isOn && !focus.sheets.isEmpty)
        isOn = true
        func tell() {
            NSWorkspace.shared.willChangeValue(for: \.isVoiceOverEnabled)
            NSWorkspace.shared.didChangeValue(for: \.isVoiceOverEnabled)
        }
        tell()
        for _ in 0..<500 where focus.isOn { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!focus.isOn && focus.sheets.isEmpty)
        desk.type("y", into: tv)
        #expect(!focus.isOn)
    }

    @Test func itGoesSoftly() async throws {
        let focus = WritingFocus(needs: { .init(everythingClear: false, noMotion: false) })
        let (desk, tv) = try open(focus: focus)
        defer { desk.close() }
        marks.put(tv, "Two things", after: 3)
        desk.type("x", into: tv)
        let veil = try #require(tv.subviews.compactMap { $0 as? WritingVeil }.first { !$0.isHidden })
        desk.pump(0.5)
        #expect(veil.alphaValue == 1)
        focus.end()
        #expect(!veil.isHidden, "not at once")
        try await Task.sleep(for: .milliseconds(700))
        #expect(veil.isHidden)
    }

    /// The board's words have the colour #7F85A8. In every theme they can be
    /// read.
    @Test func theWordsThatStepBackCanBeRead() {
        for theme in ColorTheme.allCases {
            for dark in [false, true] {
                let page = ContextTheme.resolved(.window, in: theme, dark: dark), words = ContextTheme.resolved(.text, in: theme, dark: dark), veil = WritingVeil.color(in: theme, dark: dark)
                let seen = WritingVeil.mix(page, over: words, veil.alphaComponent)
                #expect(WritingVeil.contrast(seen, page) >= 4.5, "\(theme) \(dark)")
                #expect(WritingVeil.contrast(seen, page) < WritingVeil.contrast(words, page) * 0.8, "\(theme) \(dark)")
            }
        }
        let navy = WritingVeil.mix(ContextTheme.resolved(.window, in: .navy, dark: true), over: ContextTheme.resolved(.text, in: .navy, dark: true), 0.47)
        #expect(abs(navy.redComponent * 255 - 0x7F) < 14 && abs(navy.greenComponent * 255 - 0x85) < 14 && abs(navy.blueComponent * 255 - 0xA8) < 26, "\(navy)")
    }

    /// A page with a heading, a list, code and a table (637).
    @Test(.enabled(if: boardPicturesEnabled)) func picture() throws {
        try marks.sized(18) {
            let focus = WritingFocus(needs: { Self.calm })
            let (desk, tv) = try open(focus: focus)
            defer { desk.close() }
            marks.put(tv, "more is close.", after: 14)
            desk.pump(0.2)
            desk.type(" ", into: tv)
            desk.pump(0.2)
            try boardPicture(desk.controller.window, 637)
            let box = try box(tv, "Two things")
            #expect(!focus.sheets.isEmpty && !focus.sheets.contains { $0.intersects(box) }, "\(box) \(focus.sheets)")
        }
    }

    // MARK: - With everything else

    @Test func marksTablesVimAndPropertiesWorkOnSuchAPage() throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        #expect(marks.drawn(tv, 0) == "What we found at Larkspur" && marks.drawn(tv, 3) == "Two things didn't hold up, and one more is close.")
        #expect(marks.drawn(tv, 11).filter { $0 != "|" } == "Old linksHigh")
        let before = marks.frames(tv)
        for words in ["What we", "didn't", "What to do", "Old links", "end the"] {
            marks.put(tv, words)
            #expect(marks.frames(tv) == before, "\(words)")
        }
        tv.setVim(on: true)
        defer { tv.setVim(on: false) }
        #expect(tv.vimStatus.columnRatio == CanvasTypography.writingColumnRatio)
        #expect(tv.string == Self.report)
    }

    /// The line of properties has its place between the title and the words,
    /// which start where they do on a page without it.
    @Test func thePropertiesFitUnderTheTitle() async throws {
        let was = ContextSettings.shared.fontSize
        defer { ContextSettings.shared.fontSize = was }
        ContextSettings.shared.fontSize = 18
        let desk = try TableDesk("---\nclient: Larkspur\nowner: Priya\ntags: [report]\n---\n# What we found\nWe spent two weeks inside.\n\nLast words.\n")
        defer { desk.close() }
        await desk.search.start()
        let tv = try desk.open(), part = try desk.part(tv)
        #expect(tv.look.isWriting)
        #expect(await desk.search.eventually { !part.properties.isHidden })
        await desk.settle()
        tv.layoutSubtreeIfNeeded()
        let title = try box(tv, "What we found"), words = try box(tv, "We spent")
        #expect(part.properties.frame.minY >= title.maxY && part.properties.frame.maxY <= words.minY, "\(title) \(part.properties.frame) \(words)")
        #expect(abs((words.midY - title.midY) - (23 + 34 + 18)) < 5, "\(title) \(words)")
        if boardPicturesEnabled, let window = tv.window { try boardPicture(window, 638) }
    }

    @Test func whatAnAIWouldChangeIsInThePagesType() async throws {
        let (desk, tv) = try open()
        defer { desk.close() }
        try desk.ask("t-a", [("two weeks", "ten days")])
        await desk.settleHeld()
        let chip = try #require(tv.subviews.compactMap { $0 as? HeldChip }.first)
        #expect(isSerif(chip.font) && chip.font.pointSize == tv.look.bodyFont.pointSize)
        #expect(tv.string == Self.report)
    }
}
