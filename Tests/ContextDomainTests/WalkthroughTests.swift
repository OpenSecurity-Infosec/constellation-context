@testable import ContextDomain
import Foundation
import Testing

@Suite struct WalkthroughTests {
    private typealias Filter = Walkthrough.Filter

    @Test func aFilterIsOneComparison() throws {
        #expect(try Filter(parsing: "port = 443") == Filter(column: "port", comparison: .isEqual, value: "443"))
        #expect(try Filter(parsing: "port=443") == Filter(column: "port", comparison: .isEqual, value: "443"))
        #expect(try Filter(parsing: "  \"open ports\" > 5 ") == Filter(column: "open ports", comparison: .greaterThan, value: "5"))
        #expect(try Filter(parsing: "open ports < 5") == Filter(column: "open ports", comparison: .lessThan, value: "5"))
        #expect(try Filter(parsing: "name CONTAINS lk-") == Filter(column: "name", comparison: .contains, value: "lk-"))
        #expect(try Filter(parsing: "name contains a contains b").value == "a contains b")
        #expect(try Filter(parsing: "note = \"a = b; c\"").value == "a = b; c")
        #expect(try Filter(parsing: "\"a=b\" contains x").column == "a=b")
    }

    @Test(arguments: [
        "", "port", "= 443", "port =", "port >= 443", "port != 443", "port <> 1", "port = 1 OR 1 = 1", "port = 1 and x", "port = 1; DROP TABLE hosts",
        "\"port = 443", "name contains", "port = \"a\" or \"b\"", "SELECT * FROM hosts",
    ])
    func anythingElseIsRefused(_ text: String) { #expect(throws: Filter.Mistake.self) { try Filter(parsing: text) } }

    private func one(_ pane: Walkthrough.Pane) -> Walkthrough { Walkthrough(title: "T", steps: [.init(caption: "C", panes: [pane])]) }

    @Test func boundsAreChecked() throws {
        #expect(one(.init(path: "Files/a.png", point: .region(.init(x: 0.7, y: 0, width: 0.3, height: 1)))).problem == nil)
        #expect(one(.init(path: "Files/a.png", point: .region(.init(x: 0.8, y: 0, width: 0.3, height: 1)))).problem != nil)
        #expect(one(.init(path: "Files/a.png", point: .region(.init(x: .nan, y: 0, width: 0.3, height: 1)))).problem != nil)
        #expect(one(.init(path: "a.pdf", page: 0)).problem != nil && one(.init(path: "a.pdf", page: 1)).problem == nil)
        #expect(one(.init(path: "a.png", zoom: 9)).problem != nil && one(.init(path: "a.png", zoom: 0.5)).problem != nil)
        for path in ["", "/etc/passwd", "../a.png", "Files/../../a", "Files//a", ".context/a.json", "Files/.a", "a\0b"] {
            #expect(one(.init(path: path)).problem != nil, "\(path)")
        }
        let step = Walkthrough.Step(caption: "C", panes: [.init(path: "a.png")])
        #expect(Walkthrough(title: "T", steps: []).problem != nil && Walkthrough(title: " ", steps: [step]).problem != nil)
        #expect(Walkthrough(title: "T", steps: Array(repeating: step, count: 21)).problem != nil)
        #expect(Walkthrough(title: "T", steps: [.init(caption: "C", panes: Array(repeating: step.panes[0], count: 4))]).problem != nil)
        #expect(Walkthrough(title: "T", steps: [.init(caption: "", panes: step.panes)]).problem != nil)
    }

    @Test func aPayloadComesBackOnlyWhenItIsSound() throws {
        let good = ShowRequest.walkthrough(one(.init(path: "Files/hosts.csv", point: .row("a"), filter: .init(column: "p", comparison: .contains, value: "4"))))
        #expect(ShowRequest(payload: try JSONEncoder().encode(good)) == good)
        #expect(ShowRequest(payload: try JSONEncoder().encode(ShowRequest.original(path: "Files/a.png"))) == .original(path: "Files/a.png"))
        #expect(ShowRequest(payload: try JSONEncoder().encode(ShowRequest.original(path: "../a.png"))) == nil)
        #expect(ShowRequest(payload: try JSONEncoder().encode(ShowRequest.walkthrough(Walkthrough(title: "T", steps: [])))) == nil)
        #expect(ShowRequest(payload: Data("{}".utf8)) == nil)
    }

    @Test func whatPointsWhere() {
        let region = Walkthrough.Pane(path: "a", point: .region(.init(x: 0, y: 0, width: 1, height: 1)))
        #expect(region.mismatch(with: .image) == nil && region.mismatch(with: .pdf) == nil && region.mismatch(with: .board) != nil)
        let row = Walkthrough.Pane(path: "a", point: .row("1"))
        #expect(row.mismatch(with: .table) == nil && row.mismatch(with: .image) != nil)
        #expect(Walkthrough.Pane(path: "a").mismatch(with: .other) != nil && Walkthrough.Pane(path: "a").mismatch(with: .word) == nil)
    }
}
