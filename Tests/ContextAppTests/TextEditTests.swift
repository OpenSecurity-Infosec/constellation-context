@testable import ContextApp
import Foundation
import Testing

struct TextEditTests {
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    static func text(_ dice: inout Dice) -> String {
        let bits = ["alpha", "bravo", "é", "e\u{301}", "😀", "😁", " ", " ", "\n", "\n", ".", "a"]
        return (0..<Int.random(in: 0...14, using: &dice)).map { _ in bits.randomElement(using: &dice)! }.joined()
    }

    static func changed(_ text: String, _ dice: inout Dice) -> String {
        var pieces = text.map(String.init)
        for _ in 0..<Int.random(in: 1...3, using: &dice) {
            let at = Int.random(in: 0...pieces.count, using: &dice)
            let end = min(pieces.count, at + Int.random(in: 0...3, using: &dice))
            pieces.replaceSubrange(at..<end, with: [Self.text(&dice)])
        }
        return pieces.joined()
    }

    @Test func differencesGiveTheNewTextAndBack() {
        var dice = Dice(state: 7)
        for _ in 0..<1500 {
            let old = Self.text(&dice), new = Bool.random(using: &dice) ? Self.changed(old, &dice) : Self.text(&dice)
            for whole in [true, false] {
                let edit = TextEdit.between(old, new, wholeWords: whole)
                #expect(TextEdit.same(edit.applied(to: old), new))
                #expect(TextEdit.same(edit.inverse.applied(to: new), old))
            }
        }
    }

    @Test func oneEditAfterAnotherIsOneEdit() {
        var dice = Dice(state: 5)
        for _ in 0..<3000 {
            let a = Self.text(&dice), b = Self.changed(a, &dice), c = Bool.random(using: &dice) ? a : Self.changed(b, &dice)
            let both = TextEdit.between(a, b, wholeWords: false).followed(by: .between(b, c, wholeWords: Bool.random(using: &dice)))
            #expect(TextEdit.same(both.applied(to: a), c) && TextEdit.same(both.inverse.applied(to: c), a), "\(a.debugDescription) \(b.debugDescription)")
            for (one, next) in zip(both.changes, both.changes.dropFirst()) { #expect(one.end < next.at) }
            let whole = both.whole(in: c as NSString)
            if let whole { #expect(TextEdit.same((a as NSString).replacingCharacters(in: whole.range, with: whole.replacement), c)) }
        }
    }

    /// Only the lines an edit touched are styled again, with the same result.
    @MainActor @Test func stylingTheLinesOfAnEditIsEnough() {
        var dice = Dice(state: 3)
        let bits = ["# Head", "**bold**", "_it_", "`code`", "```", "```\n", "~~~\n", "- [ ] x", "> q", "[[n]]", "www.example.com", "\n", "\n", "\n", " ", "word", "\"", "`", "1. "]
        let tv = ContextTextView()
        tv.load("")
        for _ in 0..<1500 {
            var text = tv.string as NSString
            if text.length > 400 { tv.load("Title\n```\ncode\n```\nrest\n"); text = tv.string as NSString }
            let at = Int.random(in: 0...text.length, using: &dice)
            let count = Bool.random(using: &dice) ? 0 : min(text.length - at, Int.random(in: 0...12, using: &dice))
            tv.setSelectedRange(NSRange(location: at, length: count))
            switch Int.random(in: 0..<5, using: &dice) {
            case 0: tv.deleteBackward(nil)
            case 1: tv.undoManager?.undo()
            default: tv.insertText(bits.randomElement(using: &dice)!, replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            let mine = NSAttributedString(attributedString: tv.textStorage!)
            tv.refreshStyling()
            // Said by place, because two whole texts are hard to compare by eye.
            let wrong = (0..<mine.length).filter { !(mine.attributes(at: $0, effectiveRange: nil) as NSDictionary).isEqual(to: tv.textStorage!.attributes(at: $0, effectiveRange: nil)) }
            #expect(wrong.isEmpty, "\(tv.string.debugDescription) at \(at)")
        }
    }

    @Test func twoEditsFitTogetherEitherWayRound() {
        var dice = Dice(state: 11)
        for _ in 0..<3000 {
            let base = Self.text(&dice)
            let weak = TextEdit.between(base, Self.changed(base, &dice), wholeWords: true)
            let strong = TextEdit.between(base, Self.changed(base, &dice), wholeWords: Bool.random(using: &dice))
            let fitted = TextEdit.fit(weak: weak, strong: strong)
            let one = fitted.weak.applied(to: strong.applied(to: base))
            let other = fitted.strong.applied(to: weak.applied(to: base))
            #expect(TextEdit.same(one, other), "\(base.debugDescription)")
        }
    }

    @Test func stepsStillLeadBackAfterOutsideChanges() {
        var dice = Dice(state: 23)
        for _ in 0..<400 {
            var texts = [Self.text(&dice)]
            var steps: [EditStep] = []
            for _ in 0..<4 {
                let next = Self.changed(texts[texts.count - 1], &dice)
                steps.append(EditStep(edit: .between(texts[texts.count - 1], next, wholeWords: false), before: NSRange(), after: NSRange()))
                texts.append(next)
            }
            // Two steps back, so there are two ahead as well.
            let undone = [steps.removeLast(), steps.removeLast()]
            let now = texts[2]
            let outside = TextEdit.between(now, now + " ZULU", wholeWords: true)
            let moved = EditStep.moved(steps, undone, over: outside)
            var page = outside.applied(to: now)
            for step in moved.0.reversed() { page = step.edit.inverse.applied(to: page); #expect(page.contains("ZULU")) }
            for step in moved.0 { page = step.edit.applied(to: page) }
            #expect(TextEdit.same(page, outside.applied(to: now)))
            for step in moved.1.reversed() { page = step.edit.applied(to: page); #expect(page.contains("ZULU")) }
        }
    }

    @Test func thePersonsWordsWinAndTheOthersAreReported() {
        let apart = OpenNotes.merge(base: "one two three", mine: "one two threes", theirs: "ONE two three")
        #expect(apart.text == "ONE two threes")
        #expect(!apart.clash)
        let same = OpenNotes.merge(base: "one two three", mine: "one twxo three", theirs: "one TWO three")
        #expect(same.text == "one twxo three")
        #expect(same.clash)
    }
}
