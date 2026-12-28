import AppKit
@testable import ContextApp
@testable import ContextAutomation
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import IOSurface
import SwiftUI
import Testing

/// The live map as the app has it: the real index, the real window, and an AI
/// that reads through the real tools. Made-up notes in a temporary vault.
@MainActor
final class MapDesk {
    let search: SearchDesk
    private(set) var controller: MapWindowController?
    var opened: [String] = []
    var vault: BaseVault { search.desk.vault }
    var view: MapView { map.view }
    var model: MapModel { map.model }
    private var map: MapWindowController {
        guard let controller else { fatalError("open it first") }
        return controller
    }
    /// The time the map goes by, held still: a busy Mac may need minutes for
    /// what a person sees at once.
    var now = Date()

    init(_ notes: [(path: String, text: String)] = []) throws {
        search = try SearchDesk("# Scratch\n")
        for note in notes { try search.write(note.path, note.text) }
    }

    func end() {
        controller?.window.close()
        search.close()
    }

    /// `line` is what it says when it can't show anything yet.
    func open(isStill: Bool = false, saying line: String? = nil, memory: MapMemory = MapMemory()) async {
        let model = MapModel(source: { [search] in
            search.index.reader.map { MapSource(reader: $0, vault: search.desk.vault) }
        }, memory: memory, clock: { [weak self] in self?.now ?? Date() })
        controller = MapWindowController(model: model, index: search.index, pause: .milliseconds(30)) { [weak self] in
            self?.opened.append($0)
            return true
        }
        view.reducesMotion = { isStill }
        // Other tests turn the look of the whole process for a while, and a
        // map is rightly drawn again for that. This one is about reading.
        view.palette = { MapPalette.current($0, theme: .navy) }
        controller?.window.appearance = NSAppearance(named: .darkAqua)
        controller?.window.makeKeyAndOrderFront(nil)
        if let line { return await until("it says why") { self.view.lines == [line] } }
        await until("it is drawn") { self.model.hasLoaded && self.model.notice != .reading && self.view.isSettled }
    }

    func until(_ what: String, _ condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(300)
        while !condition(), ContinuousClock.now < end {
            controller?.window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "\(what)")
    }

    /// Several looks at the log and the notes go by.
    func pass() async {
        for _ in 0..<5 { await model.refresh() }
        await until("it is drawn") { self.view.isSettled }
    }

    func ai(_ name: String) async -> Automation {
        let api = Automation(vault: vault, indexURL: search.support.appendingPathComponent("index.sqlite"))
        let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"\#(name)","version":"1"}}}"#
        _ = await MCP.respond(Data(hello.utf8), automation: api)
        return api
    }

    func read(_ api: Automation, _ paths: [String]) async throws {
        for path in paths { _ = try await api.call("read_note", arguments: ["path": .string(path)]) }
    }

    var names: [String] { model.scene.graph.nodes.map(\.name) }

    // MARK: Board 14

    nonisolated static let groups: [(tag: String, count: Int)] = [
        ("vpn", 19), ("finding", 23), ("larkspur", 21), ("phishing", 17), ("servitor", 20), ("reports", 16), ("homelab", 14), ("recipes", 12),
    ]

    /// About 150 notes, as someone has them who tags.
    static func board() -> [(path: String, text: String)] {
        var notes: [(String, String)] = []
        for (tag, count) in groups {
            for n in 1...count {
                var body = "Checked on Monday, nothing moved."
                if n % 4 == 1, n + 3 <= count { body += " See [[\(tag) \(n + 3)]]." }
                notes.append(("Notes/\(tag)/\(tag) \(n).md", "# \(tag.capitalized) \(n)\n\n\(body) #\(tag)\n"))
            }
        }
        // A few carry two tags, which joins the groups.
        for (path, tag) in [("vpn/vpn 3", "finding"), ("vpn/vpn 5", "larkspur"), ("finding/finding 2", "reports"), ("larkspur/larkspur 4", "phishing"),
                            ("larkspur/larkspur 7", "reports"), ("servitor/servitor 6", "finding"), ("servitor/servitor 3", "homelab"),
                            ("reports/reports 2", "homelab"), ("vpn/vpn 9", "servitor"), ("finding/finding 11", "homelab"), ("recipes/recipes 3", "phishing")] {
            if let index = notes.firstIndex(where: { $0.0 == "Notes/\(path).md" }) { notes[index].1 += "\nand #\(tag)\n" }
        }
        return notes + [
            ("Notes/Larkspur kickoff.md", "# Larkspur kickoff\n\nWho owns the jump box? #larkspur #vpn\n"),
            ("Notes/VPN portal.md", "# VPN portal\n\nStill on the old build. #vpn\n"),
            ("Notes/Larkspur network.md", "# Larkspur network\n\nTwo ways in. #vpn #finding\n"),
            ("Notes/Pop-up tools.md", "# Pop-up tools\n\nOne of them starts [[Strategy loop]]. #servitor\n"),
            ("Notes/Strategy loop.md", "# Strategy loop\n\nAsks every hour. #servitor\n"),
        ]
    }

    /// What the board shows being read.
    func readTheBoard() async throws {
        let claude = await ai("claude-code"), servitor = await ai("servitor")
        try await read(claude, ["Notes/Pop-up tools.md", "Notes/Strategy loop.md"])
        _ = try await servitor.call("search_context", arguments: ["query": .string("jump box")])
        try await read(servitor, ["Notes/Larkspur kickoff.md", "Notes/VPN portal.md", "Notes/Larkspur network.md"]
            + [4, 7, 10, 12, 16, 19].map { "Notes/finding/finding \($0).md" })
    }
}

