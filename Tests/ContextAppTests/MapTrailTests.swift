import AppKit
@testable import ContextApp
import ContextIndex
import ContextStore
import Foundation
import Testing

/// The network and the ways through it, worked out without a window.
@Suite struct MapTrailTests {
    private static let start = Date(timeIntervalSince1970: 1_780_000_000)

    private static let items = [
        MapItem(path: "a/Kickoff.md", title: "Larkspur kickoff", tags: ["larkspur", "vpn"], links: ["Network"]),
        MapItem(path: "a/Network.md", title: "Larkspur network", tags: ["VPN", "finding"]),
        MapItem(path: "a/VPN portal.png", title: "VPN portal", tags: ["vpn"]),
        MapItem(path: "b/Loop.md", title: "Strategy loop", tags: ["servitor"]),
        MapItem(path: "b/Tools.md", title: "Pop-up tools", tags: ["servitor"], links: ["b/Loop", "Nowhere", "Tools"]),
    ] + (1...6).map { MapItem(path: "f/F-0\($0).md", title: "F-0\($0)", tags: ["finding"]) }
    private static let graph = MapGraph(items)

    private func hop(_ step: Int, _ to: [String], from: [String] = [], _ via: LookupVia? = nil, action: String = "read", reader: String = "servitor", run: String = "r-1", at: TimeInterval? = nil) -> LookupRecord {
        LookupRecord(at: Self.start.addingTimeInterval(at ?? Double(step)), reader: reader, run: run, step: step, from: from, via: via, to: to, action: action)
    }

    /// What Context logs for the session on the board.
    private var session: [LookupRecord] {
        let jump = LookupVia(kind: .search, value: "jump box"), vpn = LookupVia(kind: .tag, value: "vpn"), finding = LookupVia(kind: .tag, value: "finding")
        var log = [
            hop(1, ["a/Kickoff.md"], jump, action: "search"), hop(2, ["a/Kickoff.md"], jump),
            hop(3, ["a/VPN portal.png"], from: ["a/Kickoff.md"], vpn), hop(4, ["a/Network.md"], from: ["a/VPN portal.png"], vpn),
        ]
        var last = "a/Network.md"
        for n in 1...6 {
            log.append(hop(4 + n, ["f/F-0\(n).md"], from: [last], finding))
            last = "f/F-0\(n).md"
        }
        return log
    }

    private func names(_ trail: MapTrail) -> [String] {
        let nodes = Self.graph.nodes
        return trail.hops.map { "\($0.step) \(nodes[$0.from].name) > \(nodes[$0.to].name)\($0.isGroup ? " together" : "")" }
    }

    @Test func dotsAreNotesRingsAreTagsAndLinesAreReal() {
        let graph = Self.graph
        #expect(graph.nodes.filter { $0.kind == .tag }.map { "\($0.name) \($0.notes)" } == ["#finding 7", "#vpn 3", "#servitor 2", "#larkspur 1"])
        #expect(graph.noteCount == 11)
        #expect(graph.tagLines.count == 13)
        // A link to nothing and a link to itself are no lines.
        #expect(graph.links.map { "\(graph.nodes[$0.from].name) > \(graph.nodes[$0.to].name)" } == ["Larkspur kickoff > Larkspur network", "Pop-up tools > Strategy loop"])
        #expect(graph.note("a/VPN portal.png").map { graph.nodes[$0].name } == "VPN portal.png")
        #expect(graph.ring("#VPN") == graph.ring("vpn") && graph.ring("vpn") != nil)
    }

    @Test func theSameNotesAlwaysLieInTheSamePlaces() {
        let layout = MapLayout(Self.graph)
        #expect(layout == MapLayout(MapGraph(Self.items)))
        #expect(layout.places.count == Self.graph.nodes.count)
        #expect(layout.places.allSatisfy { abs($0.x) <= 2 * MapLayout.reach && abs($0.y) < 2 * MapLayout.reach && abs($0.z) < 2 * MapLayout.reach })
        #expect(Set(layout.places.map { "\($0)" }).count == layout.places.count, "no two in one place")
        #expect(MapLayout(MapGraph()).places.isEmpty)
        #expect(MapLayout(MapGraph([MapItem(path: "x.md", title: "x")])).places == [.zero])
    }

