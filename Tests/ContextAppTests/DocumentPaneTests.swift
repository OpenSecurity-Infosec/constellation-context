import AppKit
@testable import ContextApp
import ContextDocuments
import ContextDomain
import Foundation
import SwiftUI
import Testing

@Suite struct DocumentPaneLayoutTests {
    @Test func fittedRectLetterboxesAPage() {
        let fitted = DocumentPaneLayout.fittedRect(in: CGSize(width: 1000, height: 600), pageSize: CGSize(width: 612, height: 792))
        #expect(fitted.height == 600)
        #expect(abs(fitted.width - 600 * 612 / 792) < 0.001)
        #expect(fitted.minX > 0)
        #expect(fitted.minY == 0)
    }

    @Test func fittedRectFillsWhenAspectMatches() {
        let fitted = DocumentPaneLayout.fittedRect(in: CGSize(width: 612, height: 792), pageSize: CGSize(width: 612, height: 792))
        #expect(fitted == CGRect(x: 0, y: 0, width: 612, height: 792))
    }

    @Test func areaRectMapsTopLeftFractions() {
        let fitted = CGRect(x: 100, y: 50, width: 400, height: 200)
        let rect = DocumentPaneLayout.rect(
            for: PassageArea(page: 3, x: 0.25, y: 0.5, width: 0.5, height: 0.25),
            in: fitted
        )
        #expect(rect == CGRect(x: 200, y: 150, width: 200, height: 50))
    }
}

@Suite struct PageStackTests {
    @Test func pagesOfDifferentSizesAreFoundByTheirPlace() {
        let stack = PageStack([CGSize(width: 100, height: 200), CGSize(width: 200, height: 100), CGSize(width: 100, height: 400)], scale: 2)
        #expect(stack.frames.map(\.minY) == [64, 480, 696])
        #expect(stack.height == 1_560)
        #expect([-50, 0, 463, 481, 679, 700, 9_000].map { stack.number(at: $0) } == [1, 1, 1, 2, 2, 3, 3])
        #expect(stack.numbers(from: 0, to: 300) == [1, 2])
        #expect(PageStack([], scale: 1).numbers(from: 0, to: 300).isEmpty)
    }

    @Test func aLongFileShowsOnlyAFewPages() {
        let stack = PageStack(Array(repeating: CGSize(width: 612, height: 792), count: 5_000), scale: 1)
        let page = stack.frames[3_999]
        #expect(stack.number(at: page.midY) == 4_000)
        #expect(stack.numbers(from: page.minY, to: page.maxY) == [3_999, 4_000, 4_001])
    }
}

private extension PDFPane {
    init(
        title: String, pageSizes: [CGSize], passages: [Passage], leftOutIDs: Set<String>,
        loadPage: @escaping (Int, Int) async throws -> PagePicture, onOpenLink: @escaping (URL) -> Void,
        onToggleLeaveOut: @escaping (Passage) -> Void
    ) {
        self.init(
            title: title, pageSizes: pageSizes, passages: PagePassages(passages), leftOutIDs: leftOutIDs, selection: PassageSelection(),
            loadPage: loadPage, onOpenLink: onOpenLink, onToggleLeaveOut: onToggleLeaveOut)
    }
}

/// The real panes in a window, with pictures made here instead of a file.
@MainActor
@Suite(.serialized) struct DocumentPaneTests {
    /// What the pane asked for and told its host.
    @MainActor final class Host {
        var loaded: Set<Int> = []
        var toggled: [String] = []
        var opened: [URL] = []
    }

    nonisolated static func passage(_ page: Int, _ number: Int, y: Double, _ text: String) -> Passage {
        Passage(id: Passage.id("p", page, number), text: text, place: "Page \(page)",
                areas: [PassageArea(page: page, x: 0.1, y: y, width: 0.8, height: 0.06)])
    }

