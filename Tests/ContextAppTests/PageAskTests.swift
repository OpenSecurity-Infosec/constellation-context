import AppKit
import ContextAI
@testable import ContextApp
import ContextAutomation
@testable import ContextDocuments
import ContextDomain
@testable import ContextStore
@testable import ContextVault
import Foundation
import InkCore
import SwiftUI
import Testing

/// A made-up statement of work, nine pages, and what is on its third.
enum SamplePDF {
    static let access = "Larkspur will provide one jump box in the DMZ and two standard user accounts by January 8. Tom Ramsey is the contact for access."
    static let fees = "The fixed fee and the payment schedule are set out in the table below and are due within 30 days of each invoice."
    static let retest = "One retest of high findings is included within 60 days of the final report."

    /// `extra` goes at the foot of page 4.
    @MainActor static func statement(extra: String = "") throws -> Data {
        let bytes = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 560, height: 760)
        let consumer = try #require(CGDataConsumer(data: bytes as CFMutableData))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &page, nil))
        let ink = NSColor(srgbRed: 0.137, green: 0.141, blue: 0.173, alpha: 1), soft = NSColor(srgbRed: 0.369, green: 0.376, blue: 0.424, alpha: 1)
        func write(_ text: String, _ font: NSFont, top: CGFloat, height: CGFloat, _ color: NSColor = ink) {
            let style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight) = (height, height)
            // In the middle of its line, as a browser puts it.
            let up = (height - (font.ascender - font.descender)) / 2
            NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style, .foregroundColor: color, .baselineOffset: up])
                .draw(with: CGRect(x: 52, y: 760 - top - 300, width: 456, height: 300), options: .usesLineFragmentOrigin)
        }
        let title = NSFont.systemFont(ofSize: 26).fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 26) } ?? .systemFont(ofSize: 26)
        let head = NSFont.systemFont(ofSize: 18, weight: .semibold), body = NSFont.systemFont(ofSize: 16), small = NSFont.systemFont(ofSize: 13)
        for number in 1...9 {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSColor(srgbRed: 0xF4 / 255, green: 0xF3 / 255, blue: 0xEF / 255, alpha: 1).setFill()
            page.fill()
            write(number == 3 ? "Statement of work" : "Part \(number)", title, top: 36, height: 34)
            write("Larkspur  ·  External and web application test", small, top: 74, height: 20, soft)
            if number == 3 {
                write("3. Access", head, top: 120, height: 27)
                write(access, body, top: 154, height: 26)
                write("4. Hours", head, top: 254, height: 27)
                write("Testing takes place between 8 PM and 6 AM Pacific. Payroll systems are out of scope.", body, top: 288, height: 26)
                write("5. Fees", head, top: 364, height: 27)
                write(fees, body, top: 398, height: 26)
                write("6. Retest", head, top: 512, height: 27)
                write(retest, body, top: 546, height: 26)
            } else {
                for part in 0..<4 {
                    write("\(number).\(part + 1) Terms", head, top: 120 + CGFloat(part) * 130, height: 27)
                    write("These are the terms of part \(number), section \(part + 1), written out so that the page has its words.", body, top: 154 + CGFloat(part) * 130, height: 26)
                }
                if number == 4, !extra.isEmpty { write(extra, body, top: 660, height: 26) }
            }
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }
}

/// Asking with a page of a PDF and with a circled part of one, in the real
/// Library on a temp vault. A fake model keeps what is sent to it.
@MainActor
@Suite(.serialized) struct PageAskTests {
    static let path = "Work/Statement of work.pdf"
    static let secret = "hunter2Qz9"

    private func desk(extra: String = "") throws -> FileDesk {
        let data = try SamplePDF.statement(extra: extra)
        return try FileDesk { root in try SampleFiles.write(data, Self.path, in: root) }
    }

    private func environment(_ desk: FileDesk, _ tap: AskTap) -> AskEnvironment { AskCircleTests().environment(desk, tap) }

    /// The PDF, its panel, and the page.
    private func open(_ desk: FileDesk, _ tap: AskTap, page: Int = 3) async throws -> AIReadingModel {
        let ai = desk.model.ai
        (ai.pdf.limits.seconds, ai.pdf.limits.readerSeconds) = (7_200, 7_200)
        ai.pdf.environment = { environment(desk, tap) }
        try await desk.open(Self.path)
        if !ai.isOpen { desk.model.toggleAIReading() }
        try await desk.until("the panel") { ai.showsPages && ai.pdf.place.count == 9 }
        ai.pdf.place.wanted = page
        try await desk.until("page \(page)") { ai.pdf.place.number == page }
        return ai
    }

    private func passage(_ ai: AIReadingModel, _ words: String) throws -> Passage {
        try #require(ai.reading?.pages.all.first { $0.text.contains(words) }, "\(words)")
    }

    private func ids(_ ai: AIReadingModel, _ words: String...) -> [String] {
        ai.reading?.pages.all.filter { passage in words.contains { passage.text.contains($0) } }.map(\.id) ?? []
    }