    /// A vault as large as the one on the board, tagged by `Notes/<tag>/`.
    private static let many = MapDesk.groups.flatMap { tag, count in
        (1...count).map { MapItem(path: "Notes/\(tag)/\(tag) \($0).md", title: "\(tag) \($0)", tags: $0 == 3 ? [tag, "finding"] : [tag]) }
    }

    /// Nothing moves on screen because of a note that is written.
    @Test @MainActor func whatIsThereStaysWhereItIsWhenNotesAreWritten() throws {
        func draw(_ scene: MapScene, _ camera: MapCamera = MapCamera()) -> MapFrame {
            MapPainter.draw(MapPicture(
                scene: scene, camera: camera, size: CGSize(width: 1180, height: 760), scale: 1,
                palette: .current(NSAppearance(named: .darkAqua) ?? .currentDrawing()), now: Self.start))
        }
        var items = Self.many, scene = MapScene(items: MapItems(items: items))
        func write(_ what: String, _ change: (inout [MapItem]) -> Void) {
            change(&items)
            items.sort { $0.path < $1.path }
            let next = MapScene(items: MapItems(items: items), after: scene)
            #expect(next.graph != scene.graph, "\(what)")
            for camera in [MapCamera(), MapCamera(turn: 1.3, tilt: -0.6)] {
                let before = draw(scene, camera), after = draw(next, camera)
                var moved = 0
                for (index, node) in scene.graph.nodes.enumerated() {
                    guard let now = node.kind == .tag ? next.graph.ring(node.key) : next.graph.note(node.key) else { continue }
                    if before.points[index] != after.points[now] { moved += 1 }
                }
                #expect(moved == 0, "\(what)")
                #expect(after.points.allSatisfy { $0.x >= 66 && $0.x <= 1053 && $0.y >= 76 && $0.y <= 613 }, "\(what)")
            }
            #expect(Set(next.layout.places.map { "\($0)" }).count == next.graph.nodes.count, "\(what): no two in one place")
            #expect(next.looks(like: MapScene(items: MapItems(items: items), after: next)), "\(what): the same again")
            scene = next
        }
        write("a note with a new tag") { $0.append(MapItem(path: "Scratch/Todo.md", title: "Todo", tags: ["errands"])) }
        write("another tag on a note") { $0[40].tags.append("vpn") }
        write("a new tag on notes that are there") { for index in [3, 50, 90] { $0[index].tags.append("urgent") } }
        write("one more note of a group") { $0.append(MapItem(path: "Notes/new.md", title: "New", tags: ["finding"])) }
        write("a first note without a tag") { $0.append(MapItem(path: "Loose/One.md", title: "One")) }
        write("many notes") { items in items += (0..<50).map { MapItem(path: "Import/\($0).md", title: "\($0)", tags: ["import"]) } }
        write("a tag and its notes go") { $0.removeAll { $0.tags.contains("recipes") } }

        // The new ring stands clear of the others, and near the notes it is about.
        let ring = try #require(scene.graph.ring("import")), at = draw(scene).points
        let others = scene.graph.nodes.indices.filter { scene.graph.nodes[$0].kind == .tag && $0 != ring }
        #expect(others.allSatisfy { hypot(at[$0].x - at[ring].x, at[$0].y - at[ring].y) > 25 })
        // One that has grown to twice its size is laid out anew.
        let grown = items + (0..<400).map { MapItem(path: "Zoo/\($0).md", title: "\($0)", tags: ["zoo"]) }
        #expect(MapScene(items: MapItems(items: grown), after: scene).layout == MapLayout(MapGraph(grown)))
    }

    /// Every pair of groups is looked at, so many folders must not be many groups.
    @Test func manyFoldersShareAFewGroups() {
        #expect(MapLayout.folders(of: ["a/b/1.md", "2.md", "a/3.md"]) == ["a/b", "", "a"])
        let nested = (0..<5_000).map { "Year \($0 % 9)/Month \($0 % 400)/\($0).md" }
        #expect(Set(MapLayout.folders(of: nested)) == Set((0..<9).map { "Year \($0)" }))
        let flat = (0..<10_000).map { "Folder \($0 % 2_000)/\($0).md" } + (0..<30).map { "Large/\($0).md" }
        let folders = Set(MapLayout.folders(of: flat))
        #expect(folders.count == MapLayout.mostFolders && folders.contains("Large"))
        let start = ContinuousClock.now
        let layout = MapLayout(MapGraph(flat.map { MapItem(path: $0, title: $0) }))
        print("MapPerf: 10,030 notes without a tag in 2,001 folders laid out in \(ContinuousClock.now - start)")
        #expect(layout.places.count == 10_030)
    }

