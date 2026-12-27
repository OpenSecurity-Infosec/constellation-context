import ContextDomain
import ContextVault
import Foundation
import Testing
@testable import ContextIndex

/// A table whose rows are notes.
@Suite struct NoteRowsTests {
    private func note(_ props: [String: String], tags: [String] = [], body: String = "body\n") -> String {
        var text = "---\n"
        for key in props.keys.sorted() { text += "\(key): \(props[key] ?? "")\n" }
        if !tags.isEmpty { text += "tags:\n" + tags.map { "  - \($0)\n" }.joined() }
        return text + "---\n" + body
    }

    /// The five findings of the board, and a note elsewhere.
    private func findings() throws -> TempVault {
        let vault = try TempVault()
        let rows: [(String, String, String, String, String)] = [
            ("Password reset link never expires", "High", "Open", "Matt", "2026-01-22"),
            ("VPN portal shows its version", "Medium", "Open", "Matt", "2026-01-25"),
            ("Admin page reachable from guest Wi-Fi", "High", "Retest", "Ada", "2026-02-03"),
            ("Session survives sign-out", "Medium", "Open", "Ada", "2026-01-09"),
            ("Verbose error on login", "Low", "Fixed", "Matt", ""),
        ]
        for (index, row) in rows.enumerated() {
            var props = ["severity": row.1, "status": row.2, "owner": row.3, "cost": "\([12, 3, 40, 7, 100][index])"]
            if !row.4.isEmpty { props["due"] = row.4 }
            try vault.write("Findings/\(row.0).md", note(props, tags: ["finding", index == 0 ? "client/larkspur" : "web"], body: "See [[Larkspur kickoff]]\n"))
        }
        try vault.write("Other/Not a finding.md", note(["severity": "High", "status": "Open"], tags: ["misc"]))
        return vault
    }

    private func names(_ page: NoteRowsPage) -> [String] { page.rows.map(\.name) }

