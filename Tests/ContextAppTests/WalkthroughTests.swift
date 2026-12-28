import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import InkCore
import Testing

/// Board 17: a walkthrough over the overlay's page, with made-up files.
@MainActor
@Suite(.serialized) struct WalkthroughOverlayTests {
    // MARK: Made-up files

    /// The sign-in page of the board, 1020 by 724.
    static func portal() -> Data {
        let size = NSSize(width: 1020, height: 724)
        let image = NSImage(size: size, flipped: true) { rect in
            let blue = NSColor(srgbRed: 0.137, green: 0.318, blue: 0.478, alpha: 1)
            NSColor(srgbRed: 0.91, green: 0.922, blue: 0.953, alpha: 1).setFill()
            rect.fill()
            blue.setFill()
            NSRect(x: 0, y: 0, width: 1020, height: 88).fill()
            NSRect(x: 264, y: 412, width: 492, height: 68).fill()
            NSColor.white.setFill()
            for y in [234.0, 320] { NSRect(x: 264, y: y, width: 492, height: 66).fill() }
            func write(_ text: String, _ x: Double, _ y: Double, _ size: Double, _ weight: NSFont.Weight, _ color: NSColor) {
                (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
            }
            write("Larkspur Remote Access", 40, 26, 30, .semibold, .white)
            write("Sign in", 264, 150, 42, .semibold, NSColor(white: 0.15, alpha: 1))
            write("Gateway 9.1.4 build 2207", 40, 654, 26, .regular, NSColor(white: 0.3, alpha: 1))
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return SampleFiles.png }
        return bitmap.representation(using: .png, properties: [:]) ?? SampleFiles.png
    }

    static func fill(_ root: URL) throws {
        try SampleFiles.write(portal(), "Projects/Larkspur/VPN portal.png", in: root)
        try SampleFiles.write(WhiteboardBoardTests.network(), "Projects/Larkspur/Larkspur network.excalidraw", in: root)
        try SampleFiles.write(SampleFiles.pdf(), "Projects/Larkspur/Scope.pdf", in: root)
        try SampleFiles.database("Projects/Larkspur/hosts.sqlite", in: root, """
        CREATE TABLE batches(id INTEGER, finished TEXT); INSERT INTO batches VALUES(1, 'Dec 24');
        CREATE TABLE hosts(name TEXT, address TEXT, ports TEXT);
        INSERT INTO hosts VALUES('lk-dc-01','10.20.0.10','88, 445'),('lk-vpn-01','10.20.9.2','443, 8443'),('lk-admin-01','10.20.9.7','443'),
        ('lk-jump-01','10.20.9.5','22, 443'),('lk-twin','10.20.9.8','80'),('lk-twin','10.20.9.9','80');
        """)
    }

    static let portalPane = Walkthrough.Pane(path: "Projects/Larkspur/VPN portal.png", point: .region(.init(x: 0.016, y: 0.873, width: 0.384, height: 0.1)))
    static let boardPane = Walkthrough.Pane(path: "Projects/Larkspur/Larkspur network.excalidraw", point: .shape("s3"))
    static let tablePane = Walkthrough.Pane(
        path: "Projects/Larkspur/hosts.sqlite", point: .row("lk-admin-01"), filter: .init(column: "ports", comparison: .contains, value: "443"))

    static let guestWiFi = Walkthrough(title: "How someone on guest Wi-Fi gets in", steps: [
        .init(caption: "The network, and who may reach what.", panes: [.init(path: boardPane.path)]),
        .init(caption: "The version is printed on the sign-in page. That is enough for someone to look up the hole.", panes: [portalPane, boardPane, tablePane]),
        .init(caption: "What was agreed.", panes: [.init(path: "Projects/Larkspur/Scope.pdf", page: 1), .init(path: "Scratch/Sample.md")]),
        .init(caption: "A closer look.", panes: [.init(path: portalPane.path, point: portalPane.point, zoom: 3)]),
    ])

    private func envelope(_ request: ShowRequest, agent: String = "Servitor", kind: String = ShowRequest.kind) throws -> DisplayEnvelope {
        DisplayEnvelope(agent: agent, kind: kind, payload: try JSONEncoder().encode(request))
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(600)
        while ContinuousClock.now < end {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Waited too long: \(what)")
        throw CancellationError()
    }

    private func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func close(_ desk: Desk) {
        desk.controller.endWalkthrough()
        desk.controller.library.window?.orderOut(nil)
        desk.close()
    }

    // MARK: The page underneath

    @Test func evenAFreshWalkthroughNeedsAClick() throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        let page = desk.controller
        let message = try envelope(.walkthrough(Self.guestWiFi))
        #expect(page.pageRequests.receive(message, on: page))
        #expect(page.walkthrough == nil && !page.window.isVisible)
        page.pageRequests.openOfferedPage()
        #expect(page.walkthrough != nil && page.window.isVisible)
    }

    @Test func lateDeliveryWaitsForAClickAndLeavingTheNoteCancelsIt() throws {
        let desk = try Desk("My page")
        defer { close(desk) }
        let view = try desk.overlayView(), page = desk.controller
        let old = view.selectedRange(), responder = page.window.firstResponder
        let message = DisplayEnvelope(agent: "servitor", kind: ShowRequest.kind,
            payload: try JSONEncoder().encode(ShowRequest.walkthrough(Self.guestWiFi)), created: Date().addingTimeInterval(-15))
        #expect(page.pageRequests.receive(message, on: page))
        let panel = try #require(page.pageRequests.panel)
        #expect(!panel.isKeyWindow && page.window.firstResponder === responder)
        #expect(page.walkthrough == nil && view.selectedRange() == old)
        page.newNote()
        #expect(page.pageRequests.panel == nil && !panel.isVisible)
        #expect(page.presentWalkthrough(message))
        page.newNote()
        #expect(page.walkthrough == nil)
    }

    @Test func aPendingOriginalCannotFollowThePersonToANewPage() async throws {
        let desk = try Desk("My page")
        defer { close(desk) }
        let page = desk.controller
        _ = try desk.overlayView()
        var message: String?
        page.missingNoteAlert = { message = $0 }
        #expect(page.presentWalkthrough(try envelope(.original(path: "Scratch/Missing.md"))))
        page.newNote()
        try await Task.sleep(for: .milliseconds(400))
        #expect(page.pageRequests.panel == nil && message == nil)
    }

    @Test func anOriginalYieldsToALibraryRoundTrip() async throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        let page = desk.controller
        guard case .note(let other) = try desk.workspace.apply(.createNote(.scratch, text: "Other")) else { return }
        page.library.show(selecting: .note(.scratch, desk.note))
        let library = try #require(page.library.model)
        var message: String?
        page.missingNoteAlert = { message = $0 }
        let before = library.selectionGeneration
        try #require(page.presentWalkthrough(try envelope(.original(path: "Scratch/Missing.md"))))
        library.selection = .note(.scratch, other)
        library.selection = .note(.scratch, desk.note)
        #expect(library.selectionGeneration != before)
        try await Task.sleep(for: .milliseconds(400))
        #expect(page.pageRequests.panel == nil && message == nil)
        #expect(library.selection == .note(.scratch, desk.note))
    }

