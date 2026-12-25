import AppKit
@testable import ContextApp
import ContextDomain
import ContextStore
import Foundation
import Testing

/// A text view of the app in an off-screen window, driven with key events.
@MainActor
struct VimPage {
    let tv = ContextTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    let window: NSWindow
    let board = NSPasteboard(name: NSPasteboard.Name("context-vim-\(UUID().uuidString)"))

    init(_ text: String = "", vim: Bool = true) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        tv.font = ContextTheme.bodyFont
        tv.isRichText = false
        tv.textContainerInset = ZenMetrics.textInset
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        scroll.documentView = tv
        window.contentView = scroll
        window.orderBack(nil)
        window.makeFirstResponder(tv)
        tv.setVim(on: vim)
        tv.vim?.pasteboard = board
        tv.load(text)
    }

    func close() {
        window.orderOut(nil)
        board.releaseGlobally()
    }

    static func event(_ key: VimKeyEvent, in window: NSWindow?) -> NSEvent? {
        let codes: [VimKeyEvent.Key: (String, UInt16)] = [
            .escape: ("\u{1B}", 53), .enter: ("\r", 36), .tab: ("\t", 48), .backspace: ("\u{7F}", 51), .deleteForward: ("\u{F728}", 117),
            .leftArrow: ("\u{F702}", 123), .rightArrow: ("\u{F703}", 124), .upArrow: ("\u{F700}", 126), .downArrow: ("\u{F701}", 125),
            .home: ("\u{F729}", 115), .end: ("\u{F72B}", 119), .pageUp: ("\u{F72C}", 116), .pageDown: ("\u{F72D}", 121),
        ]
        var plain = "", code: UInt16 = 0
        if case .character(let character) = key.key { plain = String(character) } else if let known = codes[key.key] { (plain, code) = known }
        var flags: NSEvent.ModifierFlags = [], characters = plain
        if key.command { flags.insert(.command) }
        if key.option { flags.insert(.option) }
        if key.control {
            flags.insert(.control)
            characters = plain.unicodeScalars.first.flatMap { UnicodeScalar($0.value & 0x1F) }.map { String($0) } ?? plain
        }
        return NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code)
    }

    func press(_ key: VimKeyEvent) {
        if let event = Self.event(key, in: window) { tv.keyDown(with: event) }
    }

    func press(_ keys: String) { VimEditor.keys(keys).forEach(press) }

    var mode: VimMode? { tv.vim?.engine.mode }

    /// The text with `|` where the cursor is.
    var marked: String {
        let copy = NSMutableString(string: tv.string)
        copy.insert("|", at: tv.vim?.engine.mode.isVisual == true ? tv.vim?.engine.cursor ?? 0 : tv.selectedRange().location)
        return copy as String
    }
}

extension VimKeyEvent.Key: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine("\(self)") }
}

@MainActor
@Suite(.serialized) struct EditorVimTests {
    /// The page does what the engine and the plain text view of its own tests
    /// do together, after every key.
    func compare(_ marked: String, _ keys: String, on page: VimPage) -> String? {
        let parts = marked.components(separatedBy: "|"), start = (parts[0] as NSString).length
        page.tv.setVim(on: false)
        page.tv.setVim(on: true)
        page.tv.vim?.pasteboard = page.board
        page.tv.load(parts.joined())
        var editor = VimEditor(text: parts.joined(), cursor: (parts.joined() as NSString).length, mode: .insert)
        page.press("<Esc>")
        editor.press("<Esc>")
        page.tv.setSelectedRange(NSRange(location: start, length: 0))
        editor.click(start)
        var pressed = ""
        for key in [nil] + VimEditor.keys(keys).map(Optional.some) {
            if let key {
                pressed += key.macroTextForTests
                editor.visible = page.tv.shownRange
                page.press(key)
                editor.press(key)
            }
            let engine = page.tv.vim?.engine
            func problem(_ what: String, _ mine: Any, _ wanted: Any) -> String {
                "\(marked.debugDescription) \(keys) at \(pressed.debugDescription): \(what) \(mine), engine alone \(wanted)"
            }
            if !(page.tv.string as NSString).isEqual(to: editor.text as String) { return problem("text", page.tv.string.debugDescription, (editor.text as String).debugDescription) }
            if page.tv.selectedRange() != editor.selection { return problem("selection", page.tv.selectedRange(), editor.selection) }
            if engine?.mode != editor.engine.mode { return problem("mode", engine?.mode as Any, editor.engine.mode) }
            if engine?.pendingKeys != editor.engine.pendingKeys { return problem("pending", engine?.pendingKeys as Any, editor.engine.pendingKeys) }
            if engine?.register("\"") != editor.engine.register("\"") { return problem("register", engine?.register("\"") as Any, editor.engine.register("\"") as Any) }
            if page.tv.stepCount != editor.undoCount { return problem("steps", page.tv.stepCount, editor.undoCount) }
        }
        return editor.problem.map { "\(marked) \(keys): \($0)" }
    }

    @Test func thePageDoesWhatTheEngineDoes() async {
        let page = VimPage()
        defer { page.close() }
        var problems: [String] = [], count = 0
        for line in vimGeneratedCases.split(separator: "\n") where !line.hasPrefix("##") {
            let fields = line.replacingOccurrences(of: "⏎", with: "\n").replacingOccurrences(of: "⇥", with: "\u{1}")
                .components(separatedBy: "\t").map { $0.replacingOccurrences(of: "\u{1}", with: "\t") }
            guard fields.count > 1 else { continue }
            count += 1
            if count.isMultiple(of: 20) { await Task.yield() } // other tests need the main thread too
            autoreleasepool {
                if let problem = compare(fields[0], fields[1].replacingOccurrences(of: "¦", with: ""), on: page) { problems.append(problem) }
            }
        }
        #expect(count > 900)
        #expect(problems.isEmpty, "\(problems.count) of \(count):\n\(problems.prefix(12).joined(separator: "\n"))")
    }
}

extension VimKeyEvent {
    var macroTextForTests: String { if case .character(let character) = key { return (control ? "^" : "") + String(character) }; return "<\(key)>" }
}