    private func leaveOutFees(_ ai: AIReadingModel) async throws {
        let fees = ids(ai, "5. Fees", "fixed fee")
        try #require(!fees.isEmpty)
        for id in fees { ai.toggle(id) }
        await ai.settle()
        #expect(ai.leftOut == Set(fees) && ai.notice == nil)
        // On the page it is one box, as wide as the text, that covers nothing else.
        let here = ai.reading?.pages.byPage[3] ?? [], size = CGSize(width: 560, height: 760)
        let boxes = DocumentPaneLayout.leftOutBoxes(here, leftOut: ai.leftOut, page: 3, size: size)
        let box = try #require(boxes.first)
        #expect(boxes.count == 1 && box.minX < 56 && box.maxX > 480, "\(boxes)")
        for passage in here where !ai.leftOut.contains(passage.id) {
            #expect(DocumentPaneLayout.outline(of: passage, page: 3, size: size)?.intersects(box) == false)
        }
    }

    @discardableResult
    private func ask(_ question: String, _ ai: AIReadingModel, _ desk: FileDesk) async throws -> AskBarModel.Stage {
        let model = try #require(ai.pdf.talk).model
        model.words = question
        model.field.string = question
        ai.pdf.send()
        #expect(model.isWorking)
        try await desk.until("an answer") { !model.isWorking }
        return model.stage
    }

    /// What the model got, taken apart from the request itself.
    private struct Sent {
        let text: String
        let system: String
        let picture: Data?

        init(_ body: String) throws {
            let json = try JSONSerialization.jsonObject(with: Data(body.utf8))
            let request = try #require(json as? [String: Any])
            let messages = try #require(request["messages"] as? [[String: Any]])
            let content = try #require(messages.last?["content"])
            let parts = content as? [[String: Any]] ?? [["type": "text", "text": content as? String ?? ""]]
            system = try #require(messages.first?["content"] as? String)
            text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            picture = parts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }.first
                .flatMap { $0.split(separator: ",").last }.flatMap { Data(base64Encoded: String($0)) }
        }

        var words: String? { text.range(of: "<<<WORDS\n").flatMap { start in text[start.upperBound...].range(of: "\nWORDS>>>").map { String(text[start.upperBound..<$0.lowerBound]) } } }