    @Test func rowsCarryTheCellsOfTheColumnsAsked() async throws {
        let vault = try findings()
        let (_, reader) = try await vault.built()
        let page = try await reader.rows(
            NoteRowQuery(folder: "Findings", columns: ["file.name", "Severity", "note.status", "owner", "due", "tags"], sort: [NoteRowSort(key: "file.name")]),
            includePrivate: true)
        #expect(page.total == 5)
        #expect(!page.isTruncated)
        #expect(names(page) == [
            "Admin page reachable from guest Wi-Fi", "Password reset link never expires", "Session survives sign-out",
            "Verbose error on login", "VPN portal shows its version",
        ])
        let first = try #require(page.rows.first)
        #expect(first.path == "Findings/Admin page reachable from guest Wi-Fi.md")
        #expect(first.cell("file.name") == "Admin page reachable from guest Wi-Fi")
        #expect(first.cell("Severity") == "High")
        #expect(first.cell("note.status") == "Retest")
        #expect(first.cell("owner") == "Ada")
        #expect(first.cell("due") == "2026-02-03")
        #expect(first.cell("tags") == "finding, web")
        // No value is no text, not a placeholder.
        #expect(page.rows.first { $0.name == "Verbose error on login" }?.cell("due") == "")
    }

    /// The cells are what the files say, read by a second program: the
    /// front matter reader of the vault module, one note at a time.
    @Test func cellsAgreeWithTheFiles() async throws {
        let vault = try TempVault()
        for index in 0..<60 {
            try vault.write(
                "Many/n\(index).md",
                note(["status": ["Open", "Fixed", "Retest"][index % 3], "cost": "\(index * 7 % 50)", "owner": "Owner \(index % 4)"], tags: ["t\(index % 5)"]))
        }
        let (_, reader) = try await vault.built()
        let page = try await reader.rows(NoteRowQuery(columns: ["status", "cost", "owner", "tag"], limit: 200), includePrivate: true)
        #expect(page.rows.count == 60)
        for row in page.rows {
            let document = MarkdownDocument(parsing: try String(contentsOf: vault.url(row.path), encoding: .utf8))
            #expect(row.cell("status") == document.value(for: "status"))
            #expect(row.cell("cost") == document.value(for: "cost"))
            #expect(row.cell("owner") == document.value(for: "owner"))
            #expect(row.values["tag"] == document.list(for: "tags"))
        }
    }

    @Test func filtersTestTextNumbersTagsAndFolders() async throws {
        let vault = try findings()
        let (_, reader) = try await vault.built()
        func names(_ filter: NoteRowFilter?, folder: String? = nil) async throws -> [String] {
            let page = try await reader.rows(NoteRowQuery(folder: folder, filter: filter, columns: [], sort: [NoteRowSort(key: "file.name")]), includePrivate: true)
            return page.rows.map(\.name)
        }
        let open = NoteRowFilter.test(key: "status", op: .equals, value: "open")
        #expect(try await names(open, folder: "Findings").count == 3)
        #expect(try await names(open).count == 4)
        #expect(try await names(.test(key: "status", op: .notEquals, value: "Open"), folder: "Findings") == ["Admin page reachable from guest Wi-Fi", "Verbose error on login"])
        #expect(try await names(.test(key: "file.name", op: .contains, value: "SIGN-OUT")) == ["Session survives sign-out"])
        #expect(try await names(.all([open, .test(key: "owner", op: .equals, value: "Ada")])) == ["Session survives sign-out"])
        #expect(try await names(.any([.test(key: "owner", op: .equals, value: "Ada"), .test(key: "severity", op: .equals, value: "low")]), folder: "Findings").count == 3)
        #expect(try await names(.nor([open]), folder: "Findings").count == 2)
        // Numbers are numbers: 100 and 40 are over 12.
        #expect(try await names(.test(key: "cost", op: .greater, value: "12"), folder: "Findings") == ["Admin page reachable from guest Wi-Fi", "Verbose error on login"])
        #expect(try await names(.test(key: "cost", op: .lessOrEqual, value: "7"), folder: "Findings") == ["Session survives sign-out", "VPN portal shows its version"])
        // Dates in the form Obsidian writes sort as words.
        #expect(try await names(.test(key: "due", op: .less, value: "2026-01-23"), folder: "Findings") == ["Password reset link never expires", "Session survives sign-out"])
        #expect(try await names(.test(key: "due", op: .isEmpty, value: ""), folder: "Findings") == ["Verbose error on login"])
        #expect(try await names(.test(key: "due", op: .isNotEmpty, value: ""), folder: "Findings").count == 4)
        // A tag also matches the tags nested in it.
        #expect(try await names(.test(key: "", op: .hasTag, value: "#client")) == ["Password reset link never expires"])
        #expect(try await names(.test(key: "", op: .hasTag, value: "finding")).count == 5)
        #expect(try await names(.test(key: "", op: .inFolder, value: "Other")) == ["Not a finding"])
        #expect(try await names(nil, folder: "Findings/").count == 5)
        #expect(try await names(nil, folder: "Find").isEmpty)
        // A folder name with % or _ is no pattern.
        #expect(try await names(nil, folder: "F_ndings").isEmpty)
        #expect(try await names(nil, folder: "%").isEmpty)
    }

    @Test func sortsByNumberThenWordWithEmptyLastEitherWay() async throws {
        let vault = try findings()
        let (_, reader) = try await vault.built()
        func order(_ sort: [NoteRowSort]) async throws -> [String] {
            try await reader.rows(NoteRowQuery(folder: "Findings", columns: [], sort: sort), includePrivate: true).rows.map(\.name)
        }
        let byCost = ["VPN portal shows its version", "Session survives sign-out", "Password reset link never expires", "Admin page reachable from guest Wi-Fi", "Verbose error on login"]
        #expect(try await order([NoteRowSort(key: "cost")]) == byCost)
        #expect(try await order([NoteRowSort(key: "cost", descending: true)]) == byCost.reversed())
        let byDue = ["Session survives sign-out", "Password reset link never expires", "VPN portal shows its version", "Admin page reachable from guest Wi-Fi", "Verbose error on login"]
        #expect(try await order([NoteRowSort(key: "due")]) == byDue)
        #expect(try await order([NoteRowSort(key: "due", descending: true)]) == ["Admin page reachable from guest Wi-Fi", "VPN portal shows its version", "Password reset link never expires", "Session survives sign-out", "Verbose error on login"])
        // Two keys: owner, then status from A to Z. The same in both: by name.
        #expect(try await order([NoteRowSort(key: "owner"), NoteRowSort(key: "status")]) == [
            "Session survives sign-out", "Admin page reachable from guest Wi-Fi", "Verbose error on login",
            "Password reset link never expires", "VPN portal shows its version",
        ])
    }

    @Test func pagesKeepTheTotalAndTheCapSaysSo() async throws {
        let vault = try findings()
        let (_, reader) = try await vault.built()
        let sort = [NoteRowSort(key: "file.name")]
        let all = try await reader.rows(NoteRowQuery(folder: "Findings", columns: [], sort: sort), includePrivate: true).rows.map(\.name)
        var seen: [String] = []
        for offset in stride(from: 0, to: 5, by: 2) {
            let page = try await reader.rows(NoteRowQuery(folder: "Findings", columns: [], sort: sort, offset: offset, limit: 2), includePrivate: true)
            #expect(page.total == 5)
            seen += page.rows.map(\.name)
        }
        #expect(seen == all)
        let whole = try await reader.rows(NoteRowQuery(folder: "Findings", columns: [], sort: sort, offset: 2, limit: 2), includePrivate: true, inOnePage: true)
        #expect(whole.rows.map(\.name) == all && !whole.isTruncated)
        #expect(try await reader.rows(NoteRowQuery(columns: [], offset: 99), includePrivate: true).rows.isEmpty)
        #expect(try await reader.rows(NoteRowQuery(columns: [], offset: -3, limit: -1), includePrivate: true).rows.isEmpty)

        // More notes than the scan holds: the page says rows may be missing.
        let capped = try await reader.rows(NoteRowQuery(columns: [], scanLimit: 3), includePrivate: true)
        #expect(capped.isTruncated)
        #expect(capped.total == 3)
        #expect(try await reader.rows(NoteRowQuery(columns: [], scanLimit: 0), includePrivate: true).rows.isEmpty)
        let exact = try await reader.rows(NoteRowQuery(columns: [], scanLimit: 6), includePrivate: true)
        #expect(exact.total == 6)
    }

    @Test func aBaseFileIsAQuery() async throws {
        let vault = try findings()
        let (_, reader) = try await vault.built()
        let base = BaseFile(parsing: """
        filters:
          and:
            - file.inFolder("Findings")
            - 'status != "Fixed"'
            - file.hasTag("finding")
            - cost >= 5
            - file.ext == "md"
            - someFunction(owner)
        views:
          - type: table
            name: Open
            order:
              - file.name
              - severity
              - cost
            sort:
              - property: cost
                direction: DESC
            limit: 2
        """)
        let query = NoteRowQuery(base: base)
        #expect(query.columns == ["file.name", "severity", "cost"])
        #expect(query.unsupported == ["someFunction(owner)"])
        let page = try await reader.rows(query, includePrivate: true)
        // Costs 40, 12 and 7 pass; 3 is too low and 100 is Fixed. The view shows two.
        #expect(names(page) == ["Admin page reachable from guest Wi-Fi", "Password reset link never expires"])
        #expect(page.total == 3)
        #expect(page.unsupported == ["someFunction(owner)"])
        #expect(page.rows[0].cell("cost") == "40")
        // A view with nothing in it asks for names.
        #expect(NoteRowQuery(base: BaseFile(parsing: "")).columns == ["file.name"])
        // Expressions it can't run are said so, never guessed at.
        for lost in [
            "a.b(c) && d", "status == \"Open\" && owner == \"Ada\"", "file.hasTag(\"a\") || file.hasTag(\"b\")",
            "owner.contains(\"a\") || owner.contains(\"b\")", "formula.x.isEmpty()", "formula.x.contains(\"a\")", "this.owner == \"Ada\"",
            "file.size > 100", "note.a.b == 1", "cost - paid > 3",
        ] {
            #expect(NoteRowQuery.expression(lost) == nil, "\(lost)")
        }
        #expect(NoteRowQuery.expression("file.name != \"a\"") == .test(key: "file.name", op: .notEquals, value: "a"))
        #expect(NoteRowQuery.expression(#"owner == "a \"b\" c""#) == .test(key: "owner", op: .equals, value: "a \"b\" c"))
        #expect(NoteRowQuery.expression("due-date == 'x'") == .test(key: "due-date", op: .equals, value: "x"))
        #expect(NoteRowQuery.expression("note.status == \"x\"") == .test(key: "note.status", op: .equals, value: "x"))
        #expect(NoteRowQuery.expression("file.hasTag(\"a\", \"b\")") == .any([.test(key: "", op: .hasTag, value: "a"), .test(key: "", op: .hasTag, value: "b")]))
        #expect(NoteRowQuery.expression("!owner.isEmpty()") == .test(key: "owner", op: .isNotEmpty, value: ""))
        #expect(NoteRowQuery.expression("owner.contains(\"a, b\")") == .test(key: "owner", op: .contains, value: "a, b"))
    }

    // MARK: Private notes

    /// A secret in a note that is private, one with a tag the person keeps from
    /// AIs, and one that is only about to become private.
    private func withSecrets() async throws -> (TempVault, IndexReader) {
        let vault = try TempVault()
        try vault.write("T/public.md", note(["status": "Open", "owner": "Ada"]))
        try vault.write("T/private.md", "---\nstatus: Open\nowner: SECRETOWNER\nprivate: true\n---\nbody\n")
        try vault.write("T/tagged.md", "---\nstatus: Open\nowner: SECRETOWNER\n---\nbody #private\n")
        try vault.write("T/turns.md", note(["status": "Open", "owner": "Ada"]))
        try vault.write("T/edits.md", note(["status": "Open", "owner": "Ada"]))
        let (_, reader) = try await vault.built()
        return (vault, reader)
    }

    @Test func anAIGetsNoPrivateRowAndNoPrivateCell() async throws {
        let (vault, reader) = try await withSecrets()
        // Private after the index was made, and nobody told the index.
        try vault.write("T/turns.md", "---\nstatus: Open\nowner: SECRETOWNER\nprivate: true\n---\nbody\n")
        // Public still, but changed since.
        try vault.write("T/edits.md", note(["status": "Open", "owner": "Fresh"]))
        let query = NoteRowQuery(columns: ["file.name", "status", "owner"], sort: [NoteRowSort(key: "file.name")])

        let ai = try await reader.rows(query, includePrivate: false)
        #expect(names(ai) == ["edits", "public"])
        #expect(ai.total == 2)
        #expect(ai.rows.map { $0.cell("owner") } == ["Fresh", "Ada"])
        #expect(!String(describing: ai).contains("SECRETOWNER"))
        // A filter on the secret finds nothing, and so does a sort on it.
        let probe = try await reader.rows(
            NoteRowQuery(filter: .test(key: "owner", op: .equals, value: "secretowner"), columns: ["owner"]), includePrivate: false)
        #expect(probe.rows.isEmpty)
        #expect(probe.total == 0)

        let person = try await reader.rows(query, includePrivate: true)
        #expect(names(person) == ["edits", "private", "public", "tagged", "turns"])
        #expect(person.rows.first { $0.name == "private" }?.isHiddenFromAI == true)
        #expect(person.rows.first { $0.name == "public" }?.isHiddenFromAI == false)
        #expect(person.rows.first { $0.name == "private" }?.cell("owner") == "SECRETOWNER")
    }

    @Test func aTagThePersonKeepsFromAIsAndAFolderTheyHideAreLeftOut() async throws {
        let vault = try TempVault()
        try vault.write("Open/a.md", note(["owner": "Ada"], tags: ["finding"]))
        try vault.write("Open/b.md", note(["owner": "SECRETOWNER"], tags: ["finding"], body: "see #clientsecret\n"))
        try vault.write("Closed/c.md", note(["owner": "SECRETOWNER"], tags: ["finding"]))
        let store = vault.store()
        try await store.rebuild()
        let list = HiddenList(settingsURL: vault.folder.appendingPathComponent("list")) { data in
            String(data: data, encoding: .utf8).map { $0.components(separatedBy: "\n") } ?? []
        }
        try Data("#clientsecret\nClosed/".utf8).write(to: vault.folder.appendingPathComponent("list"), options: .atomic)
        let reader = IndexReader(databaseURL: vault.index, vaultRoot: vault.root, registry: .standard, hiddenList: list, timeLimit: .seconds(3600))
        let ai = try await reader.rows(NoteRowQuery(columns: ["owner"]), includePrivate: false)
        #expect(names(ai) == ["a"])
        #expect(!String(describing: ai).contains("SECRETOWNER"))
        #expect(try await reader.rows(NoteRowQuery(columns: ["owner"]), includePrivate: true).rows.count == 3)
    }

    @Test func noIndexMeansAnErrorNotAnAnswer() async throws {
        let vault = try TempVault()
        try vault.write("a.md", note(["status": "Open"]))
        await #expect(throws: IndexError.self) { try await vault.reader().rows(NoteRowQuery(), includePrivate: false) }
    }

    @Test func aCompanionAndOtherKindsAreNeverRows() async throws {
        let vault = try TempVault()
        try vault.write("a.md", note(["status": "Open"]))
        try vault.write("b.txt", "status: Open\n")
        try vault.write("c.csv", "status,Open\n")
        let (_, reader) = try await vault.built()
        #expect(names(try await reader.rows(NoteRowQuery(), includePrivate: true)) == ["a"])
    }

    // MARK: Expressions Context can't run

    @Test func anOrWithALostPartShowsEveryRowNeverNone() async throws {
        let vault = try findings()
        let (_, reader) = try await vault.built()
        let everything = try await reader.rows(NoteRowQuery(columns: []), includePrivate: true).total
        // Every part of the `or` is one Context can't run.
        let allLost = NoteRowQuery(base: BaseFile(parsing: "filters:\n  or:\n    - formula.x > 3\n    - note.a.contains(b)\n"))
        #expect(allLost.filter == nil)
        #expect(allLost.unsupported.count == 2)
        #expect(try await reader.rows(allLost, includePrivate: true).total == everything)
        // Only one is: the rows Obsidian would show are all still there.
        let oneLost = NoteRowQuery(base: BaseFile(parsing: "filters:\n  or:\n    - 'status == \"Fixed\"'\n    - formula.x > 3\n"))
        #expect(oneLost.filter == nil)
        #expect(oneLost.unsupported == ["formula.x > 3"])
        #expect(try await reader.rows(oneLost, includePrivate: true).total == everything)
        // An `and` or `not` of nothing Context can run is no filter, and one
        // with a part left still filters by it.
        for group in ["and", "not"] {
            let none = NoteRowQuery(base: BaseFile(parsing: "filters:\n  \(group):\n    - formula.x > 3\n"))
            #expect(none.filter == nil)
            #expect(try await reader.rows(none, includePrivate: true).total == everything)
        }
        let part = NoteRowQuery(base: BaseFile(parsing: "filters:\n  or:\n    - 'status == \"Fixed\"'\n    - 'owner == \"Ada\"'\n"))
        #expect(try await reader.rows(part, includePrivate: true).total == 3)
    }

    // MARK: Sorting

    @Test func sortingAnOddCellNeverBreaksTheOrderAndPagesAgree() async throws {
        let vault = try TempVault()
        let cells = ["nan", "inf", "0x10", "9", "10", "", "-2", "1e1", "apple", "Banana", "9a", "NaN", "10"]
        for (index, cell) in cells.enumerated() {
            try vault.write("T/n\(String(format: "%02d", index)).md", note(cell.isEmpty ? [:] : ["size": cell]))
        }
        let (_, reader) = try await vault.built()
        for descending in [false, true] {
            let sort = [NoteRowSort(key: "size", descending: descending)]
            let all = try await reader.rows(NoteRowQuery(columns: ["size"], sort: sort), includePrivate: true).rows
            // Numbers come before words, by value; no value is last.
            let numbers = all.compactMap { NoteRowSource.number($0.cell("size")) }
            #expect(numbers == numbers.sorted(by: descending ? (>) : (<)))
            #expect(all.last?.cell("size") == "")
            #expect(all.count == cells.count)
            // The same rows come on pages of three as in one go.
            var paged: [String] = []
            for offset in stride(from: 0, to: cells.count, by: 3) {
                paged += try await reader.rows(NoteRowQuery(columns: [], sort: sort, offset: offset, limit: 3), includePrivate: true).rows.map(\.path)
            }
            #expect(paged == all.map(\.path))
        }
        #expect(NoteRowSource.number("nan") == nil && NoteRowSource.number("inf") == nil && NoteRowSource.number("0x10") == nil)
        #expect(NoteRowSource.number("-2.5e1") == -25)
    }

    @Test func aLargeTableSortsByModifiedTimeAndByColumn() async throws {
        let vault = try TempVault()
        for index in 0..<1_200 { try vault.write("Big/n\(index).md", note(["rank": "\(1_200 - index)"])) }
        let (_, reader) = try await vault.built()
        let byRank = try await reader.rows(NoteRowQuery(columns: ["rank"], sort: [NoteRowSort(key: "rank")], limit: 5), includePrivate: true)
        #expect(byRank.total == 1_200)
        #expect(byRank.rows.map { $0.cell("rank") } == ["1", "2", "3", "4", "5"])
        let byTime = try await reader.rows(NoteRowQuery(columns: ["file.mtime"], sort: [NoteRowSort(key: "file.mtime", descending: true)], limit: 3), includePrivate: true)
        #expect(byTime.rows.count == 3)
        #expect(byTime.rows[0].cell("file.mtime").hasSuffix("Z"))
    }

    @Test func aScanOfNothingSaysRowsMayBeMissingAndClipboardIsNoRow() async throws {
        let vault = try TempVault()
        try vault.write("a.md", note(["status": "Open"]))
        try vault.write("Clipboard/copy.md", note(["status": "Open"]))
        let (_, reader) = try await vault.built()
        #expect(try await reader.rows(NoteRowQuery(columns: [], scanLimit: 0), includePrivate: true).isTruncated)
        #expect(names(try await reader.rows(NoteRowQuery(), includePrivate: true)) == ["a"])
    }
}
