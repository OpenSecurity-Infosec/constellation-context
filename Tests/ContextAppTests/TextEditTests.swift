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
