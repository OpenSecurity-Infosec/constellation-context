import AppKit
@testable import ContextApp
@testable import ContextStore
import ContextDomain
import ContextVault
import Foundation
import Testing

@MainActor
@Suite(.serialized) struct GapProbeTests {
    @Test(arguments: Array(0..<30)) func probe(_ n: Int) async throws {
        let h = HeldEditsTests()
        let desk = try Desk(HeldEditsTests.sample)
        defer { desk.close() }
        let tv = try desk.overlayView()
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        try desk.ask("t-a", [("never expires", "is good for an hour"), ("ask about scope", "ask about scope or dates"), ("last line of the note", "one\ntwo\nthree")])
        await desk.settleHeld()
        let text = tv.string as NSString, words = text.range(of: "never expires")
        func x(_ index: Int) -> CGFloat { tv.window?.convertFromScreen(tv.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)).minX ?? 0 }
        let chip = try #require(h.chips(tv).first), left = tv.convert(chip.frame, to: nil).minX
        let end = NSMaxRange(words)
        let font = tv.textStorage?.attribute(.font, at: end - 1, effectiveRange: nil) as? NSFont
        func state() -> String {
            let f1 = tv.textStorage?.attribute(.font, at: end - 1, effectiveRange: nil) as? NSFont
            return "chipw=\(chip.width) chipFont=\(chip.font.pointSize) storeFont=\(f1?.pointSize ?? -1) room=\(x(end + 1) - x(end)) x0=\(x(end) - left) win=\(tv.window?.frame.width ?? 0) cont=\(tv.textContainer?.size.width ?? 0)"
        }
        let ok = abs(x(end) - left) < 1 && x(end + 1) - left > chip.width - 1
        if !ok {
            print("PROBE \(n) FAIL \(state())")
            for step in 1...20 {
                desk.pump(0.05)
                let left2 = tv.convert(chip.frame, to: nil).minX
                let ok2 = abs(x(end) - left2) < 1 && x(end + 1) - left2 > chip.width - 1
                print("PROBE \(n) +\(step * 50)ms ok=\(ok2) \(state())")
                if ok2 { break }
            }
        } else { print("PROBE \(n) ok") }
        #expect(ok)
    }
}