        /// Counted anew, from everything that went.
        @MainActor func tokens() throws -> Int {
            var count = (system.count + text.count + 3) / 4
            if let picture {
                let image = try #require(NSBitmapImageRep(data: picture))
                count += ((image.pixelsWide + 27) / 28) * ((image.pixelsHigh + 27) / 28)
            }
            return count
        }
    }

    private func isBlack(_ picture: Data?, at x: Double, _ y: Double) throws -> Bool {
        let data = try #require(picture)
        let image = try #require(NSBitmapImageRep(data: data))
        let color = try AskCircleTests().color(image, x: Int(x * Double(image.pixelsWide)), y: Int(y * Double(image.pixelsHigh)))
        return color.red < 0.05 && color.green < 0.05 && color.blue < 0.05
    }

    /// What the panel says it costs, with this question typed.
    private func count(_ ai: AIReadingModel, _ desk: FileDesk, asking question: String = "") async throws -> Int {
        if let model = ai.pdf.talk?.model { (model.words, model.field.string) = (question, question) }
        ai.pdf.count()
        try await desk.until("a count") { !ai.pdf.isCounting }
        return try #require(ai.pdf.tokens)
    }

    // MARK: - A whole page

    @Test func whatIsLeftOutIsBlackOnThePictureAndMissingFromTheWordsUntilItIsPutBack() async throws {
        let tap = AskTap(reply: "ANSWER\nOnly high findings.")
        let desk = try desk()
        defer { desk.end() }
        let before = try desk.originals([Self.path])
        let ai = try await open(desk, tap)
        let area = try #require(try passage(ai, "fixed fee").areas.first)
        let middle = (x: area.x + area.width / 2, y: area.y + area.height / 2)
        try await leaveOutFees(ai)
        let here = ai.reading?.pages.byPage[3] ?? []
        #expect(AIReadingPDF.sentence(here.filter { ai.leftOut.contains($0.id) }, of: here)
            == "“Fees” is blacked out on the picture and removed from the words, so it can’t slip through either way.")
        #expect(AIReadingPDF.sentence([], of: here).hasPrefix("Nothing on this page is left out."))
        #expect(AIReadingPDF.sentence(here, of: here).contains("parts of this page are blacked out"))
        #expect(try await ask("Does the retest cover medium findings?", ai, desk) == .answer("Only high findings.", streaming: false))
        var sent = try Sent(try #require(tap.sent.last))
        #expect(!tap.sent.joined().contains("fixed fee") && !tap.sent.joined().contains("Fees"))
        #expect(sent.words?.contains("One retest of high findings") == true && sent.text.contains("Does the retest cover medium findings?"))
        #expect(sent.text.contains("left parts of this file out") && !sent.text.contains(desk.vault.root.path))
        #expect(sent.words?.contains("part 2") == false, "one page goes, not its neighbours")
        #expect(try isBlack(sent.picture, at: middle.x, middle.y))
        // Put back in one step.
        ai.putBack(ai.leftOut)
        await ai.settle()
        #expect(ai.leftOut.isEmpty)
        try await ask("And the fees?", ai, desk)
        sent = try Sent(try #require(tap.sent.last))
        #expect(sent.words?.contains("fixed fee") == true && sent.words?.contains("5. Fees") == true)
        #expect(try !isBlack(sent.picture, at: area.x + 0.002, area.y + area.height + 0.005))
        #expect(try desk.originals([Self.path]) == before)
        // One ⌘Z takes all of it out again.
        let undo = try #require(desk.window.undoManager)
        undo.undo()
        await ai.settle()
        #expect(ai.leftOut == Set(ids(ai, "5. Fees", "fixed fee")))
    }

    @Test func theCountIsWhatIsSentInEveryForm() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        var counts: [Int] = []
        for form in PageAsk.SendAs.allCases {
            ai.pdf.sendAs = form
            // Anew each time, without an earlier question.
            ai.pdf.reset()
            let shown = try await count(ai, desk, asking: "What is this?")
            try await ask("What is this?", ai, desk)
            let sent = try Sent(try #require(tap.sent.last))
            #expect(try sent.tokens() == shown, "\(form)")
            #expect((sent.picture != nil) == (form != .words) && (sent.words != nil) == (form != .picture), "\(form)")
            #expect(ai.pdf.told == nil && ai.pdf.asked == 3)
            counts.append(shown)
        }
        print("MEASURE tokens for the page: \(counts)")
        #expect(counts[0] > counts[1] && counts[1] > counts[2])
    }

    /// The person's note and the earlier questions cost, too.
    @Test func theCountGrowsWithTheNoteAndTheEarlierQuestions() async throws {
        let tap = AskTap(reply: "ANSWER\n" + String(repeating: "One retest is included. ", count: 60))
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        ai.pdf.sendAs = .words
        let bare = try await count(ai, desk, asking: "What is this?")
        // Counted while it is typed, and the same once it is saved.
        ai.note = String(repeating: "Tom is on call both weeks. ", count: 140) + "His password: \(Self.secret)"
        let typed = try #require(ai.pdf.tokens)
        #expect(typed > bare + 900, "\(bare) \(typed)")
        ai.saveNote()
        await ai.settle()
        #expect(try await count(ai, desk, asking: "What is this?") == typed)
        var last = typed
        for (number, question) in ["What is this?", "And the retest?", "Who is on call?", "Until when?", "For how much?"].enumerated() {
            let shown = try await count(ai, desk, asking: question)
            #expect(ai.pdf.earlier == min(number, 3))
            #expect(ai.pdf.summary.contains("About \(TokenCount.shown(shown)) tokens") && ai.pdf.summary.contains("earlier question") == (number > 0))
            try await ask(question, ai, desk)
            let sent = try Sent(try #require(tap.sent.last))
            #expect(try sent.tokens() == shown, "question \(number + 1)")
            if number > 0, number < 4 { #expect(shown > last + 300, "question \(number + 1): \(last) \(shown)") }
            last = shown
        }
        #expect(!tap.sent.joined().contains(Self.secret))
        // Another note begins the talk anew, and the count says so before it is saved.
        ai.note = "Tom left."
        #expect(ai.pdf.earlier == 0 && ai.pdf.tokens ?? .max < bare + 60)
    }

    @Test func outsideDeliveryWaitsForThePDFQuestionEvenWithoutKeyboardFocus() async throws {
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, AskTap(reply: "ANSWER\nok"))
        let model = try #require(ai.pdf.talk).model
        #expect(!desk.model.delaysDelivery)
        model.field.string = "What changed?"
        #expect(desk.model.delaysDelivery)
        model.field.string = ""
        model.stage = .working
        #expect(desk.model.delaysDelivery)
        model.stage = .answer("ok", streaming: false)
        #expect(desk.model.delaysDelivery)
        ai.pdf.reset()
        #expect(!desk.model.delaysDelivery)
    }

    // MARK: - Undo

    /// The question's own typing must not lie on top of the marks, and must
    /// not outlive the words.
    @Test func undoAfterAnAnswerIsAboutTheMarksAndNotAboutTheQuestion() async throws {
        let tap = AskTap(reply: "ANSWER\nA statement of work.")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        try await leaveOutFees(ai)
        let model = try #require(ai.pdf.talk).model, undo = try #require(desk.window.undoManager)
        try await desk.until("the field") { model.field.window != nil }
        #expect(desk.window.makeFirstResponder(model.field))
        func type(_ words: String) { model.field.insertText(words, replacementRange: model.field.selectedRange()) }
        type("What is thsi?")
        #expect(model.words == "What is thsi?")
        // While there are words, ⌘Z is about them.
        try await Task.sleep(for: .milliseconds(50))
        model.field.undo(nil)
        #expect(model.field.string.isEmpty && model.words.isEmpty && !ai.leftOut.isEmpty)
        model.field.redo(nil)
        #expect(model.words == "What is thsi?")
        ai.pdf.send()
        try await desk.until("an answer") { !model.isWorking }
        #expect(model.stage == .answer("A statement of work.", streaming: false) && model.field.string.isEmpty && model.asked == "What is thsi?")
        // Now it is about the last mark, from the field and from the window.
        #expect(undo.undoActionName == "Leave Out")
        #expect(model.field.validateUserInterfaceItem(NSMenuItem(title: "Undo", action: #selector(PromptTextView.undo(_:)), keyEquivalent: "z")))
        model.field.undo(nil)
        await ai.settle()
        #expect(ai.leftOut.count < ids(ai, "5. Fees", "fixed fee").count)
        while undo.canUndo { undo.undo() }
        await ai.settle()
        #expect(ai.leftOut.isEmpty && model.field.string.isEmpty)
        while undo.canRedo { undo.redo() }
        await ai.settle()
        #expect(ai.leftOut == Set(ids(ai, "5. Fees", "fixed fee")))
    }

    /// The same for the box of the note, typed in for real.
    @Test func undoAfterTypingANoteTakesTheNoteBack() async throws {
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, AskTap(reply: ""))
        let undo = try #require(desk.window.undoManager)
        var box: NSView?
        try await desk.until("the box") {
            box = desk.views(NSView.self).first { ($0 as? NSTextField)?.placeholderString == "Write a note to the AI" || ($0 as? NSTextField)?.accessibilityIdentifier() == "library.pdf.note" }
            return box != nil
        }
        #expect(desk.window.makeFirstResponder(try #require(box)))
        let editor = try #require(desk.window.firstResponder as? NSTextView)
        editor.insertText("Tom knows.", replacementRange: editor.selectedRange())
        try await desk.until("the typing") { ai.note == "Tom knows." }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await ai.settle()
        #expect(!ai.isNoteUnsaved)
        #expect(try String(contentsOf: desk.url(Self.path + ".md"), encoding: .utf8).contains("Tom knows."))
        var steps = 0
        while undo.canUndo, steps < 20 {
            undo.undo()
            await ai.settle()
            steps += 1
        }
        #expect(ai.note.isEmpty && !undo.canUndo, "\(steps)")
        ai.saveNote()
        await ai.settle()
        #expect((try? String(contentsOf: desk.url(Self.path + ".md"), encoding: .utf8))?.contains("Tom knows.") != true)
    }

    @Test func aPasswordIsCoveredInThePictureAndInTheWords() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk(extra: "VPN password: \(Self.secret)")
        defer { desk.end() }
        let ai = try await open(desk, tap, page: 4)
        #expect(ai.reading?.secrets == 1)
        let area = try #require(try passage(ai, "VPN password").areas.first)
        try await ask("How do I get in?", ai, desk)
        let sent = try Sent(try #require(tap.sent.last))
        #expect(!tap.sent.joined().contains(Self.secret) && sent.words?.contains(BlackOut.mark) == true)
        #expect(try isBlack(sent.picture, at: area.x + area.width / 2, area.y + area.height / 2))
    }

    /// Page 4 names it, and the person's note names another: a question about page
    /// 3 has neither of them.
    @Test func aQuestionHasNoPasswordThatThePDFOrTheNoteNames() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk(extra: "The VPN password is sunflower.")
        defer { desk.end() }
        let ai = try await open(desk, tap, page: 3)
        ai.note = "The door password is marigold."
        try await ask("Is sunflower or Marigold still right?", ai, desk)
        let sent = try Sent(try #require(tap.sent.last)), all = tap.sent.joined().lowercased()
        #expect(sent.text.hasSuffix("The person's question: Is [blacked out] or [blacked out] still right?"), "\(sent.text.suffix(200))")
        #expect(!all.contains("sunflower") && !all.contains("marigold"))
    }

    @Test func theNoteGoesAlongAsThePersonsWordsAndIsOneUndo() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        ai.note = "Tom is on call both weeks. His password: \(Self.secret)"
        #expect(ai.isNoteUnsaved && ai.mustSettle)
        #expect(desk.model.delaysDelivery)
        // Asking saves it first.
        try await ask("Who do I call?", ai, desk)
        #expect(!ai.isNoteUnsaved && !ai.mustSettle && ai.note.hasPrefix("Tom is on call"))
        let sent = try Sent(try #require(tap.sent.last))
        #expect(sent.text.contains("<<<NOTE\nTom is on call both weeks.") && sent.words?.contains("on call") == false)
        #expect(!tap.sent.joined().contains(Self.secret))
        let note = try String(contentsOf: desk.url(Self.path + ".md"), encoding: .utf8)
        #expect(note.contains("source: ") && note.contains("Tom is on call both weeks."))
        // The same words go to an AI that reads the file.
        var limits = HandoverLimits()
        (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
        let tools = Automation(vault: desk.vault, tools: ToolRegistry([ReadFileTool(maker: HandoverMaker(limits: limits))]),
                               indexURL: desk.vault.state.appendingPathComponent("absent.sqlite"))
        let answer = try await tools.call("read_file", arguments: ["path": .string(Self.path), "forms": .array([.string("words")])]).plainText
        #expect(answer.contains("Tom is on call both weeks.") && !answer.contains(Self.secret))
        let undo = try #require(desk.window.undoManager)
        undo.undo()
        await ai.settle()
        #expect(ai.note.isEmpty && !FileManager.default.fileExists(atPath: desk.url(Self.path + ".md").path))
        undo.redo()
        await ai.settle()
        #expect(ai.note.hasPrefix("Tom is on call"))
    }

    @Test func aNoteThatChangedElsewhereIsNotWrittenOver() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        ai.note = "First."
        ai.saveNote()
        await ai.settle()
        let file = desk.url(Self.path + ".md")
        ai.note = "Mine."
        let theirs = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "First.", with: "Theirs.")
        try Data(theirs.utf8).write(to: file)
        await ai.settle()
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Theirs."))
        #expect(ai.note == "Mine." && ai.notice?.contains("somewhere else") == true)
        // Nothing goes while the box shows other words than the file.
        guard case .failed(let sentence, _) = try await ask("What?", ai, desk) else { Issue.record("it must refuse"); return }
        #expect(sentence.contains("isn’t saved") && tap.sent.isEmpty)
        // Return is an answer.
        ai.saveNote(isSure: true)
        await ai.settle()
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Mine.") && !ai.isNoteUnsaved)
    }

    @Test func whatIsTypedIsSavedWhenAnotherFileIsOpened() async throws {
        let desk = try desk()
        defer { desk.end() }
        try SampleFiles.write(Data("Words.\n".utf8), "Work/other.txt", in: desk.vault.root)
        let ai = try await open(desk, AskTap(reply: ""))
        ai.note = "Tom knows."
        try await desk.open("Work/other.txt")
        try await desk.until("the other file") { ai.reading?.path == "Work/other.txt" }
        await ai.settle()
        #expect(try String(contentsOf: desk.url(Self.path + ".md"), encoding: .utf8).contains("Tom knows."))
        #expect(ai.note.isEmpty && !FileManager.default.fileExists(atPath: desk.url("Work/other.txt.md").path))
    }

    /// Another program changed the note, and the person has gone on: what was
    /// typed waits for the file, and nothing is written over.
    @Test(arguments: [false, true]) func whatCouldNotBeSavedIsBackWithTheFile(knows: Bool) async throws {
        let desk = try desk()
        defer { desk.end() }
        try SampleFiles.write(Data("Words.\n".utf8), "Work/other.txt", in: desk.vault.root)
        let tap = AskTap(reply: "ANSWER\nok"), ai = try await open(desk, tap), file = desk.url(Self.path + ".md")
        ai.note = "First."
        ai.saveNote()
        await ai.settle()
        ai.note = "Mine."
        try Data(try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "First.", with: "Theirs.").utf8).write(to: file)
        if knows {
            // The panel has seen their words already.
            ai.look()
            try await desk.until("their words") { ai.reading?.companion?.note.contains("Theirs.") == true }
        }
        try await desk.open("Work/other.txt")
        try await desk.until("the other file") { ai.reading?.path == "Work/other.txt" }
        await ai.settle()
        #expect(ai.notice?.contains("“Statement of work.pdf” isn’t saved") == true, "\(ai.notice ?? "nothing")")
        #expect(ai.note.isEmpty)
        // Closing the panel there changes nothing about it.
        desk.model.toggleAIReading()
        _ = try await self.open(desk, tap)
        await ai.settle()
        #expect(ai.note == "Mine." && ai.isNoteUnsaved && ai.notice?.contains("somewhere else") == true)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Theirs."))
        ai.saveNote(isSure: true)
        await ai.settle()
        #expect(try String(contentsOf: file, encoding: .utf8).contains("Mine.") && !ai.isNoteUnsaved)
        // It was brought back once.
        try await desk.open("Work/other.txt")
        try await desk.until("the other file") { ai.reading?.path == "Work/other.txt" }
        #expect(ai.notice == nil)
    }

    /// The disk refuses. The words aren't taken for saved, and are saved when
    /// the file is open again.
    @Test func aNoteThatTheDiskRefusedIsSavedLater() async throws {
        let desk = try desk()
        defer { desk.end() }
        try SampleFiles.write(Data("Words.\n".utf8), "Notes/other.txt", in: desk.vault.root)
        let tap = AskTap(reply: ""), ai = try await open(desk, tap), folder = desk.url("Work").path
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder) }
        defer { try? allow(0o755) }
        try allow(0o555)
        ai.note = "Tom knows."
        ai.saveNote()
        await ai.settle()
        #expect(ai.note == "Tom knows." && ai.isNoteUnsaved && ai.notice != nil)
        try await desk.open("Notes/other.txt")
        try await desk.until("the other file") { ai.reading?.path == "Notes/other.txt" }
        await ai.settle()
        #expect(ai.note.isEmpty && ai.notice?.contains("isn’t saved") == true)
        try allow(0o755)
        _ = try await self.open(desk, tap)
        await ai.settle()
        #expect(ai.note == "Tom knows." && !ai.isNoteUnsaved)
        #expect(try String(contentsOf: desk.url(Self.path + ".md"), encoding: .utf8).contains("Tom knows."))
    }

    // MARK: - What must not go

    @Test func aFileThatIsKeptFromAIsIsNeverSent() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        // By another program, behind the panel's back.
        func refuses(_ companion: String, _ what: String) async throws {
            try SampleFiles.write(Data(companion.utf8), Self.path + ".md", in: desk.vault.root)
            guard case .failed(let sentence, _) = try await ask("What is this?", ai, desk) else { Issue.record("\(what) must refuse"); return }
            #expect(sentence.contains("nothing was sent"), "\(what): \(sentence)")
            #expect(tap.sent.isEmpty, "\(what)")
        }
        let hash = try #require(ai.reading?.hash), head = "---\nsource: Statement of work.pdf\nsource_hash: \(hash)\n"
        try await refuses(head + "private: true\n---\n", "a file kept from AIs")
        try await refuses(head + "---\nThis is #private.\n", "a private note about it")
        try await refuses(head + "leave_out:\n  - \"p3#99 nothing\"\n---\n", "marks that fit nothing")
        try await refuses("---\nsource: Statement of work.pdf\nsource_hash: none\nleave_out:\n  - \"p3#1\"\n---\n", "a companion that can't be trusted")
    }

    @Test func anAnswerIsDroppedWhenTheMarksChangeWhileItIsMade() async throws {
        let tap = AskTap(reply: "ANSWER\nThe fixed fee is due in 30 days.")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        let model = try #require(ai.pdf.talk).model
        tap.hold()
        model.words = "When is it due?"
        ai.pdf.send()
        try await desk.until("it was sent") { !tap.sent.isEmpty }
        try await leaveOutFees(ai)
        tap.release()
        try await desk.until("an end") { !model.isWorking }
        #expect(model.stage == .failed(PagePermit.Refusal.changed.sentence, needsSettings: false))
    }

    @Test func earlierAnswersStayBehindOnceSomethingIsLeftOut() async throws {
        let tap = AskTap(reply: "ANSWER\nThe fixed fee is due in 30 days.")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        try await ask("When is it due?", ai, desk)
        try await ask("To whom?", ai, desk)
        #expect(tap.sent.last?.contains("due in 30 days") == true, "a second question knows the first")
        try await leaveOutFees(ai)
        try await ask("And the retest?", ai, desk)
        #expect(tap.sent.last?.contains("due in 30 days") == false && tap.sent.last?.contains("fixed fee") == false)
    }

    @Test func thePageInSightIsTheOneThatIsAskedAbout() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap, page: 9)
        tap.hold()
        let model = try #require(ai.pdf.talk).model
        model.words = "What is this?"
        ai.pdf.send()
        ai.pdf.place.wanted = 2
        try await desk.until("page 2") { ai.pdf.place.number == 2 }
        tap.release()
        try await desk.until("an answer") { !model.isWorking }
        let sent = try Sent(try #require(tap.sent.last))
        #expect(ai.pdf.asked == 9 && sent.words?.contains("part 9") == true)
        // Esc stops a question.
        tap.hold()
        model.words = "Again?"
        ai.pdf.send()
        try await desk.until("it was sent") { tap.sent.count == 2 }
        model.onEscape()
        #expect(model.stage == .asking)
        tap.release()
    }

    /// The panel takes a part of the pane's width, so the pages get smaller
    /// under the person's eyes. They stay on their page.
    @Test(arguments: [5, 9]) func openingThePanelAndResizingTheWindowKeepThePage(page: Int) async throws {
        let desk = try desk()
        defer { desk.end() }
        let ai = desk.model.ai
        try await desk.open(Self.path)
        try await desk.until("the pages") { ai.pdf.place.count == 9 }
        ai.pdf.place.wanted = page
        try await desk.until("page \(page)") { ai.pdf.place.number == page }
        /// Long enough for the slide, and a second look for a late jump.
        func settled(_ what: String) async throws {
            try await Task.sleep(for: .seconds(1))
            #expect(ai.pdf.place.number == page, "\(what)")
            try await Task.sleep(for: .seconds(1))
            let scrolls = desk.views(NSScrollView.self).map { "\($0.documentVisibleRect) of \($0.documentView?.frame.height ?? 0)" }
            #expect(ai.pdf.place.number == page, "\(what), later: \(scrolls)")
        }
        desk.model.toggleAIReading()
        try await desk.until("the panel") { ai.showsPages }
        try await settled("the panel is open")
        for width in [860.0, 1_400, 700, 1_100] {
            desk.window.setContentSize(NSSize(width: width, height: 680))
            try await settled("\(width) wide")
        }
        desk.model.toggleAIReading()
        try await settled("the panel is closed")
    }

    @Test func theStripShowsThePagesRoundTheOneInSight() {
        #expect(PDFThumbs.numbers(round: 3, of: 9, width: 404) == [2, 3, 4, 5])
        #expect(PDFThumbs.numbers(round: 1, of: 9, width: 404) == [1, 2, 3, 4])
        #expect(PDFThumbs.numbers(round: 9, of: 9, width: 404) == [6, 7, 8, 9])
        #expect(PDFThumbs.numbers(round: 1, of: 2, width: 404) == [1, 2])
        #expect(PDFThumbs.numbers(round: 5, of: 9, width: 240) == [5, 6])
        #expect(PDFThumbs.numbers(round: 5, of: 9, width: 20) == [5])
        #expect(PDFThumbs.numbers(round: 1, of: 0, width: 404).isEmpty)
        // The lines of one part are one black block, each as long as it is.
        func area(_ y: Double, _ width: Double, x: Double = 0.1) -> PassageArea { PassageArea(page: 1, x: x, y: y, width: width, height: 0.02) }
        let joined = DocumentPaneLayout.joined([area(0.1, 0.1), area(0.13, 0.8), area(0.16, 0.7), area(0.3, 0.7), area(0.31, 0.2, x: 0.85)])
        #expect(joined.map(\.width) == [0.1, 0.8, 0.7, 0.7, 0.2])
        #expect(abs(joined[0].height - 0.03) < 1e-9 && abs(joined[1].height - 0.03) < 1e-9)
        #expect(joined[2].height == 0.02 && joined[3].height == 0.02, "a gap, and another column")
        #expect(TokenCount.shown(1_843) == "1,800" && TokenCount.shown(246) == "250" && TokenCount.shown(1_960) == "2,000" && TokenCount.shown(12) == "12")
    }

    // MARK: - A circled part

    private func circle(_ desk: FileDesk, _ tap: AskTap, page: Int = 3) async throws -> (ask: AskCircle, ground: PageGround) {
        let file = desk.model.file
        (file.marks.pdf.limits.seconds, file.marks.pdf.limits.readerSeconds) = (7_200, 7_200)
        if file.pane?.pdf == nil { try await desk.open(Self.path) }
        try await desk.until("the pages") { file.marks.pdf.place.count == 9 }
        file.marks.pdf.place.wanted = page
        try await desk.until("page \(page)") { file.marks.pdf.place.number == page }
        let ground = try #require(PageGround(file))
        let ask = AskCircle(on: ground, environment: environment(desk, tap))
        ground.ask = ask
        ask.begin()
        try await desk.until("the loop can be drawn") { ground.container.window != nil && ask.overlay?.bounds.isEmpty == false && desk.window.firstResponder === ask.overlay }
        return (ask, ground)
    }

    /// A note to the AI that is typed but not saved stops a circled part too.
    @Test func aCircledPartStopsWhileTheNoteIsUnsaved() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let (ask, ground) = try await circle(desk, tap)
        defer { ask.close() }
        desk.model.file.marks.pdf.settle = { throw AskStop(sentence: "Your note to the AI isn’t saved yet, so nothing was sent. Press Return in it first.") }
        let loop = try #require(ground.seen)
        await #expect(throws: AskStop.self) { _ = try await ground.partToSend(loop) }
    }

    private func mouse(_ type: NSEvent.EventType, _ point: Point2, _ ground: PageGround, _ desk: FileDesk) throws -> NSEvent {
        let place = ground.lassoPlace(.init(x: point.x, y: point.y))
        return try #require(NSEvent.mouseEvent(
            with: type, location: ground.container.convert(place, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: desk.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private struct Point2 { let x: Double, y: Double }

    /// A loop drawn with the mouse, in points of the page.
    private func draw(_ corners: [Point2], _ ask: AskCircle, _ ground: PageGround, _ desk: FileDesk) throws {
        let overlay = try #require(ask.overlay)
        overlay.mouseDown(with: try mouse(.leftMouseDown, corners[0], ground, desk))
        for corner in corners.dropFirst() { overlay.mouseDragged(with: try mouse(.leftMouseDragged, corner, ground, desk)) }
        overlay.mouseUp(with: try mouse(.leftMouseUp, corners[0], ground, desk))
    }

    @Test func aLoopTakesOnlyWhatItHolds() async throws {
        let tap = AskTap(reply: "ANSWER\nHigh ones only.")
        let desk = try desk()
        defer { desk.end() }
        let ai = try await open(desk, tap)
        try await leaveOutFees(ai)
        let (ask, ground) = try await circle(desk, tap)
        defer { ask.close() }
        // Round Fees and Retest.
        try draw([Point2(x: 30, y: 355), Point2(x: 530, y: 355), Point2(x: 530, y: 620), Point2(x: 30, y: 620)], ask, ground, desk)
        #expect(ask.host != nil)
        try await desk.until("the part") { ask.part != nil }
        let part = try #require(ask.part)
        #expect(ask.model.shapeLine == "Plus its words. About \(TokenCount.shown(ask.talk.tokens(for: part))) tokens.", "\(ask.model.shapeLine)")
        #expect(!ask.model.canDraw)
        ask.model.words = "What does this cover?"
        let cost = ask.talk.tokens(for: part)
        AskCircleTests().ask("What does this cover?", ask)
        try await AskCircleTests().untilAnswered(ask, desk)
        #expect(ask.model.stage == .answer("High ones only.", streaming: false))
        let sent = try Sent(try #require(tap.sent.last))
        #expect(sent.words?.contains("One retest") == true && !sent.text.contains("jump box") && !tap.sent.joined().contains("fixed fee"))
        #expect(try sent.tokens() == cost)
        // The next question takes this one along, and the card says so.
        #expect(ask.talk.earlierCount(for: part) == 1 && ask.talk.tokens(for: part) > cost)
        try await desk.until("the new cost") { ask.model.shapeLine == "Plus its words. About \(TokenCount.shown(ask.talk.tokens(for: part))) tokens." }
        let fees = try #require(try passage(ai, "fixed fee").areas.first)
        #expect(try isBlack(sent.picture, at: ((fees.x + fees.width / 2) * 560 - 30) / 500, ((fees.y + fees.height / 2) * 760 - 355) / 265),
                "what is left out is black in a loop too")
        // The loop goes with the page.
        let was = ground.lassoPlace(.init(x: 30, y: 355)).y
        ai.pdf.place.wanted = 4
        try await desk.until("it moved") { ground.lassoPlace(.init(x: 30, y: 355)).y < was - 100 }
        ask.model.onEscape()
        #expect(!ask.isOpen && ai.pdf.place.ground == nil)
    }

    @Test func aLoopAcrossACornerLeavesTheCornerWhite() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let (ask, ground) = try await circle(desk, tap)
        defer { ask.close() }
        #expect(!desk.model.ai.isOpen, "it needs no panel")
        // A triangle: the page's paper is not white, and outside the loop it is.
        try draw([Point2(x: 30, y: 110), Point2(x: 530, y: 110), Point2(x: 30, y: 350)], ask, ground, desk)
        try await desk.until("the part") { ask.part != nil }
        let data = try #require(ask.part?.picture?.data)
        let image = try #require(NSBitmapImageRep(data: data))
        let far = try AskCircleTests().color(image, x: image.pixelsWide - 4, y: image.pixelsHigh - 4)
        let near = try AskCircleTests().color(image, x: 8, y: 14)
        #expect(far.blue > 0.99 && near.blue < 0.97, "\(far) \(near)")
        #expect(ask.part?.words?.contains("jump box") == true && ask.part?.words?.contains("Retest") == false)
    }

    @Test func besideThePageThereIsNothingAndReturnTakesWhatIsInSight() async throws {
        let tap = AskTap(reply: "ANSWER\nok")
        let desk = try desk()
        defer { desk.end() }
        let (first, ground) = try await circle(desk, tap)
        let widest = Double(ground.container.bounds.width) / ground.lassoZoom
        #expect(widest > 600)
        try draw([Point2(x: -60, y: 100), Point2(x: -10, y: 100), Point2(x: -10, y: 200), Point2(x: -60, y: 200)], first, ground, desk)
        try await desk.until("the part") { first.part != nil }
        #expect(first.part?.isEmpty == true && first.model.stage == .failed(AskCircle.nothingThere, needsSettings: false))
        first.close()
        let (second, _) = try await circle(desk, tap)
        second.overlay?.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: desk.window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
        try await desk.until("the part") { second.part != nil }
        #expect(second.part?.words?.contains("Access") == true && second.part?.picture != nil)
        // Another file, and the ask is over.
        try SampleFiles.write(Data("Words.\n".utf8), "Work/other.txt", in: desk.vault.root)
        desk.model.selection = .file("Work/other.txt")
        try await desk.until("it closed") { !second.isOpen }
    }

    // MARK: - Board 7

    @Test(.enabled(if: boardPicturesEnabled)) func board07() async throws {
        let desk = try desk()
        defer { desk.end() }
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        desk.window.appearance = NSAppearance(named: .darkAqua)
        desk.window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: boardWindowSize), display: true)
        let ai = try await open(desk, AskTap(reply: "ANSWER\nNo. **One retest of high findings** is included, within 60 days of the final report. Medium findings are not mentioned."))
        try await leaveOutFees(ai)
        ai.note = "Tom is on call both weeks, he said so on the kickoff."
        ai.saveNote()
        await ai.settle()
        let model = try #require(ai.pdf.talk).model
        model.words = "Does the retest cover medium findings?"
        model.field.string = model.words
        ai.selection.id = nil
        _ = try await count(ai, desk, asking: "Does the retest cover medium findings?")
        desk.model.reveal.pointer(CGPoint(x: 600, y: 10), hasNote: true)
        ai.pdf.place.wanted = 3
        // The pictures of the pages.
        try await Task.sleep(for: .seconds(6))
        try boardPicture(desk.window, 7)
        // A small window with an answer in it, only to look at.
        ai.pdf.send()
        try await desk.until("an answer") { !model.isWorking }
        desk.window.setFrame(NSRect(origin: NSPoint(x: 60, y: 60), size: NSSize(width: 860, height: 760)), display: true)
        try await Task.sleep(for: .seconds(3))
        if let folder = ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"] {
            try windowPicture(desk.window).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("pdf-small.png"))
            // The caret in the panel's question, before words and after them.
            desk.window.makeKeyAndOrderFront(nil)
            desk.window.makeFirstResponder(model.field)
            for (name, words) in [("pdf-caret-empty", ""), ("pdf-caret", "And low ones?")] {
                model.field.insertText(words, replacementRange: NSRange(location: 0, length: 0))
                try await Task.sleep(for: .seconds(1))
                try windowPicture(desk.window).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            }
        }
        desk.window.appearance = nil
    }
}
