import ContextAI
import Foundation
import Testing

/// Random editing in a text view this file models by itself. It knows
/// nothing of how the suggester works, only what it must never do.
@Suite(.timeLimit(.minutes(120))) @MainActor struct SuggestRandomTests {
    struct Random { // SplitMix64
        var state: UInt64
        mutating func below(_ n: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(n))
        }
    }

    @MainActor final class TextView {
        var text = NSMutableString(string: "Alpha beta gamma delta.\nSecond line is here.\n\nThird one.")
        var selection = NSRange(location: 0, length: 0), marked: NSRange?
        var undo: [(String, NSRange)] = []
        let d: Desk
        init(_ d: Desk) { self.d = d; selection.location = text.length }

        var before: String { text.substring(to: selection.location) }
        var line: String { String(text.substring(from: NSMaxRange(selection)).prefix { $0 != "\n" }) }
        var inFence: Bool {
            var open = 0 // How many backticks opened it.
            for line in before.components(separatedBy: "\n") {
                let ticks = line.prefix { $0 == "`" }.count, rest = line.dropFirst(ticks)
                if open == 0, ticks >= 3, !rest.contains("`") { open = ticks } else if open > 0, ticks >= open, rest.trimmingCharacters(in: .whitespaces).isEmpty { open = 0 }
            }
            return open > 0
        }
        func tell() { d.s.update(text: text, selection: selection, isComposing: marked != nil) }

        func replace(_ range: NSRange, _ new: String, tells: Int = 2) {
            undo.append((text as String, selection))
            text.replaceCharacters(in: range, with: new)
            selection = NSRange(location: range.location + (new as NSString).length, length: 0)
            for _ in 0..<tells { tell() } // Selection first, then text.
        }
        func type(_ s: String) { let r = marked ?? selection; marked = nil; replace(r, s) }
        func mark(_ s: String) {
            let r = marked ?? selection
            text.replaceCharacters(in: r, with: s)
            marked = NSRange(location: r.location, length: (s as NSString).length)
            selection = NSRange(location: NSMaxRange(marked ?? r), length: 0); tell(); tell()
        }
        func delete(forward: Bool) {
            guard marked == nil else { return }
            var r = selection
            if r.length == 0 {
                if forward { guard r.location < text.length else { return }; r = text.rangeOfComposedCharacterSequence(at: r.location) }
                else { guard r.location > 0 else { return }; r = text.rangeOfComposedCharacterSequence(at: r.location - 1) }
            }
            replace(r, "")
        }
        func undoLast() {
            guard marked == nil, let (old, sel) = undo.popLast() else { return }
            text.setString(old); selection = sel; tell() // Undo reports only the selection.
        }
        func select(_ at: Int, _ length: Int) {
            guard marked == nil else { return }
            let start = at < text.length ? text.rangeOfComposedCharacterSequence(at: at).location : at
            var end = min(text.length, start + length)
            if end < text.length, end > start { end = text.rangeOfComposedCharacterSequence(at: end).location }
            selection = NSRange(location: start, length: max(0, end - start)); tell()
        }
        func outside(_ new: String) {
            guard marked == nil else { return }
            text.setString(new); selection = NSRange(location: min(selection.location, text.length), length: 0); tell()
        }
        func switchNote(closes: Bool) {
            if closes { d.s.close() }
            marked = nil; undo = []; text = NSMutableString(string: "Fresh note words.\nMore of it here."); selection = NSRange(location: text.length, length: 0); tell()
        }
    }

    @Test func neverAnythingWrong() async {
        let perSequence = 60, sequences = 1100
        var events = 0, shown = 0, asked = 0, taken = 0, failures = 0
        for n in 0..<sequences where failures < 5 {
            let seed = UInt64(0x2A_0000 + n); var r = Random(state: seed)
            if n % 100 == 0 { print("suggest-random seeds from \(seed)") }
            let d = Desk(models: 2, delay: 150), v = TextView(d)
            let replies = ["and all llamas sleep", "Then we left.", "so it goes on and on", "wörter 🎉 später"]
            var asks: [(before: String, line: String, reply: String)] = []
            var alone: [(String, String)] = [] // Asked by itself in this note.
            var pressed: (String, String)? // Where the key was pressed and is still owed a request.
            var step = 0, act = ""
            func fail(_ what: String) { failures += 1; Issue.record("seed \(seed) step \(step) \(act): \(what)") }
            for (m, model) in d.models.enumerated() {
                model.endsLateBy = [0, 80, 600][n % 3]
                model.reply = { replies[($0 + m) % replies.count] }
                model.onCall = { [weak d, weak v] in
                    guard let d, let v, let call = d.models[m].calls.last else { return }
                    if !d.mayRead.on { fail("asked about a private note") }
                    if v.marked != nil || v.selection.length > 0 { fail("asked while composing or selecting") }
                    let byHand = pressed.map { $0 == (v.before, v.line) } == true
                    if m == 0 {
                        pressed = nil
                        if call.page != v.before { fail("sent another page than the one before the cursor") }
                        if !byHand {
                            if !v.line.isEmpty { fail("asked by itself in the middle of a line") }
                            if v.inFence { fail("asked by itself in code: \(v.before.debugDescription)") }
                            if alone.contains(where: { $0 == (v.before, v.line) }) { fail("asked the same twice") }
                            alone.append((v.before, v.line))
                        }
                    }
                    asks.append((call.page, m == 0 ? v.line : asks.last?.line ?? "", call.reply))
                }
            }
            v.tell()
            while step < perSequence {
                step += 1; events += 1
                switch r.below(20) {
                case 0, 1, 2: act = "type offer"; if let c = d.shown?.first { v.type(String(c)) }
                case 3: act = "type"; v.type([" ", "a", "l", "x", "🎉", "é"][r.below(6)])
                case 4: act = "sentence"; v.type(" We went out.")
                case 5: act = "return"; v.type("\n")
                case 6: act = "fence"; v.type(["`", "\n```\n"][r.below(2)])
                case 7: act = "delete"; v.delete(forward: false)
                case 8: act = "delete forward"; v.delete(forward: true)
                case 9: act = "undo"; v.undoLast()
                case 10: act = "move"; v.select(r.below(v.text.length + 1), 0)
                case 11: act = "to end"; v.select(v.text.length, 0)
                case 12: act = "select"; v.select(r.below(v.text.length + 1), r.below(9))
                case 13: act = "mark"; v.mark([d.shown.map { String($0.prefix(1)) } ?? "´", "ni", "に"][r.below(3)])
                case 14: act = "commit"; if v.marked != nil { v.type("é ok.") }
                case 15:
                    act = "outside"
                    let old = v.text as String
                    v.outside([old + "\nAppended.", "New first.\n" + old, old.replacingOccurrences(of: "\n", with: " ")][r.below(3)])
                case 16: act = "privacy"; d.mayRead.on.toggle(); if r.below(3) > 0 || !d.mayRead.on { d.s.privacyMayHaveChanged() }
                case 17: act = "switch"; if r.below(3) == 0 { let closes = r.below(2) == 0; if closes { alone = [] }; v.switchNote(closes: closes) }
                case 18:
                    act = "take"
                    if let t = r.below(2) == 0 ? d.s.takeAll() : d.s.takeWord() { taken += 1; v.replace(v.selection, t) }
                default:
                    act = "command"
                    switch r.below(4) {
                    case 0: if d.mayRead.on, v.marked == nil, v.selection.length == 0 { pressed = (v.before, v.line) }; d.s.askByHand()
                    case 1: d.s.nextModel()
                    case 2: d.s.previousModel()
                    default: d.s.clear(); if d.shown != nil { fail("shown after Esc") }
                    }
                }
                if let place = pressed, place != (v.before, v.line) { pressed = nil }
                for wait in [0, [0, 0, 100, 400, 900][r.below(5)]] {
                    if wait > 0 { await d.pass(wait) }
                    guard let offer = d.shown else { continue }
                    shown += 1
                    if !d.mayRead.on { fail("shown in a private note") }
                    if v.marked != nil { fail("shown while composing") }
                    if v.selection.length > 0 { fail("shown with a selection") }
                    let fits = asks.contains { ask in
                        v.line == ask.line && v.before.hasPrefix(ask.before)
                            && ["", " "].contains { gap in ["", " "].contains { ask.before + gap + ask.reply + $0 == v.before + offer } }
                    }
                    if !fits { fail("shown \(offer.debugDescription) after \(v.before.suffix(30).debugDescription)") }
                }
            }
            if d.models.contains(where: { $0.mostOpen > 1 }) { fail("two requests to one model at once") }
            // Whatever happened, it isn't stuck.
            act = "at the end"; d.mayRead.on = true; alone = []; v.switchNote(closes: true)
            v.type("\nWe are all done here."); let count = d.model.calls.count
            await d.pass(1000)
            if d.model.calls.count != count + 1 || d.shown == nil { fail("stuck") }
            asked += asks.count
        }
        print("suggest-random: \(events) events, asked \(asked), looked at \(shown) shown, taken \(taken)")
        #expect(shown > 1000 && asked > 1000 && taken > 100)
    }
}