    @Test func theLogBecomesAWayAndASentence() throws {
        let trail = try #require(MapTrail.all(session, in: Self.graph, now: Self.start).first)
        #expect(names(trail) == [
            "1 Larkspur kickoff > #vpn", "2 #vpn > VPN portal.png", "2 #vpn > Larkspur network",
            "2 Larkspur network > #finding",
        ] + (1...6).map { "3 #finding > F-0\($0) together" })
        #expect(trail.sentence == "searched “jump box”, followed #vpn and picked up 6 notes in #finding")
        #expect(trail.words.filter(\.isTag).map(\.text) == ["#vpn", "#finding"])
        #expect(trail.reader == MapReader(name: "Servitor", color: 0))
    }

    @Test func replayingALogGivesTheSameWay() throws {
        let once = MapTrail.all(session, in: Self.graph, now: Self.start)
        #expect(once == MapTrail.all(session, in: MapGraph(Self.items), now: Self.start))
        // Line by line, as it grows, ends the same as all at once.
        var last: [MapTrail] = []
        for count in 1...session.count { last = MapTrail.all(Array(session.prefix(count)), in: Self.graph, now: Self.start) }
        #expect(last == once)
    }

    @Test func aLinkIsFollowedAndEachReaderHasItsOwnColor() throws {
        let link = LookupVia(kind: .link, value: "Loop")
        let log = session + [
            hop(1, ["b/Tools.md"], reader: "claude code", run: "r-2", at: 11),
            hop(2, ["b/Loop.md"], from: ["b/Tools.md"], link, reader: "claude code", run: "r-2", at: 12),
        ]
        let trails = MapTrail.all(log, in: Self.graph, now: Self.start)
        #expect(trails.map(\.reader.name) == ["Claude Code", "Servitor"], "the last to begin comes first")
        #expect(Set(trails.map(\.reader.color)).count == 2)
        #expect(trails[0].sentence == "followed a link from Pop-up tools to Strategy loop")
        #expect(names(trails[0]) == ["0 Pop-up tools > Strategy loop"])
        #expect(Set(MapReader.all(["a", "b", "c", "claude code", "servitor"]).values.map(\.color)).count == 5)
        #expect(MapReader.all(["unknown"]).values.first?.name == "An AI without a name")
    }

    @Test func whatHasNoClearSourceStartsAnew() throws {
        let log = [hop(1, ["b/Loop.md"]), hop(2, ["b/Loop.md"]), hop(3, ["f/F-01.md"])]
        let trail = try #require(MapTrail.all(log, in: Self.graph, now: Self.start).first)
        #expect(trail.hops.isEmpty && trail.lights.count == 2, "no line that nobody took")
        #expect(trail.sentence == "opened 2 notes")
        #expect(trail.entry == Self.graph.note("f/F-01.md"), "it gives a sign of its own")
        let found = try #require(MapTrail.all([hop(1, ["f/F-01.md", "f/F-02.md"], LookupVia(kind: .search, value: "port"), action: "search")], in: Self.graph, now: Self.start).first)
        #expect(found.sentence == "searched “port” and found 2 notes")
        #expect(found.hops.isEmpty && found.lights.count == 2 && found.entry == nil)
    }

    /// The most common way of all: one search, and then several of its hits.
    @Test func whatASearchFoundIsReadFromOneToTheNext() throws {
        let port = LookupVia(kind: .search, value: "port"), paths = (1...5).map { "f/F-0\($0).md" }
        var log = [hop(1, paths, port, action: "search")] + paths.enumerated().map { hop($0.offset + 2, [$0.element], port) }
        let trail = try #require(MapTrail.all(log, in: Self.graph, now: Self.start).first)
        #expect(names(trail) == ["1 F-01 > F-02", "2 F-02 > F-03", "3 F-03 > F-04", "4 F-04 > F-05"])
        #expect(trail.sentence == "searched “port” and read 5 notes it found")
        #expect(trail.entry == nil && trail.lights.allSatisfy { !$0.isGroup }, "few enough to have names")
        // A tag of the last one goes on from there. No line goes past a note that is not on the map.
        log += [hop(7, ["a/Network.md"], from: ["f/F-05.md"], LookupVia(kind: .tag, value: "finding"))]
        #expect(MapTrail.all(log, in: Self.graph, now: Self.start).first.map(names)?.suffix(2) == ["5 F-05 > #finding", "6 #finding > Larkspur network"])
        let gap = [hop(1, paths, port, action: "search"), hop(2, [paths[0]], port), hop(3, ["new/Gone.md"], port), hop(4, [paths[1]], port), hop(5, [paths[2]], port)]
        #expect(MapTrail.all(gap, in: Self.graph, now: Self.start).first.map(names) == ["3 F-02 > F-03"])
    }

    @Test func aNoteReadTwiceIsOneNoteAndOneLine() throws {
        let finding = LookupVia(kind: .tag, value: "finding"), port = LookupVia(kind: .search, value: "port")
        let four = "f/F-04.md", two = "f/F-02.md"
        let log = [hop(1, [four])] + (2...5).map { $0 % 2 == 0 ? hop($0, [two], from: [four], finding) : hop($0, [four], from: [two], finding) }
        let trail = try #require(MapTrail.all(log, in: Self.graph, now: Self.start).first)
        #expect(trail.sentence == "opened F-04 and followed #finding")
        #expect(names(trail) == ["1 F-04 > #finding", "2 #finding > F-02"])
        #expect(trail.lights.count == 3)
        #expect(trail.lights.first?.at == Self.start.addingTimeInterval(5) && trail.hops.first?.at == Self.start.addingTimeInterval(5), "as bright as when it was read last")
        let again = [hop(1, [four, two], port, action: "search")] + (2...7).map { hop($0, [$0 % 2 == 0 ? four : two], port) }
        let back = try #require(MapTrail.all(again, in: Self.graph, now: Self.start).first)
        #expect(back.sentence == "searched “port” and read 2 notes it found")
        #expect(names(back) == ["1 F-04 > F-02"])
    }

    @Test func aTagIsWrittenAsOnItsRing() throws {
        let graph = MapGraph([MapItem(path: "A.md", title: "A", tags: ["VPN"]), MapItem(path: "B.md", title: "B", tags: ["VPN"])])
        let log = [hop(1, ["A.md"]), hop(2, ["B.md"], from: ["A.md"], LookupVia(kind: .tag, value: "vpn"))]
        #expect(MapTrail.all(log, in: graph, now: Self.start).first?.sentence == "opened A and followed #VPN")
    }

    /// Two sessions of one AI, side by side: neither takes the other's way.
    @Test func twoSessionsOfOneAIAreTwoWays() throws {
        let port = LookupVia(kind: .search, value: "port"), paths = (1...5).map { "f/F-0\($0).md" }
        let one = [hop(1, paths, port, action: "search", reader: "claude code", run: "r-1")]
            + paths.enumerated().map { hop($0.offset + 2, [$0.element], port, reader: "claude code", run: "r-1") }
        let two = hop(1, ["a/VPN portal.png"], reader: "claude code", run: "r-2", at: 7), more = hop(7, ["b/Loop.md"], reader: "claude code", run: "r-1", at: 8)
        let said = ["opened VPN portal.png", "searched “port” and read 5 notes it found"]
        #expect(MapTrail.all(one + [two], in: Self.graph, now: Self.start.addingTimeInterval(8)).map(\.sentence) == said)
        // The first goes on, and the lines stay in their places.
        let trails = MapTrail.all(one + [two, more], in: Self.graph, now: Self.start.addingTimeInterval(9))
        #expect(trails.map(\.sentence) == [said[0], said[1].replacingOccurrences(of: " and", with: ",") + " and opened Strategy loop"])
        #expect(Set(trails.map(\.reader.color)).count == 1)
        // The earlier ones go when they have faded, the last one stays for the day.
        #expect(MapTrail.all(one + [two], in: Self.graph, now: Self.start.addingTimeInterval(4_000)).map(\.sentence) == [said[0]])
        let crowd = (0..<9).map { hop(1, [paths[$0 % 5]], reader: "claude code", run: "s-\($0)", at: Double($0)) }
        #expect(MapTrail.all(crowd, in: Self.graph, now: Self.start.addingTimeInterval(9)).count == MapTrail.mostShown)
    }

    @Test func aLongRunSaysItsLastSteps() throws {
        var log: [LookupRecord] = []
        for n in 0..<40 {
            log.append(hop(2 * n + 1, ["b/Loop.md"], LookupVia(kind: .search, value: "q\(n)"), action: "search"))
            log.append(hop(2 * n + 2, ["b/Loop.md"], LookupVia(kind: .search, value: "q\(n)")))
        }
        let trail = try #require(MapTrail.all(log, in: Self.graph, now: Self.start).first)
        #expect(trail.sentence == "after 36 earlier steps searched “q36”, searched “q37”, searched “q38” and searched “q39”")
    }

    @Test func aNoteThatIsNotOnTheMapIsNamedByItsFileAndDrawsNothing() throws {
        let log = [hop(1, ["b/Tools.md"]), hop(2, ["new/Just made.md"], from: ["b/Tools.md"], LookupVia(kind: .link, value: "x")),
                   hop(3, ["f/F-01.md"], from: ["new/Just made.md"], LookupVia(kind: .tag, value: "nobody has it"))]
        let trail = try #require(MapTrail.all(log, in: Self.graph, now: Self.start).first)
        #expect(trail.hops.isEmpty)
        #expect(trail.sentence.contains("to Just made"))
    }

    @Test func itFadesWithAge() throws {
        let at = Self.start
        #expect(MapTrail.strength(at, now: at) == 1 && MapTrail.strength(at, now: at.addingTimeInterval(119)) == 1)
        let ages = stride(from: 0.0, through: 9_000, by: 100).map { MapTrail.strength(at, now: at.addingTimeInterval($0)) }
        #expect(ages == ages.sorted(by: >) && ages.last == 0.4)
        let trail = try #require(MapTrail.all(session, in: Self.graph, now: at).first)
        #expect(trail.isLive(at: at.addingTimeInterval(20)) && !trail.isLive(at: at.addingTimeInterval(41)))
        let later = session + [hop(1, ["b/Loop.md"], run: "r-9", at: 500)]
        #expect(MapTrail.all(later, in: Self.graph, now: at.addingTimeInterval(501)).map(\.sentence) == ["opened Strategy loop", trail.sentence])
        #expect(MapTrail.all(later, in: Self.graph, now: at.addingTimeInterval(4_200)).map(\.sentence) == ["opened Strategy loop"])
        // Yesterday's reader is gone when there is one of today, and stays when not.
        let day = at.addingTimeInterval(90_000)
        #expect(MapTrail.all(session, in: Self.graph, now: day).count == 1)
        #expect(MapTrail.all(session + [hop(1, ["b/Loop.md"], reader: "Codex", run: "r-3", at: 89_000)], in: Self.graph, now: day).map(\.reader.name) == ["Codex"])
    }

    /// However it is turned, everything is in the window, clear of the words.
    @Test @MainActor func everyNoteIsInTheWindowAtAnyAngle() {
        let scene = MapScene(items: MapItems(items: Self.items)), size = CGSize(width: 1180, height: 760)
        var picture = MapPicture(scene: scene, size: size, scale: 1, palette: .current(NSAppearance(named: .darkAqua) ?? .currentDrawing()), now: Self.start)
        for turn in stride(from: -3.0, through: 3, by: 0.5) {
            for tilt in [-1.1, 0, 1.1] {
                picture.camera = MapCamera(turn: turn, tilt: tilt)
                let points = MapPainter.draw(picture).points
                #expect(points.allSatisfy { $0.x >= 66 && $0.x <= 1053 && $0.y >= 76 && $0.y <= 613 }, "\(turn) \(tilt)")
            }
        }
        var camera = MapCamera()
        camera.drag(x: 0, y: 10_000)
        #expect(camera.tilt == MapCamera.mostTilt)
    }
}