    @Test func escapeGivesThePageBackAsItWas() async throws {
        let text = (0..<200).map { "Line \($0) of a long page." }.joined(separator: "\n\n")
        let desk = try Desk(text)
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        let page = try desk.overlayView(), window = desk.controller.window
        desk.pump(0.3)
        let scroll = try #require(page.enclosingScrollView)
        page.setSelectedRange(NSRange(location: 900, length: 37))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 640))
        scroll.reflectScrolledClipView(scroll.contentView)
        desk.pump(0.2)
        let (selection, place, size) = (page.selectedRange(), scroll.contentView.bounds.origin, window.frame)
        try #require(place.y > 100)

        #expect(desk.controller.presentWalkthrough(try envelope(.walkthrough(Self.guestWiFi))))
        let shown = try #require(desk.controller.walkthrough)
        #expect(window.firstResponder === shown.view)
        try await until("the first step") { shown.model.isReady }
        #expect(shown.model.progress == "1 of 4" && shown.model.agent == "Servitor" && shown.model.place == "Larkspur")

        // Nothing the person presses reaches the page they can't see.
        #expect(shown.takes(try key(0, "a", in: window)))
        #expect(shown.takes(try key(51, "\u{7F}", .command, in: window)))
        #expect(shown.takes(try key(45, "n", .command, in: window)))
        #expect(!shown.takes(try key(12, "q", .command, in: window)))
        #expect(shown.takes(try key(124, in: window)))
        #expect(shown.model.index == 1)
        #expect(shown.takes(try key(123, in: window)))
        #expect(shown.takes(try key(123, in: window)))
        #expect(shown.model.index == 0)
        for _ in 0..<9 { shown.model.next() }
        #expect(shown.model.index == 3)
        #expect(page.string == text && desk.controller.noteID == desk.note)

        #expect(shown.takes(try key(53, "\u{1B}", in: window)))
        desk.pump(0.3)
        #expect(desk.controller.walkthrough == nil && shown.view == nil)
        #expect(window.firstResponder === page && window.isVisible)
        #expect(page.selectedRange() == selection)
        #expect(scroll.contentView.bounds.origin == place)
        #expect(window.frame == size)
        #expect(try desk.file() == text)
        // And what is typed goes into it again.
        page.insertText("Typed", replacementRange: page.selectedRange())
        #expect(page.string.contains("Typed"))
    }

    @Test func anotherOneTakesItsPlaceAndAHiddenWindowHidesAgain() async throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        let window = desk.controller.window
        #expect(!window.isVisible)
        let sent = try envelope(.walkthrough(Self.guestWiFi))
        #expect(desk.controller.presentWalkthrough(sent) && window.isVisible)
        let first = try #require(desk.controller.walkthrough)
        #expect(desk.controller.presentWalkthrough(sent))
        #expect(first.view == nil && desk.controller.walkthrough !== first)
        #expect(window.contentView?.subviews.count { $0 is WalkthroughOverlay } == 1)
        desk.controller.endWalkthrough()
        #expect(!window.isVisible && window.contentView?.subviews.contains { $0 is WalkthroughOverlay } == false)
    }

    @Test func whatCannotBeShownIsRefused() throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        #expect(!desk.controller.presentWalkthrough(try envelope(.walkthrough(Self.guestWiFi), kind: "ask")))
        #expect(!desk.controller.presentWalkthrough(try envelope(.original(path: "../outside.png"))))
        #expect(!desk.controller.presentWalkthrough(try envelope(.walkthrough(Walkthrough(title: "x", steps: [])))))
        #expect(desk.controller.walkthrough == nil && !desk.controller.window.isVisible)
    }

    // MARK: Privacy

    /// The person hides a file after it was sent, and after the first step.
    @Test func aPaneChecksForUncommittedPrivacyChangesAfterReading() async throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        let path = "Scratch/Sample.md"
        let gate = ShownFileGate(vault: desk.vault, agent: "servitor")
        var checks = 0
        let loader = WalkthroughLoader(gate: gate) { _ in checks += 1; return checks == 1 }
        let content = try await loader.load(.init(path: path))
        #expect(checks == 2)
        guard case .sentence(WalkthroughContent.gone) = content else { Issue.record("Draft was ignored"); return }
    }

    @Test func everyStepAsksAgain() async throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        #expect(desk.controller.presentWalkthrough(try envelope(.walkthrough(Self.guestWiFi))))
        let model = try #require(desk.controller.walkthrough).model
        try await until("the first step") { model.isReady }
        guard case .board? = model.contents[0] else { Issue.record("no board"); return }
        for path in [Self.portalPane.path, Self.boardPane.path] {
            try SampleFiles.write(Data("#private\n".utf8), path + ".md", in: desk.vault.root)
        }
        model.next()
        try await until("the second step") { model.isReady }
        for number in 0..<2 {
            guard case .sentence(WalkthroughContent.gone)? = model.contents[number] else { Issue.record("pane \(number) was shown"); return }
        }
        guard case .table? = model.contents[2] else { Issue.record("the table is still allowed"); return }
        model.previous()
        try await until("the first step again") { model.isReady }
        guard case .sentence(WalkthroughContent.gone)? = model.contents[0] else { Issue.record("shown from memory"); return }
    }

    @Test func theGateKnowsWhatTheToolsKnow() throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        let root = desk.vault.root
        try Self.fill(root)
        try SampleFiles.write(Data("# Secret\n#private\n".utf8), "Scratch/Secret.md", in: root)
        try SampleFiles.write(Data("---\ntype: pack\nclient_data: true\nallowed_ais: [Servitor]\n---\n".utf8), "Scratch/Pack.md", in: root)
        for path in ["Clipboard/a.png", ".trash/a.png", "Work/.a.png"] { try SampleFiles.write(SampleFiles.png, path, in: root) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Work/out.txt"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let gate = ShownFileGate(vault: desk.vault, agent: "Servitor")
        #expect(gate.open(Self.portalPane.path)?.path == Self.portalPane.path)
        #expect(gate.open("Scratch/Pack.md") != nil && ShownFileGate(vault: desk.vault, agent: "Other").open("Scratch/Pack.md") == nil)
        for path in ["Scratch/Secret.md", "Clipboard/a.png", ".trash/a.png", "Work/.a.png", "Work/out.txt", "Work/none.png", "../a", "/etc/hosts", "Work"] {
            #expect(gate.open(path) == nil, "\(path)")
        }
    }

    // MARK: Originals

    @Test func anOriginalOpensWhereItBelongs() async throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        guard case .note(let other) = try desk.workspace.apply(.createNote(.scratch, text: "Another")) else { return }
        try desk.workspace.apply(.renameNote(.scratch, id: other, name: "Another"))
        #expect(desk.controller.presentWalkthrough(try envelope(.original(path: "Scratch/Another.md"))))
        try await until("the note") { desk.controller.noteID == other && desk.controller.window.isVisible }

        #expect(desk.controller.presentWalkthrough(try envelope(.original(path: "Projects/Larkspur/hosts.sqlite"))))
        try await until("the Library") { desk.controller.library.model?.selection?.filePath == "Projects/Larkspur/hosts.sqlite" }
        #expect(desk.controller.library.window?.isVisible == true)

        var said: String?
        desk.controller.missingNoteAlert = { said = $0 }
        try SampleFiles.write(Data("#private\n".utf8), Self.portalPane.path + ".md", in: desk.vault.root)
        #expect(desk.controller.presentWalkthrough(try envelope(.original(path: Self.portalPane.path))))
        try await until("the answer") { said != nil }
        #expect(said == "That file isn’t in Context anymore.")
        #expect(desk.controller.library.model?.selection?.filePath == "Projects/Larkspur/hosts.sqlite")
    }

    // MARK: What is pointed at

    @Test func aBoardPreviewUsesTheDisplayedCamera() async throws {
        let desk = try Desk("My page")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        _ = try desk.overlayView()
        let page = desk.controller
        let tour = Walkthrough(title: "Diagram", steps: [.init(caption: "Compare", panes: [Self.boardPane])])
        try #require(page.presentWalkthrough(try envelope(.walkthrough(tour))))
        let presenter = try #require(page.walkthrough), model = presenter.model
        try await until("a board") { model.isReady && model.layout.panes[0] != nil }
        desk.pump(0.25)
        func board(in view: NSView) -> BoardStillView? {
            if let board = view as? BoardStillView { return board }
            for child in view.subviews { if let found = board(in: child) { return found } }
            return nil
        }
        let hosting = try #require(presenter.view?.subviews.first)
        let view = try #require(board(in: hosting))
        let mark = try #require(view.mark)
        let hit = try #require(presenter.target(at: hosting.convert(NSPoint(x: mark.midX, y: mark.minY + 7), from: view)))
        #expect(hit == WalkthroughTarget(0, .shape("s3")))
        let id = try #require(model.beginPointing())
        for time in stride(from: 0, through: 400, by: 50) { model.observe(target: hit, at: time, during: id) }
        model.preview(words: [120..<200], at: 430, during: id)
        desk.pump(0.25)
        #expect(view.badges == ["s3": "1"] && model.badges(for: 0).isEmpty)
    }

    @Test func twoRowsOfOneFilteredTableStaySeparate() async throws {
        let desk = try Desk("My page")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        _ = try desk.overlayView()
        let page = desk.controller
        let tour = Walkthrough(title: "Hosts", steps: [.init(caption: "Compare", panes: [Self.tablePane])])
        try #require(page.presentWalkthrough(try envelope(.walkthrough(tour))))
        let presenter = try #require(page.walkthrough), model = presenter.model
        let first = WalkthroughTarget(0, .row(0)), second = WalkthroughTarget(0, .row(1))
        try await until("filtered table") { model.isReady && model.layout.panes[0] != nil }
        desk.pump(0.25)
        let one = try #require(model.layout.rows[first]), two = try #require(model.layout.rows[second])
        let a = try #require(presenter.target(at: CGPoint(x: one.minX + 45, y: one.midY)))
        let b = try #require(presenter.target(at: CGPoint(x: two.minX + 45, y: two.midY)))
        #expect(a == first && b == second)
        let id = try #require(model.beginPointing())
        for time in stride(from: 0, through: 800, by: 50) { model.observe(target: time < 450 ? a : b, at: time, during: id) }
        model.preview(words: [100..<200, 400..<500, 650..<750], at: 810, during: id)
        #expect(model.references == [.highlight(first), .ask([second, first]), .highlight(second)])
        #expect(model.badgeText(for: first) == "B · 1 · 2?" && model.badgeText(for: second) == "A · 2? · 3")
        model.clarify(first, number: 2, preview: model.previewID)
        #expect(model.badgeText(for: first) == "1 · 2" && model.badgeText(for: second) == "3")
        #expect(model.badges(for: 0).isEmpty)
        model.layout.rows[first]?.origin.y += 10
        #expect(model.references.isEmpty)
        let next = try #require(model.beginPointing())
        for time in stride(from: 1100, through: 1900, by: 50) { model.observe(target: time < 1550 ? a : b, at: time, during: next) }
        model.preview(words: [100..<200, 1500..<1600], at: 1910, during: next)
        #expect(model.question?.number == 2)
        model.clarify(b, number: 2, preview: model.previewID)
        #expect(model.question?.number == 1 && model.badges(for: b) == ["2"])
    }

    @Test func onlyOneSpokenPreviewCanUseAChannelAndClarificationStaysLocal() async throws {
        let desk = try Desk("My page")
        defer { close(desk) }
        let page = desk.controller, view = try desk.overlayView()
        let panes: [Walkthrough.Pane] = [.init(path: "Scratch/Sample.md"), .init(path: "Scratch/Sample.md")]
        let tour = Walkthrough(title: "Compare", steps: [.init(caption: "Compare", panes: panes)])
        try #require(page.presentWalkthrough(try envelope(.walkthrough(tour), agent: "servitor")))
        let model = try #require(page.walkthrough?.model)
        try await until("two pages") { model.isReady && model.layout.panes.count == 2 }
        let responder = page.window.firstResponder, selection = view.selectedRange()
        let exchange = DisplayExchange(desk.vault), channel = UUID()
        let lease = try exchange.waitForAnswer(channel)
        defer { try? lease.close(); exchange.retireChannel(channel); exchange.discard(channel) }
        let reader = try exchange.pointingChannel(channel)
        defer { try? reader.close() }
        let absent = WalkthroughSpeech()
        #expect(absent.update(reader.fileDescriptor, model: model, at: 0))
        let expired = WalkthroughSpeech(start: ContinuousClock.now - .seconds(4))
        #expect(!expired.update(reader.fileDescriptor, model: model, at: 0))
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        try pipe.fileHandleForWriting.close()
        #expect(absent.update(pipe.fileHandleForReading.fileDescriptor, model: model, at: 1))
        #expect(!absent.update(pipe.fileHandleForReading.fileDescriptor, model: model, at: 2))
        #expect(absent.sampling == nil)
        let speech = WalkthroughSpeech()
        #expect(!speech.receive("begin", model: model, at: 0))
        try #require(speech.receive("ready", model: model, at: 10))
        #expect(speech.sampling == nil)
        try #require(speech.receive("begin", model: model, at: 100))
        let id = try #require(speech.sampling)
        for time in stride(from: 100, through: 800, by: 50) { model.observe(pane: time < 450 ? 0 : 1, at: time, during: id) }
        try #require(speech.receive("end", model: model, at: 820))
        #expect(speech.sampling == nil)
        try #require(speech.receive("words 200:300 400:500", model: model, at: 900))
        #expect(speech.done && model.badges(for: 0) == ["1", "2?"] && model.badges(for: 1) == ["2?"])
        #expect(!speech.receive("words 500:750", model: model, at: 920))
        model.clarify(.init(1), number: 2, preview: UUID())
        model.clarify(.init(2), number: 2, preview: model.previewID)
        #expect(model.question?.number == 2)
        model.clarify(.init(1), number: 2, preview: model.previewID)
        #expect(model.question == nil && model.badges(for: 0) == ["1"] && model.badges(for: 1) == ["2"])
        #expect(page.window.firstResponder === responder && view.selectedRange() == selection && view.string == "My page")
    }

    @Test func rowBadgesFollowTheVisibleCellsAfterHorizontalScrolling() {
        let viewport = CGRect(x: 50, y: 100, width: 340, height: 200)
        let row = CGRect(x: -450, y: 90, width: 1200, height: 42)
        let visible = WalkthroughLayout.visiblePart(of: row, in: viewport)
        #expect(visible == CGRect(x: 500, y: 10, width: 340, height: 32))
        let key = WalkthroughTarget(0, .row(3))
        let frames = WalkthroughLayout(tables: [0: viewport], rows: [key: row])
        #expect(frames.row(at: CGPoint(x: 85, y: 115), pane: 0) == key)
        #expect(frames.row(at: CGPoint(x: 85, y: 95), pane: 0) == nil)
    }

    @Test func pointingExcludesControlsHeadersAndOverlappingPanes() {
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 600)
        let layout = WalkthroughLayout(panes: [0: CGRect(x: 0, y: -200, width: 390, height: 520),
                                               1: CGRect(x: 0, y: 310, width: 390, height: 340)],
                                       controls: CGRect(x: 16, y: 510, width: 358, height: 52))
        func hit(_ y: CGFloat) -> Int? { layout.pane(at: CGPoint(x: 85, y: y), in: bounds) }
        #expect(hit(20) == nil)
        #expect(hit(75) == 0)
        #expect(hit(315) == nil)
        #expect(hit(340) == 1)
        #expect(hit(530) == nil)
        #expect(hit(635) == nil)
    }

    @Test func pointingPreviewsStayOnTheirOwnStepAndLeaveTheEditorAlone() async throws {
        let desk = try Desk("My page")
        defer { close(desk) }
        let page = desk.controller, view = try desk.overlayView()
        let selection = view.selectedRange()
        let panes: [Walkthrough.Pane] = [.init(path: "Scratch/Sample.md"), .init(path: "Scratch/Missing.md")]
        let step = Walkthrough.Step(caption: "Compare", panes: panes)
        let tour = Walkthrough(title: "Two pages", steps: [step, step])
        try #require(page.presentWalkthrough(try envelope(.walkthrough(tour))))
        let model = try #require(page.walkthrough?.model)
        try await until("both panes") { model.isReady && model.layout.panes.count == 2 && !model.layout.controls.isEmpty }
        let bounds = try #require(page.walkthrough?.view?.bounds)
        let pane = try #require(model.layout.panes[0])
        #expect(model.layout.pane(at: CGPoint(x: pane.midX, y: pane.minY + 60), in: bounds) == 0)
        let id = try #require(model.beginPointing())
        for time in stride(from: 0, through: 700, by: 50) {
            model.observe(pane: time < 350 ? 0 : 1, at: time, during: id)
        }
        let responder = page.window.firstResponder
        model.preview(words: [120..<220, 400..<520], at: 800, during: id)
        #expect(model.badges(for: 0) == ["1", "2?"])
        #expect(model.badges(for: 1).isEmpty)
        #expect(page.window.firstResponder === responder && view.selectedRange() == selection)
        let interrupted = try #require(model.beginPointing())
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: page.window)
        #expect(!model.isPointing(during: interrupted))
        let hidden = try #require(model.beginPointing())
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: page.window)
        #expect(!model.isPointing(during: hidden))
        let resizing = try #require(model.beginPointing())
        model.layout.controls.origin.x += 2
        #expect(!model.isPointing(during: resizing))
        let stale = try #require(model.beginPointing())
        for time in stride(from: 0, through: 300, by: 50) { model.observe(pane: 0, at: time, during: stale) }
        model.next()
        try await until("same panes on next step") { model.isReady }
        model.preview(words: [100..<200], at: 320, during: stale)
        #expect(model.references.isEmpty)
        page.endWalkthrough()
        #expect(view.selectedRange() == selection && view.string == "My page")
    }

    @Test func rowsAreFilteredAndOneIsMarked() async throws {
        let desk = try Desk("Mine")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        let url = desk.vault.url(forRelativePath: Self.tablePane.path)
        // The first table has no such column, so it is the second.
        let hosts = try await WalkthroughLoader.table(url, Self.tablePane)
        #expect(hosts.rows.map { $0[0].displayText } == ["lk-vpn-01", "lk-admin-01", "lk-jump-01"])
        #expect(hosts.marked == 1 && hosts.remark == nil && hosts.monospaced.contains(1))
        func look(_ row: String, _ value: String) async throws -> WalkthroughTable {
            try await WalkthroughLoader.table(url, .init(path: "", point: .row(row), filter: .init(column: "ports", comparison: .isEqual, value: value)))
        }
        let twins = try await look("lk-twin", "80")
        #expect(twins.marked == nil && twins.remark?.contains("2 rows") == true)
        let missing = try await look("lk-none", "80")
        #expect(missing.marked == nil && missing.remark != nil)
        // A value is only ever a value.
        #expect(try await look("x", "80' OR '1'='1").rows.isEmpty)
        #expect(try await WalkthroughLoader.table(url, .init(path: "", point: .row("1"))).marked == 0, "the `id` column of the first table")
    }

    @Test func aShapeIsFoundAndAMissingOneIsNotGuessed() throws {
        let file = try BoardFile(WhiteboardBoardTests.network())
        let view = BoardStillView(file: file, shape: "s3", zoom: 1)
        view.frame = NSRect(x: 0, y: 0, width: 588, height: 330)
        let mark = try #require(view.mark)
        #expect(view.bounds.contains(mark) && mark.width > 60)
        #expect(view.shape(at: NSPoint(x: mark.midX, y: mark.minY + 7)) == "s3")
        #expect(view.shape(at: NSPoint(x: mark.midX, y: mark.midY)) == "s14")
        #expect(view.shape(at: NSPoint(x: -1, y: 0)) == nil)
        #expect(BoardStillView(file: file, shape: "nope", zoom: 1).mark == nil)
        let near = BoardStillView(file: file, shape: "s3", zoom: 3)
        near.frame = view.frame
        let large = try #require(near.mark)
        #expect(near.shape(at: NSPoint(x: large.midX, y: large.minY + 7)) == "s3")
        #expect(abs(large.midX - 294) < 1 && abs(large.midY - 165) < 1 && large.width > mark.width * 2)
    }

    @Test func bothChoicesStayVisibleWhenTheirCornersOverlap() throws {
        let json = #"""
        {"type":"excalidraw","version":2,"elements":[
          {"id":"outer","type":"rectangle","x":0,"y":0,"width":100,"height":90,"index":"a0"},
          {"id":"inner","type":"rectangle","x":50,"y":0,"width":50,"height":40,"index":"a1"}
        ]}
        """#
        func check(_ file: BoardFile, _ first: String, _ second: String) throws {
            let view = BoardStillView(file: file, shape: first, zoom: 1)
            view.frame = NSRect(x: 0, y: 0, width: 274, height: 164)
            view.badges = [first: "A · 1?", second: "B · 1?"]
            let viewport = view.bounds.insetBy(dx: 12, dy: 8)
            let placed = view.placedBadges(in: viewport)
            try #require(placed.map(\.text) == ["A · 1?", "B · 1?"])
            #expect(placed.allSatisfy { viewport.contains($0.frame) })
            #expect(!placed[0].frame.intersects(placed[1].frame))
            view.badges = [second: "B · 1?", first: "A · 1?"]
            #expect(view.placedBadges(in: viewport).map(\.frame) == placed.map(\.frame))
        }
        try check(BoardFile(Data(json.utf8)), "outer", "inner")
        try check(BoardFile(WhiteboardBoardTests.network()), "s3", "s14")
    }

    @Test func drawingLargerKeepsTheEdgesOutOfSight() {
        #expect(WalkthroughView.anchor(0.5, zoom: 1) == 0.5 && WalkthroughView.anchor(0.5, zoom: 4) == 0.5)
        #expect(WalkthroughView.anchor(0.02, zoom: 3) == 0 && WalkthroughView.anchor(0.99, zoom: 3) == 1)
        // The point that is asked for lands in the middle.
        let anchor = WalkthroughView.anchor(0.4, zoom: 3)
        #expect(abs(anchor + (0.4 - anchor) * 3 - 0.5) < 0.000_1)
    }

    // MARK: Pictures

    /// The real helper draws the picture. Only the reading of its words is
    /// answered here: macOS never gets that ready on an Intel Mac.
    private func helper(in folder: URL, readyWhen ready: URL? = nil) throws -> ReaderHelper {
        let real = try #require(ReaderHelper.installed)
        let script = folder.appendingPathComponent("helper")
        let wait = ready.map { "[ -e '\($0.path)' ] || { echo '{\"problem\":{\"_0\":\"visionNotReady\"}}'; exit 0; }" } ?? ":"
        try Data("""
            #!/bin/sh
            case "$1" in
              prepare) \(wait); echo '{"done":{}}' ;;
              passages) \(wait); echo '{"page":{"_0":[]}}'; echo '{"done":{}}' ;;
              *) exec '\(real.path)' "$@" ;;
            esac
            """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return ReaderHelper(executable: script)
    }

    private func scriptFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aPictureAppearsOnceTheMacCanReadThem() async throws {
        let desk = try Desk("Mine"), folder = try scriptFolder()
        defer { close(desk); try? FileManager.default.removeItem(at: folder) }
        try Self.fill(desk.vault.root)
        let ready = folder.appendingPathComponent("ready")
        let loader = WalkthroughLoader(gate: ShownFileGate(vault: desk.vault, agent: "Servitor"), helper: try helper(in: folder, readyWhen: ready))
        let model = WalkthroughModel(
            Walkthrough(title: "T", steps: [.init(caption: "C", panes: [Self.portalPane])]), agent: "Servitor", loader: loader)
        defer { model.stop() }
        model.start()
        try await until("it says that it waits") { model.isWaiting(0) }
        try Data().write(to: ready)
        try await until("the picture") { !model.isWaiting(0) }
        guard case .picture(let picture)? = model.contents[0] else { Issue.record("no picture"); return }
        let ratio = Double(picture.image.width) / Double(picture.image.height)
        #expect(ratio > 1.40 && ratio < 1.42)
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board17() async throws {
        let saved = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme)
        defer { (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = saved; ContextTheme.themeChanged() }
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (18, .navy)
        ContextTheme.themeChanged()
        let desk = try Desk("Mine\n\nThe page underneath.")
        defer { close(desk) }
        try Self.fill(desk.vault.root)
        _ = try desk.overlayView()
        let window = desk.controller.window
        window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
        window.makeKeyAndOrderFront(nil)
        let folder = try scriptFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shown = WalkthroughPresenter(Self.guestWiFi, agent: "Servitor", over: window, vault: desk.vault, helper: try helper(in: folder))
        #expect(shown.start())
        defer { shown.end() }
        let model = shown.model
        // 117, 317 and 417 are the other steps, 617 a light theme.
        for (step, number) in [(0, 117), (1, 17), (2, 317), (3, 417)] {
            while model.index < step { model.next() }
            try await until("step \(step)") { model.isReady && !model.contents.indices.contains(where: model.isWaiting) }
            for content in model.contents { if case .sentence(let text)? = content { Issue.record("step \(step): \(text)") } }
            try await Task.sleep(for: .milliseconds(400))
            try boardPicture(window, number)
            if step == 1 {
                let preview = try #require(model.beginPointing())
                let hits = [WalkthroughTarget(0), WalkthroughTarget(1, .shape("s3")), WalkthroughTarget(2, .row(1))]
                for time in stride(from: 0, to: 1200, by: 50) {
                    model.observe(target: hits[time / 400], at: time, during: preview)
                }
                model.preview(words: [100..<200, 500..<600, 900..<1000], at: 1200, during: preview)
                try await Task.sleep(for: .milliseconds(250))
                #expect(model.references.count == 3)
                try boardPicture(window, 717)
            }
        }
        while model.index > 1 { model.previous() }
        try await until("the second step again") { model.isReady && !model.contents.indices.contains(where: model.isWaiting) }
        window.setFrame(NSRect(x: 80, y: 80, width: 390, height: 600), display: true)
        try await Task.sleep(for: .milliseconds(400))
        let narrow = try windowPicture(window)
        #expect(narrow.pixelsWide >= 390 && shown.view?.bounds.width == 390)
        let directory = try #require(ProcessInfo.processInfo.environment["CONTEXT_BOARD_DIR"])
        let png = try #require(narrow.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("board-17-narrow.png"))
        window.setFrame(NSRect(x: 80, y: 80, width: 1180, height: 760), display: true)
        ContextSettings.shared.colorTheme = try #require(ColorTheme.allCases.first { $0 != .navy })
        ContextTheme.themeChanged()
        window.appearance = NSAppearance(named: .aqua)
        try await Task.sleep(for: .milliseconds(400))
        try boardPicture(window, 617)
        window.appearance = nil
    }
}