    private func picture(_ size: CGSize = CGSize(width: 612, height: 792), links: [PagePicture.Link] = [], draw: (CGContext) -> Void = { _ in }) throws -> PagePicture {
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        draw(context)
        return try PagePicture(image: #require(context.makeImage()), links: links)
    }

    private func window(_ view: some View, _ size: CGSize = CGSize(width: 720, height: 760)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: 80, y: 80), size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    /// Waits for something to become true, for as long as a busy Mac needs.
    private func until(_ what: String, _ isTrue: () -> Bool) async throws {
        for _ in 0..<1_500 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("never happened: \(what)")
    }

    private func press(_ window: NSWindow, _ key: Int, _ code: UInt16) throws {
        let text = String(try #require(UnicodeScalar(key)))
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(try #require(NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code)))
        }
    }

    private func click(_ window: NSWindow, _ point: CGPoint) throws {
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
    }

    /// The keys move the pages and the outlines together: a click on the same
    /// spot of the pane marks the page that is there now.
    @Test func aClickMarksThePageThatIsShownAfterAKey() async throws {
        let host = Host()
        let blank = try picture()
        let passages = (1...12).map { Self.passage($0, 1, y: 0, "Words of page \($0)") }
            .map { Passage(id: $0.id, text: $0.text, place: $0.place, areas: [PassageArea(page: $0.areas[0].page, x: 0, y: 0, width: 1, height: 1)]) }
        let window = window(PDFPane(
            title: "Plan.pdf", pageSizes: Array(repeating: CGSize(width: 612, height: 792), count: 12), passages: passages, leftOutIDs: [],
            loadPage: { number, _ in await MainActor.run { _ = host.loaded.insert(number) }; return blank },
            onOpenLink: { host.opened.append($0) }, onToggleLeaveOut: { host.toggled.append($0.id) }))
        defer { window.orderOut(nil) }
        let middle = CGPoint(x: 360, y: 380)
        try await until("page 1 is marked") {
            try? click(window, middle)
            return host.toggled.last == "p1#1"
        }
        for _ in 0..<3 { try press(window, NSRightArrowFunctionKey, 124) }
        try await until("page 4 is drawn") { host.loaded.contains(4) }
        try await until("page 4 is marked") {
            try? click(window, middle)
            return host.toggled.last == "p4#1"
        }
        #expect(host.loaded.isDisjoint(with: 8...12), "only pages near the shown one are drawn")
        try press(window, NSPageDownFunctionKey, 121)
        try await until("page 5 is marked") {
            try? click(window, middle)
            return host.toggled.last == "p5#1"
        }
    }

    @Test func theEndOfALongFileIsOneKeyAway() async throws {
        let host = Host()
        let blank = try picture()
        let window = window(PDFPane(
            title: "Long.pdf", pageSizes: Array(repeating: CGSize(width: 612, height: 792), count: PDFReader.maxPages),
            passages: (1...PDFReader.maxPages).map { Self.passage($0, 1, y: 0.1, "Words of page \($0)") }, leftOutIDs: [],
            loadPage: { number, _ in await MainActor.run { _ = host.loaded.insert(number) }; return blank },
            onOpenLink: { _ in }, onToggleLeaveOut: { _ in }))
        defer { window.orderOut(nil) }
        try await until("page 1 is drawn") { host.loaded.contains(1) }
        try await until("the last page is drawn") {
            try? press(window, NSEndFunctionKey, 119)
            return host.loaded.contains(PDFReader.maxPages)
        }
        #expect(host.loaded.count < 10, "only what is near the beginning and the end")
    }

    @Test func marksCanBeReachedAndChangedWithTheKeyboard() async throws {
        let host = Host()
        let blank = try picture()
        let window = window(PDFPane(
            title: "Plan.pdf", pageSizes: [CGSize(width: 612, height: 792)],
            passages: [Self.passage(1, 1, y: 0.1, "Scope"), Self.passage(1, 2, y: 0.3, "Fees")], leftOutIDs: [],
            loadPage: { number, _ in await MainActor.run { _ = host.loaded.insert(number) }; return blank },
            onOpenLink: { _ in }, onToggleLeaveOut: { host.toggled.append($0.id) }))
        defer { window.orderOut(nil) }
        try await until("the page is drawn") { host.loaded.contains(1) }
        try await until("the first passage is marked") {
            try? press(window, NSDownArrowFunctionKey, 125)
            try? press(window, 32, 49)
            return !host.toggled.isEmpty
        }
        // Down again and Space marks the second one, however many keys the
        // window took to become ready.
        try press(window, NSDownArrowFunctionKey, 125)
        try press(window, 32, 49)
        try await until("the second passage is marked") { host.toggled.last == "p1#2" }
    }

    @Test func aWebLinkOpensOnAClickAndNothingElseDoes() async throws {
        let host = Host()
        let whole = PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)
        let web = try #require(URL(string: "https://example.com/plan"))
        let page = try picture(links: [
            .init(area: whole, url: web),
            .init(area: whole, url: URL(fileURLWithPath: "/etc/hosts")),
            .init(area: whole, url: try #require(URL(string: "javascript:alert"))),
        ])
        #expect(page.links.map(\.url) == [web])
        let window = window(PDFPane(
            title: "Plan.pdf", pageSizes: [CGSize(width: 612, height: 792)], passages: [], leftOutIDs: [],
            loadPage: { number, _ in await MainActor.run { _ = host.loaded.insert(number) }; return page },
            onOpenLink: { host.opened.append($0) }, onToggleLeaveOut: { _ in }))
        defer { window.orderOut(nil) }
        try await until("the page is drawn") { host.loaded.contains(1) }
        #expect(host.opened.isEmpty, "never by itself")
        try await until("the link is opened") {
            try? click(window, CGPoint(x: 360, y: 380))
            return !host.opened.isEmpty
        }
        #expect(Set(host.opened) == [web])
    }

    // MARK: - Pictures to look at

    /// Set CONTEXT_SNAPSHOT_DIR to a folder outside the repo.
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// The page of `canvas/Pdf.dc.html`, as a PDF, through the real helper.
    @Test(.enabled(if: dir != nil)) func picturesOfThePane() async throws {
        let dir = try #require(Self.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-pane-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.statement(to: file)
        let document = try await DocumentRegistry.context.open(file)
        let helper = ReaderHelper()
        let sizes = try await helper.pageSizes(of: document)
        let fees = document.passagesForPerson.filter { $0.text.contains("fixed fee") }
        #expect(fees.count == 1)

        let host = Host()
        let window = window(PDFPane(
            title: "Statement of work.pdf", pageSizes: sizes, passages: document.passagesForPerson, leftOutIDs: Set(fees.map(\.id)),
            loadPage: { number, side in
                let picture = try await helper.picture(ofPage: number, in: document, longSide: side)
                await MainActor.run { _ = host.loaded.insert(number) }
                return picture
            }, onOpenLink: { _ in }, onToggleLeaveOut: { _ in }))
        defer { window.orderOut(nil) }
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: look)
            try await until("the page is drawn") { host.loaded.contains(1) }
            try await Task.sleep(for: .seconds(1))
            let view = try #require(window.contentView?.superview)
            view.layoutSubtreeIfNeeded()
            let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: picture)
            try #require(picture.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("pdf-pane-\(name).png"))
        }
    }

    private static func statement(to url: URL) throws {
        var page = CGRect(x: 0, y: 0, width: 560, height: 760)
        let context = try #require(CGContext(url as CFURL, mediaBox: &page, nil))
        func write(_ text: String, _ font: NSFont, top: CGFloat, height: CGFloat) {
            let style = NSMutableParagraphStyle()
            (style.minimumLineHeight, style.maximumLineHeight) = (height, height)
            NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style, .foregroundColor: NSColor(white: 0.14, alpha: 1)])
                .draw(with: CGRect(x: 52, y: 760 - top - 300, width: 456, height: 300), options: .usesLineFragmentOrigin)
        }
        for number in 1...9 {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let head = NSFont.systemFont(ofSize: 18, weight: .semibold), body = NSFont.systemFont(ofSize: 16)
            write("Statement of work", NSFont(name: "New York", size: 26) ?? .systemFont(ofSize: 26), top: 36, height: 34)
            write("Larkspur  ·  External and web application test, part \(number)", .systemFont(ofSize: 13), top: 74, height: 20)
            write("3. Access", head, top: 120, height: 27)
            write("Larkspur will provide one jump box in the DMZ and two standard user accounts by January 8.", body, top: 154, height: 26)
            write("4. Hours", head, top: 254, height: 27)
            write("Testing takes place between 8 PM and 6 AM Pacific. Payroll systems are out of scope.", body, top: 288, height: 26)
            write("5. Fees", head, top: 364, height: 27)
            write(number == 1 ? "The fixed fee and the payment schedule are set out in the table below and are due within 30 days of each invoice."
                : "See the first page.", body, top: 398, height: 26)
            write("6. Retest", head, top: 512, height: 27)
            write("One retest of high findings is included within 60 days of the final report.", body, top: 546, height: 26)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
    }
}
