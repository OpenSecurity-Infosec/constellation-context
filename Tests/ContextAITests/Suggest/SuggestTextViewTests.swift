import AppKit
import ContextAI
import Foundation
import Testing

/// Random editing in a real text view in an off-screen window, wired as
/// the app will wire it. What must be on screen is worked out here from
/// the view and the requests alone.
@Suite(.timeLimit(.minutes(120))) @MainActor struct SuggestTextViewTests {
    @MainActor final class Editor: NSObject, NSTextViewDelegate {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let history: UndoManager
        let d: Desk
        /// Set to see how often the text changes and nobody says so.
        var heard = 0

        init(_ d: Desk) {
            self.d = d; history = UndoManager(); super.init()
            view.isRichText = false; view.allowsUndo = true; view.delegate = self
            // Each act is an event of its own, as each key is in the app. By
            // itself this happens per turn of the run loop, which tests skip.
            history.groupsByEvent = false
            // Undo and redo may change the text and report nothing else.
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(tell), name: name, object: history)
            }
        }
        func undoManager(for view: NSTextView) -> UndoManager? { history }
        func textViewDidChangeSelection(_ n: Notification) { heard += 1; tell() }
        func textDidChange(_ n: Notification) { heard += 1; tell() }
        @objc func tell() {
            guard let storage = view.textStorage else { return }
            d.s.update(text: storage.mutableString, selection: view.selectedRange(), isComposing: view.hasMarkedText())
        }
        var before: String { (view.string as NSString).substring(to: view.selectedRange().location) }
        var line: String { String((view.string as NSString).substring(from: NSMaxRange(view.selectedRange())).prefix { !$0.isNewline }) }
        func insert(_ s: String) { view.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    @Test func neverAnythingWrong() async {
        let sequences = 40, steps = 40 // 150 for a thorough run.
        var shown = 0, wrong: [String] = [], silent: [String: Int] = [:], acts: [String: Int] = [:]
        let board = NSPasteboard(name: NSPasteboard.Name("suggest-test-" + UUID().uuidString))
        defer { board.releaseGlobally() }
        for n in 0..<sequences {
            let seed = UInt64(0x3B_0000 + n); var r = SuggestRandomTests.Random(state: seed)
            if n % 50 == 0 { print("suggest-textview seeds from \(seed)") }
            let d = Desk(models: 2, delay: 150), e = Editor(d)
            let window = NSWindow(contentRect: e.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = e.view
            let replies = ["and all llamas sleep", "zebra quietly folded maps", ", and nobody moved", "🎉 later we sang"]
            var asks: [(before: String, line: String, reply: String)] = []
            for (m, model) in d.models.enumerated() {
                model.reply = { replies[($0 + m) % replies.count] }
                model.onCall = { [weak d, weak e] in
                    guard let d, let e, let call = d.models[m].calls.last else { return }
                    // The others get the first one's request.
                    let line = m == 0 ? e.line : asks.last { $0.before == call.page }?.line ?? "?"
                    if m == 0, call.page != e.before { wrong.append("seed \(seed): sent another page") }
                    asks.append((call.page, line, call.reply))
                }
            }
            e.view.string = "Alpha beta gamma delta.\nSecond line is here.\n\nThird one ended."
            e.view.setSelectedRange(NSRange(location: (e.view.string as NSString).length, length: 0)); e.tell()
            for step in 0..<steps {
                let old = e.view.string, end = (old as NSString).length; e.heard = 0
                var act = ""
                let pick = r.below(19)
                if pick != 8, pick != 9, pick != 10 { e.history.beginUndoGrouping() }
                var undoesTaking = false
                switch pick {
                case 0, 1, 2: act = "type offer"; if let c = d.shown?.first { e.insert(String(c)) }
                case 3: act = "type"; e.insert([" ", "a", "z", "🎉", "é"][r.below(5)])
                case 4: act = "sentence"; e.insert(" We went out.")
                case 5: act = "return"; e.view.insertNewline(nil)
                case 6: act = "delete"; e.view.deleteBackward(nil)
                case 7: act = "delete forward"; e.view.deleteForward(nil)
                case 8, 9: act = "undo"; if !e.view.hasMarkedText() { e.history.undo() }
                case 10: act = "redo"; if !e.view.hasMarkedText() { e.history.redo() }
                case 11: act = "to end"; e.view.setSelectedRange(NSRange(location: end, length: 0))
                case 12: act = "select"; let at = r.below(end + 1); e.view.setSelectedRange(NSRange(location: at, length: min(end - at, r.below(3) * 4)))
                case 13: act = "line moves"; e.view.moveToEndOfLine(nil); if r.below(2) == 0 { e.view.moveWordLeft(nil) }
                case 14: act = "mark"; e.view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                case 15: act = "commit"; if e.view.hasMarkedText() { e.insert("日本。") }
                case 16: act = "paste"; board.clearContents(); board.setString(" Pasted words here.", forType: .string); _ = e.view.readSelection(from: board, type: .string)
                case 17:
                    act = "take"
                    if let t = r.below(2) == 0 ? d.s.takeAll() : d.s.takeWord() {
                        e.view.breakUndoCoalescing(); e.insert(t); e.view.breakUndoCoalescing()
                        undoesTaking = r.below(3) == 0
                    }
                default: act = "command"; [{ d.s.askByHand() }, { d.s.nextModel() }, { d.s.previousModel() }, { d.s.clear() }][r.below(4)]()
                }
                if e.history.groupingLevel > 0 { e.history.endUndoGrouping() }
                if undoesTaking {
                    e.history.undo()
                    if e.view.string != old { wrong.append("seed \(seed) step \(step): one undo didn't take back the suggestion") }
                }
                acts[act, default: 0] += 1
                if e.view.string != old, e.heard == 0 { silent[act, default: 0] += 1 }
                for wait in [0, [0, 300, 900][r.below(3)]] {
                    if wait > 0 { await d.pass(wait) }
                    guard let offer = d.shown else { continue }
                    shown += 1
                    let before = e.before, line = e.line
                    let fits = asks.contains { ask in
                        line == ask.line && before.hasPrefix(ask.before)
                            && ["", " "].contains { gap in ["", " "].contains { ask.before + gap + ask.reply + $0 == before + offer } }
                            // Asked by hand after "a", the reply "and all" goes on with "nd all".
                            || line == ask.line && ["a", "z"].contains { ask.before.hasSuffix($0) && ask.reply.hasPrefix($0) }
                            && ["", " "].contains { ask.before + ask.reply.dropFirst() + $0 == before + offer }
                    }
                    if !fits || e.view.hasMarkedText() || e.view.selectedRange().length > 0 {
                        wrong.append("seed \(seed) step \(step) \(act): \(before.suffix(30).debugDescription) + \(offer.debugDescription) + \(line.debugDescription)")
                    }
                }
            }
            window.close()
        }
        print("suggest-textview: \(sequences * steps) events \(acts.sorted { $0.key < $1.key }), looked at \(shown) shown, changed with no text or selection event: \(silent), wrong \(wrong.count)")
        #expect(wrong.isEmpty, "\(wrong.prefix(8).joined(separator: "\n"))")
        #expect(shown > 100)
    }
}
