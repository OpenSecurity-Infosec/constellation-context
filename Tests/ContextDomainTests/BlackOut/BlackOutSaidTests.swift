@testable import ContextDomain
import Foundation
import Testing

/// A password in plain words is hidden too, where it's clear which word it is.
@Suite struct BlackOutSaidTests {
    typealias Examples = BlackOutExamples

    @Test(arguments: BlackOutSaidExamples.covered) func whatIsSaidIsHiddenAndNothingElse(_ example: String) {
        let covered = BlackOut.cover(Examples.plain(example))
        #expect(covered.text == Examples.expected(example, mark: BlackOut.mark))
        // An answer is looked at twice, and the second look adds nothing.
        #expect(BlackOut.cover(covered.text).text == covered.text)
    }

    @Test(arguments: BlackOutSaidExamples.kept) func whatIsNotClearStays(_ text: String) {
        #expect(BlackOut.cover(text).text == text)
    }

    @Test func theSameSecretWithACapitalCountsOnce() {
        let covered = BlackOut.cover("The wifi password is sunflower.\nSunflower, got it.")
        #expect(covered.spots.count == 2 && covered.count == 1)
    }

    /// A word a page is full of is no password, whatever one sentence says.
    @Test func aWordOfTheWholePageIsHiddenBesideItsNameOnly() {
        let page = "The password is harbour.\n" + String(repeating: "The harbour is open.\n", count: 12)
        #expect(BlackOut.cover(page).text == page.replacingOccurrences(of: "password is harbour", with: "password is [blacked out]"))
        #expect(!BlackOut.cover("The password is harbour.\n" + String(repeating: "The harbour is open.\n", count: 3)).text.contains("harbour"))
    }

    @Test func textsThatGoTogetherShareWhatTheyName() {
        let together = BlackOut.cover(["Try sunflower first.", "The wifi password is sunflower.", "No flower here."]).map(\.text)
        #expect(together == ["Try [blacked out] first.", "The wifi password is [blacked out].", "No flower here."])
        #expect(BlackOut.cover("Try sunflower first.").text == "Try sunflower first.")
        #expect(BlackOut.cover([String]()).isEmpty)
    }

    /// Texts that are read one by one, and go together later.
    @Test func whatWasNamedBeforeIsHiddenLater() {
        let names = BlackOutNames()
        let (first, second) = BlackOutNames.$current.withValue(names) { (BlackOut.cover("The wifi password is sunflower.").text, BlackOut.cover("Try Sunflower first.").text) }
        #expect(first == "The wifi password is [blacked out]." && second == "Try Sunflower first." && names.values == ["sunflower"])
        #expect(BlackOut.hide(names.values, in: second).text == "Try [blacked out] first." && BlackOut.hide([], in: second).text == second)
        #expect(BlackOut.cover([second, "No flower."], hiding: names.values).map(\.text) == ["Try [blacked out] first.", "No flower."])
        // Nobody listens any more.
        _ = BlackOut.cover("The wifi password is foxglove.")
        #expect(names.values == ["sunflower"])
        // Kept for later, and not printed.
        let kept = ["x": UnsentWords(names.values)]
        var dumped = ""
        dump(kept, to: &dumped)
        #expect(kept["x"]?.words == ["sunflower"] && !"\(kept) \(String(reflecting: kept)) \(dumped)".contains("sunflower"))
    }

    /// Fill In asks about one word at a time, and there any would be one.
    @Test func shapesAloneSayNothingOfPlainWords() {
        #expect(BlackOut.coverShapes("the password is sunflower").spots.isEmpty)
        #expect(BlackOut.coverShapes("the password is Tr0ub4dor&3x").count == 1)
    }

    /// A page of any kind comes back whole but for the spots.
    @Test func whatIsAroundASpotIsNotTouched() {
        for example in BlackOutSaidExamples.covered {
            let text = Examples.plain(example), bytes = Array(text.utf8), covered = BlackOut.cover(text)
            var back: [UInt8] = [], at = 0
            for (spot, from) in zip(covered.spots, [0] + covered.spots.map(\.covered.upperBound)) {
                back += Array(covered.text.utf8)[from..<spot.covered.lowerBound] + bytes[spot.source]
                at = spot.covered.upperBound
            }
            back += Array(covered.text.utf8)[at...]
            #expect(back == bytes, "\(example)")
        }
    }

    /// Counted in steps, not in seconds: what is read of a text that names a
    /// password in every line stays in step with its length.
    @Test func oneLongLineIsReadInPieces() {
        let line = String(repeating: "pin ", count: 40_000), hits = SecretSaid.hits(in: Array(line.utf8)).hits
        #expect(hits.count > 100 && hits.count <= line.utf8.count / 240 + 1)
        let said = SecretSaid(in: Array(line.utf8))
        #expect(hits.prefix(3).allSatisfy { said.turn($0.line, around: $0.at).range.count <= 3 * 240 })
    }
}