@MainActor
@Suite(.serialized) struct MapWindowTests {
    @Test func theWindowMenuOpensOneMapOfThisVault() async throws {
        let search = try SearchDesk("# First\n\n#heron\n")
        defer { search.close() }
        await search.start()
        let item = try #require(search.controller.features.windowMenuItems.first { $0.id == MapFeature.menuID })
        #expect(item.title == "Live Map")
        item.run(search.controller)
        let window = search.controller.showLiveMap()
        defer { window.close() }
        let view = try #require(window.contentView as? MapView)
        #expect(await search.eventually { view.model.scene.graph.noteCount == 1 })
        #expect(view.model.scene.graph.ring("heron") != nil)
        // A press opens the note where notes open, and any other file in the Library.
        try search.write("Papers/Loose.md", "# Loose\n")
        #expect(await search.eventually { view.model.scene.graph.note("Papers/Loose.md") != nil })
        #expect(view.openNote("Papers/Loose.md"))
        #expect(search.controller.library.model?.text == "# Loose\n")
        #expect(!view.openNote("Papers/Not there.md"))
        window.close()
        #expect(!search.controller.features.windows.isOpen(MapFeature.menuID))
    }

    @Test func emptyAndUnreadVaultsSaySo() async throws {
        let desk = try MapDesk()
        defer { desk.end() }
        await desk.open(saying: "Context is still reading your notes. They show up here when it's done.")
        try FileManager.default.removeItem(at: desk.vault.scratch)
        await desk.search.start()
        await desk.until("nothing there") { desk.model.notice == .noNotes && desk.view.isSettled }
        #expect(desk.view.lines == ["There are no notes here yet. Write one, and it shows up as a dot."])
        try desk.search.write("Scratch/One.md", "# One\n")
        try desk.search.write("Scratch/Two.md", "# Two\n")
        await desk.until("two dots") { desk.model.scene.graph.noteCount == 2 && desk.view.isSettled }
        #expect(desk.view.lines == [
            "No AI has looked anything up yet. When one reads your notes through Context, its way lights up here.",
            "None of your notes has a tag or a link to another yet, so no lines join them.",
        ])
        #expect(desk.view.accessibilityValue() as? String == desk.view.lines.joined(separator: "\n"))
    }

    @Test func whatAnAIReadsLightsUpWhileItReadsAndThenIsStill() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        await desk.search.start()
        await desk.open()
        #expect(desk.model.trails.isEmpty && desk.view.moving == 0)

        // Nothing is read: nothing moves, and nothing is drawn again.
        let drawings = desk.view.drawings
        await desk.pass()
        desk.now += 3_600
        await desk.pass()
        desk.now -= 3_600
        await desk.pass()
        #expect(desk.view.drawings == drawings)

        try await desk.readTheBoard()
        await desk.until("both ways") { desk.model.trails.count == 2 && desk.model.trails.contains { $0.lights.count == 11 } && desk.view.isSettled }
        #expect(desk.view.lines == [
            "Servitor\u{2002}searched “jump box”, followed #vpn and picked up 6 notes in #finding",
            "Claude Code\u{2002}followed a link from Pop-up tools to Strategy loop",
        ])
        #expect(desk.view.moving == 11, "one light for each line: four and six, and one")
        #expect(desk.view.frameShown.labels.map { desk.names[$0.node] }.prefix(3).contains("Larkspur network"))
        #expect(!desk.view.frameShown.labels.contains { desk.names[$0.node].hasPrefix("Finding") }, "a group has no names")
        let children = desk.view.accessibilityChildren() ?? []
        let buttons = children.compactMap { $0 as? NSAccessibilityElement }
        #expect(buttons.count == 11)
        #expect(buttons.first?.accessibilityPerformPress() == true && desk.opened.count == 1)

        // Half a minute after the last look-up it is still, and stays to be seen.
        let last = try #require(desk.model.trails.first?.last)
        desk.now = last + 60
        await desk.until("still") { desk.view.moving == 0 && desk.view.isSettled }
        #expect(desk.model.trails.count == 2)
        let quiet = desk.view.drawings
        await desk.pass()
        #expect(desk.view.drawings == quiet)
        desk.now = last + 1_205
        await desk.pass()
        #expect(desk.view.drawings == quiet + 1, "it only fades")
        #expect(desk.view.lines.first?.hasSuffix("20 minutes ago") == true)
    }

    /// One search and then several of its hits, and beside it a second session
    /// of the same AI, with the real tools.
    @Test func aSearchAndItsHitsShowAWayAndLightOnIt() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        await desk.search.start()
        await desk.open()
        let one = await desk.ai("claude-code")
        let found = try await one.call("search_context", arguments: ["query": .string("Checked Monday finding")])
        let hits = (found.structuredContent?.objectValue?["results"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }.prefix(5)
        #expect(hits.count == 5)
        try await desk.read(one, Array(hits))
        await desk.until("a way") { desk.model.trails.first?.hops.count == 4 && desk.view.isSettled }
        #expect(desk.view.lines == ["Claude Code\u{2002}searched “Checked Monday finding” and read 5 notes it found"])
        #expect(desk.view.moving == 4, "one light for each line")

        try await desk.read(try await desk.ai("claude-code"), ["Notes/VPN portal.md"])
        await desk.until("both") { desk.model.trails.count == 2 && desk.view.isSettled }
        #expect(desk.view.lines.first == "Claude Code\u{2002}opened VPN portal" && desk.view.lines.count == 2)
        #expect(desk.view.frameShown.litNotes.count == 6)
        #expect(desk.view.moving == 5, "a note no line leads to has a ring of light")
    }

    /// The person writes while the map is open, and opens it again.
    @Test func writingANoteMovesNothing() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        await desk.search.start()
        let memory = MapMemory()
        await desk.open(memory: memory)
        func places() -> [String: CGPoint] {
            let frame = desk.view.frameShown
            return Dictionary(uniqueKeysWithValues: zip(frame.graph.nodes.map { "\($0.kind) \($0.key)" }, frame.points))
        }
        let before = places()
        func same() -> Bool { before.allSatisfy { places()[$0.key] == $0.value } }
        // A press while the new picture is not there yet opens what is seen.
        let changed = desk.model.onChange
        desk.model.onChange = {
            changed()
            let view = desk.view
            guard let note = view.frameShown.graph.note("Notes/Larkspur kickoff.md"), desk.opened.isEmpty else { return }
            guard let down = try? mouse(.leftMouseDown, view.frameShown.points[note], view), let up = try? mouse(.leftMouseUp, view.frameShown.points[note], view) else { return }
            #expect(view.frameShown.graph.nodes.count < desk.model.scene.graph.nodes.count)
            view.mouseDown(with: down)
            view.mouseUp(with: up)
        }
        try desk.search.write("Aardvark/Todo.md", "# Todo\n\nMilk. #errands\n")
        await desk.until("it is there") { desk.view.frameShown.graph.ring("errands") != nil && desk.view.isSettled }
        #expect(same() && places().count == before.count + 2)
        #expect(desk.opened == ["Notes/Larkspur kickoff.md"])
        try desk.search.write("Notes/homelab/homelab 5.md", "# Homelab 5\n\nMoved. #homelab #vpn\n")
        await desk.until("it has the tag") { desk.view.frameShown.graph.ring("vpn").map { desk.view.frameShown.graph.nodes[$0].notes } == 23 && desk.view.isSettled }
        #expect(same())
        desk.view.window?.close()
        await desk.open(memory: memory)
        #expect(same() && places().count == before.count + 2)
    }

    /// Without a graphics chip Core Graphics draws the network, and the same.
    @Test func bothWaysToDrawTheNetworkAgree() throws {
        let dark = try #require(NSAppearance(named: .darkAqua))
        let palette = MapPalette.current(dark)
        let strokes = [
            MapMetal.Stroke(from: SIMD2(10, 10), to: SIMD2(90, 40), half: 2, alpha: 0.8, isDot: 0),
            MapMetal.Stroke(from: SIMD2(50, 70), to: SIMD2(50, 70), half: 8, alpha: 1, isDot: 1),
        ]
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        func image() throws -> (IOSurface, CGContext) {
            let image = try #require(IOSurface(properties: [.width: 200, .height: 200, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]))
            let context = try #require(CGContext(
                data: image.baseAddress, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: image.bytesPerRow, space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.setFillColor(palette.sky)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            context.translateBy(x: 0, y: 200)
            context.scaleBy(x: 2, y: -2)
            context.setLineCap(.round)
            return (image, context)
        }
        let (one, slow) = try image(), (two, _) = try image()
        MapPainter.draw(strokes, slow, palette)
        slow.flush()
        let metal = try #require(MapMetal.shared, "this Mac has a graphics chip")
        #expect(metal.draw(strokes, into: two, scale: 2, palette: palette))
        func pixel(_ image: IOSurface, _ x: Int, _ y: Int) -> [Int] {
            (0..<4).map { Int((image.baseAddress + y * image.bytesPerRow + x * 4 + $0).load(as: UInt8.self)) }
        }
        // The sky, the middle of the line, the middle of the dot, just outside it.
        for (x, y) in [(5, 195), (100, 50), (100, 140), (100, 160)] {
            #expect(zip(pixel(one, x, y), pixel(two, x, y)).allSatisfy { abs($0 - $1) <= 3 }, "\(x) \(y): \(pixel(one, x, y)) \(pixel(two, x, y))")
        }
        #expect(pixel(two, 100, 140) != pixel(two, 5, 195) && pixel(two, 100, 50) != pixel(two, 5, 195))
    }

    /// The light is a layer of its own, and must lie on the line beneath it.
    @Test func theLightRunsOnTheWay() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        await desk.search.start()
        try await desk.readTheBoard()
        await desk.open()
        let lights = (desk.view.pulses.sublayers ?? []).compactMap { $0 as? CAShapeLayer }
        #expect(lights.count == 11)
        for light in lights {
            light.removeAllAnimations()
            // The whole way: a layer measures a part of a curve its own way.
            (light.opacity, light.strokeStart, light.strokeEnd) = (1, 0, 1)
        }
        let picture = try windowPicture(try #require(desk.view.window))
        let frame = desk.view.frameShown
        // What is lit, and its name, lie over the light.
        let lit = Set(desk.view.model.trails.flatMap(\.lights).map(\.node)).map { frame.points[$0] }
        var checked = 0
        for pulse in frame.pulses {
            let middle = Path(pulse.path).trimmedPath(from: 0.49, to: 0.51).boundingRect
            guard !lit.contains(where: { hypot($0.x - middle.midX, $0.y - middle.midY) < 24 }), !frame.labels.contains(where: { $0.box.insetBy(dx: -8, dy: -8).intersects(middle) })
            else { continue }
            checked += 1
            // The light is two points wide, so one of the pixels here is all white.
            let near = (-1...1).flatMap { x in (-1...1).compactMap { y in picture.colorAt(x: Int(middle.midX) + x, y: Int(middle.midY) + y) } }
            let white = near.map { min($0.redComponent, $0.greenComponent, $0.blueComponent) }.max() ?? 0
            #expect(white > 0.8, "\(middle)")
        }
        #expect(checked >= 2)
    }

    @Test func reduceMotionStopsTheLight() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        await desk.search.start()
        try await desk.readTheBoard()
        await desk.open(isStill: true)
        #expect(desk.model.isLive && desk.model.trails.count == 2)
        #expect(desk.view.moving == 0)
        desk.view.reducesMotion = { false }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        await desk.until("it moves again") { desk.view.moving == 11 }
    }

    @Test func aPrivateNoteIsNeverThereAndOneMadePrivateGoes() async throws {
        let desk = try MapDesk([
            ("Scratch/Open.md", "# Open\n\nsee [[Hidden heron]] and [[Turncoat]] #marsh\n"),
            ("Scratch/Hidden heron.md", "# Hidden heron\n\n#private #marsh #egret\n"),
            ("Scratch/Turncoat.md", "# Turncoat\n\n#marsh #bittern\n"),
        ])
        defer { desk.end() }
        await desk.search.start()
        let api = await desk.ai("servitor")
        _ = try? await api.call("read_note", arguments: ["path": .string("Scratch/Hidden heron.md")])
        try await desk.read(api, ["Scratch/Open.md", "Scratch/Turncoat.md"])
        // A line someone else wrote into the log doesn't bring it back either.
        LookupLog(vault: desk.vault).append(LookupRecord(at: Date(), reader: "servitor", run: "x", step: 1, to: ["Scratch/Hidden heron.md"], action: "read"))
        await desk.open()
        await desk.until("a way") { desk.model.trails.first?.lights.count == 2 && desk.view.isSettled }
        func all() -> String { (desk.names + desk.view.lines + desk.model.scene.graph.nodes.map(\.key)).joined(separator: "\n").lowercased() }
        #expect(all().contains("turncoat"))
        #expect(!all().contains("heron") && !all().contains("egret"))
        #expect(desk.model.scene.graph.ring("marsh").map { desk.model.scene.graph.nodes[$0].notes } == 2, "it isn't counted")

        try desk.search.write("Scratch/Turncoat.md", "# Turncoat\n\n#marsh #bittern #private\n")
        await desk.until("it is gone") { desk.model.scene.graph.note("Scratch/Turncoat.md") == nil && !all().contains("turncoat") && desk.view.isSettled }
        #expect(!all().contains("bittern"))
        #expect(desk.view.frameShown.points.count == desk.model.scene.graph.nodes.count)
    }

    @Test func anotherVaultShowsNothingOfTheOneBefore() async throws {
        let one = try MapDesk([("Scratch/Heron.md", "# Heron\n\n#marsh\n")]), two = try MapDesk([("Scratch/Reed.md", "# Reed\n\n#pond\n")])
        defer { one.end(); two.end() }
        await one.search.start()
        try await one.read(await one.ai("servitor"), ["Scratch/Heron.md"])
        var now = one
        let model = MapModel(source: { now.search.index.reader.map { MapSource(reader: $0, vault: now.vault) } })
        await model.refresh()
        #expect(model.trails.count == 1 && model.scene.graph.ring("marsh") != nil)
        // The index of the other vault isn't there yet.
        now = two
        await model.refresh()
        #expect(model.scene.graph.noteCount == 0 && model.trails.isEmpty)
        await two.search.start()
        #expect(await two.search.eventually {
            await model.refresh()
            return model.scene.graph.ring("pond") != nil
        })
        #expect(model.scene.graph.ring("marsh") == nil && model.trails.isEmpty)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ view: MapView) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test func itTurnsWhenDraggedAndAPressOpensTheNote() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        await desk.search.start()
        await desk.open()
        let view = desk.view, before = view.frameShown.points
        view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 400, y: 300), view))
        for x in stride(from: 410.0, through: 640, by: 10) { view.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: x, y: 330), view)) }
        view.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 640, y: 330), view))
        #expect(abs(view.camera.turn - 1.12) < 0.001 && abs(view.camera.tilt - (0.2 + 30.0 / 280)) < 0.001)
        #expect(desk.opened.isEmpty, "a drag opens nothing")
        await desk.until("it is turned") { view.isSettled && view.frameShown.points != before }

        let note = try #require(desk.model.scene.graph.note("Notes/Larkspur kickoff.md"))
        let place = view.frameShown.points[note]
        view.mouseDown(with: try mouse(.leftMouseDown, place, view))
        view.mouseUp(with: try mouse(.leftMouseUp, place, view))
        #expect(desk.opened == ["Notes/Larkspur kickoff.md"])
        // The arrow keys turn it as well.
        let turn = view.camera.turn
        let arrow = String(UnicodeScalar(UInt16(NSRightArrowFunctionKey)).map(Character.init) ?? " ")
        view.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 124)))
        #expect(view.camera.turn > turn)
    }

    /// 10,000 notes, from the click to the finished map. Counted in time on the
    /// processor between two turns of the main thread, so that other programs
    /// and tests that wait do not count. Tests of this process that work do:
    /// beside many of them the thread has under a hundred turns, not tens of
    /// thousands, and what is counted is theirs. Then only the steps of the
    /// drag are held to the limit, which are timed one by one.
    @Test func tenThousandNotesLeaveTheMainThreadFree() async throws {
        let words = String(repeating: "alpha bravo charlie delta echo foxtrot\n", count: 5)
        let desk = try MapDesk((0..<10_000).map { n in
            ("Notes/\(n % 40)/Note \(n).md", "# Note \(n)\n\n\(words)See [[Note \((n * 7 + 1) % 10_000)]]. #topic\(n % 90)\(n % 3 == 0 ? " #area\(n % 12)" : "")\n")
        })
        defer { desk.end() }
        await desk.search.start()
        let api = await desk.ai("servitor")
        try await desk.read(api, ["Notes/1/Note 1.md", "Notes/8/Note 8.md", "Notes/17/Note 57.md"])

        var (longest, isDone, turns) = (0.0, false, 0)
        let watch = Task {
            var last = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            while !isDone {
                await Task.yield()
                let now = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                longest = max(longest, Double(now - last) / 1e6)
                last = now
                turns += 1
            }
        }
        let start = ContinuousClock.now
        await desk.open()
        await desk.until("all of it") { desk.model.scene.graph.noteCount == 10_001 && desk.model.trails.count == 1 && desk.view.isSettled }
        let opening = longest, took = ContinuousClock.now - start
        longest = 0
        // And while it is dragged.
        let drawn = desk.view.drawings
        desk.view.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 100, y: 700), desk.view))
        var slowest = 0.0
        for step in 1...60 {
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            desk.view.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 100 + step * 5, y: 700), desk.view))
            desk.view.window?.displayIfNeeded()
            CATransaction.flush()
            slowest = max(slowest, Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
            try await Task.sleep(for: .milliseconds(10))
        }
        let followed = desk.view.drawings - drawn
        desk.view.mouseUp(with: try mouse(.leftMouseUp, CGPoint(x: 400, y: 700), desk.view))
        await desk.until("turned") { desk.view.isSettled }
        isDone = true
        await watch.value
        print(String(format: "MapPerf: 10,001 notes, %d lines: opened in %@, main thread held %.1f ms at most, %.1f ms while dragged, %.1f ms for a step of it, %d pictures of the drag, %d turns",
                     desk.model.scene.graph.tagLines.count + desk.model.scene.graph.links.count, "\(took)", opening, longest, slowest, followed, turns))
        #expect(slowest < 50)
        if turns > 5_000 { #expect(opening < 50 && longest < 50) }
        if let reader = desk.search.index.reader {
            let one = ContinuousClock.now
            let items = try await reader.mapItems()
            let two = ContinuousClock.now
            let scene = MapScene(items: items)
            let three = ContinuousClock.now
            let palette = MapPalette.current(desk.view.effectiveAppearance)
            var spent: [String] = []
            for scale in [2.0, 1] {
                let four = ContinuousClock.now
                _ = MapPainter.draw(MapPicture(scene: scene, size: CGSize(width: 1180, height: 760), scale: scale, palette: palette, now: Date()))
                spent.append("\(ContinuousClock.now - four)")
            }
            print("MapPerf: reading \(two - one), laying out \(three - two), drawing at 2x and 1x \(spent)")
        }
        #expect(desk.model.scene.graph.links.count > 9_000)
        if boardPicturesEnabled, let window = desk.view.window {
            desk.view.turn(to: MapCamera())
            await desk.until("turned back") { desk.view.isSettled }
            try boardPicture(window, 143)
        }
    }

    // MARK: - Pictures

    @Test(.enabled(if: boardPicturesEnabled)) func board14LiveMap() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        try FileManager.default.removeItem(at: desk.vault.scratch)
        await desk.search.start()
        await desk.open()
        try boardPicture(try #require(desk.view.window), 141) // nothing looked up yet
        try await desk.readTheBoard()
        await desk.until("both ways") { desk.model.trails.count == 2 && desk.model.trails.contains { $0.lights.count == 11 } && desk.view.isSettled }
        // A picture of the window doesn't have what moves in it, so the lights
        // are held where they are at one moment.
        hold(desk.view, at: 1.9)
        try boardPicture(try #require(desk.view.window), 14)
        desk.view.turn(to: MapCamera(turn: 0.9, tilt: 0.5))
        desk.now += 3_000
        await desk.until("turned and faded") { desk.view.isSettled && desk.view.moving == 0 }
        try boardPicture(try #require(desk.view.window), 144)
    }

    /// Each light as its own animation has it, so long after a round began.
    private func hold(_ view: MapView, at time: Double) {
        for case let layer as CAShapeLayer in view.pulses.sublayers ?? [] {
            guard let group = layer.animation(forKey: "run") as? CAAnimationGroup else { continue }
            let begin = group.beginTime.truncatingRemainder(dividingBy: MapView.round), now = max(time - begin, 0) / MapView.round
            func value(_ key: String) -> CGFloat {
                guard let steps = group.animations?.compactMap({ $0 as? CAKeyframeAnimation }).first(where: { $0.keyPath == key }),
                      let values = steps.values as? [Double], let times = steps.keyTimes?.map(\.doubleValue) else { return 0 }
                let next = times.firstIndex { $0 > now } ?? times.count - 1
                let part = (now - times[next - 1]) / (times[next] - times[next - 1])
                return steps.calculationMode == .discrete ? values[next - 1] : values[next - 1] + part * (values[next] - values[next - 1])
            }
            let looks = (value("strokeStart"), value("strokeEnd"), time >= begin ? Float(value("opacity")) : 0)
            layer.removeAllAnimations()
            (layer.strokeStart, layer.strokeEnd, layer.opacity) = looks
        }
    }

    /// One search and its hits, and two sessions side by side.
    @Test(.enabled(if: boardPicturesEnabled)) func pictureOfASearch() async throws {
        let desk = try MapDesk(MapDesk.board())
        defer { desk.end() }
        try FileManager.default.removeItem(at: desk.vault.scratch)
        await desk.search.start()
        let one = await desk.ai("claude-code")
        let found = try await one.call("search_context", arguments: ["query": .string("Monday nothing moved")])
        let hits = (found.structuredContent?.objectValue?["results"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }
        try await desk.read(one, Array(hits.prefix(5)))
        try await desk.read(try await desk.ai("claude-code"), ["Notes/VPN portal.md"])
        await desk.open()
        await desk.until("both") { desk.model.trails.count == 2 && desk.view.isSettled }
        hold(desk.view, at: 2.6)
        try boardPicture(try #require(desk.view.window), 145)
    }

    @Test(.enabled(if: boardPicturesEnabled)) func pictureOfAnEmptyVault() async throws {
        let desk = try MapDesk()
        defer { desk.end() }
        try FileManager.default.removeItem(at: desk.vault.scratch)
        await desk.search.start()
        await desk.open()
        try boardPicture(try #require(desk.view.window), 142)
    }
}
