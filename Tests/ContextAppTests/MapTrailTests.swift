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
            hop(1, ["b/Tools.md"], reader: "claude code", run: "r-2", at: 1),
            hop(2, ["b/Loop.md"], from: ["b/Tools.md"], link, reader: "claude code", run: "r-2", at: 2),
        ]
        let trails = MapTrail.all(log, in: Self.graph, now: Self.start)
        #expect(trails.map(\.reader.name) == ["Servitor", "Claude Code"], "the most recent first")
        #expect(Set(trails.map(\.reader.color)).count == 2)
        #expect(trails[1].sentence == "followed a link from Pop-up tools to Strategy loop")
        #expect(names(trails[1]) == ["0 Pop-up tools > Strategy loop"])
        #expect(Set(MapReader.all(["a", "b", "c", "claude code", "servitor"]).values.map(\.color)).count == 5)
        #expect(MapReader.all(["unknown"]).values.first?.name == "An AI without a name")
    }

    @Test func whatHasNoClearSourceStartsAnew() throws {
        let log = [hop(1, ["b/Loop.md"]), hop(2, ["b/Loop.md"]), hop(3, ["f/F-01.md"])]
        let trail = try #require(MapTrail.all(log, in: Self.graph, now: Self.start).first)
        #expect(trail.hops.isEmpty && trail.lights.count == 2, "no line that nobody took")
        #expect(trail.sentence == "opened 2 notes")
        let found = try #require(MapTrail.all([hop(1, ["f/F-01.md", "f/F-02.md"], LookupVia(kind: .search, value: "port"), action: "search")], in: Self.graph, now: Self.start).first)
        #expect(found.sentence == "searched “port” and found 2 notes")
        #expect(found.hops.isEmpty && found.lights.count == 2)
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

    @Test func itFadesWithAgeAndOnlyTheLatestRunCounts() throws {
        let at = Self.start
        #expect(MapTrail.strength(at, now: at) == 1 && MapTrail.strength(at, now: at.addingTimeInterval(119)) == 1)
        let ages = stride(from: 0.0, through: 9_000, by: 100).map { MapTrail.strength(at, now: at.addingTimeInterval($0)) }
        #expect(ages == ages.sorted(by: >) && ages.last == 0.4)
        let trail = try #require(MapTrail.all(session, in: Self.graph, now: at).first)
        #expect(trail.isLive(at: at.addingTimeInterval(20)) && !trail.isLive(at: at.addingTimeInterval(41)))
        let later = session + [hop(1, ["b/Loop.md"], run: "r-9", at: 500)]
        #expect(MapTrail.all(later, in: Self.graph, now: at).map(\.sentence) == ["opened Strategy loop"])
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
