import ContextVault
import Foundation
import Testing

@Suite struct BaseFileTests {
    /// The shape Obsidian writes (its Bases help page), with keys Context does not read.
    let obsidian = """
    filters:
      and:
        - file.hasTag("finding")
        - 'status != "Fixed"'
    formulas:
      Age: (now() - file.ctime).days
    # kept as it is
    properties:
      note.severity:
        displayName: Severity
      formula.Age:
        displayName: Age in days
    summaries:
      severity: Count
    views:
      - type: table
        name: Findings
        order:
          - file.name
          - severity
          - status
        sort:
          - property: severity
            direction: DESC
        limit: 50
        columnSize:
          file.name: 300
      - type: cards
        name: Gallery
        order: [file.name, owner]

    """

    @Test func readsWhatARowsAreNotesViewNeeds() {
        let base = BaseFile(parsing: obsidian)
        #expect(base.filter == .and([.expression("file.hasTag(\"finding\")"), .expression("status != \"Fixed\"")]))
        #expect(base.views.count == 2)
        #expect(base.views[0].name == "Findings")
        #expect(base.views[0].type == "table")
        #expect(base.views[0].order == ["file.name", "severity", "status"])
        #expect(base.views[0].sort == [BaseSort(property: "severity", descending: true)])
        #expect(base.views[0].limit == 50)
        #expect(base.views[1].type == "cards")
        #expect(base.views[1].order == ["file.name", "owner"])
        #expect(base.displayNames["note.severity"] == "Severity")
        #expect(base.otherKeys.sorted() == ["formulas", "summaries"])
    }

    @Test func aBoardViewNamesItsColumnsProperty() {
        let flow = BaseFile(parsing: "views:\n  - type: board\n    name: By status\n    groupBy:\n      property: note.status\n      direction: ASC\n  - type: table\n")
        #expect(flow.views[0].groupBy == "note.status")
        #expect(flow.views[1].groupBy == nil)
        #expect(flow.text.contains("direction: ASC"))
    }

    @Test func textIsTheFileExactly() {
        for text in [obsidian, "", "views: []\n", "filters:\r\n  and:\r\n    - a == 1\r\nviews:\r\n  - type: table\r\n", "not: [valid\n  yaml", "\t- x\n"] {
            #expect(BaseFile(parsing: text).text == text)
        }
    }

    @Test func orFiltersAndNot() {
        let text = "filters:\n  or:\n    - a == 1\n    - not:\n        - b == 2\n"
        #expect(BaseFile(parsing: text).filter == .or([.expression("a == 1"), .not([.expression("b == 2")])]))
    }

    @Test func changingTheSortTouchesOnlyTheSortLines() {
        var base = BaseFile(parsing: obsidian)
        let sort = [BaseSort(property: "status"), BaseSort(property: "owner", descending: true)]
        let done7650 = base.setSort(sort, inView: 0)
        #expect(done7650)
        let old = "    sort:\n      - property: severity\n        direction: DESC\n"
        let new = "    sort:\n      - property: status\n        direction: ASC\n      - property: owner\n        direction: DESC\n"
        #expect(obsidian.components(separatedBy: old).count == 2)
        #expect(base.text == obsidian.replacingOccurrences(of: old, with: new))
        #expect(base.views[0].sort == sort)
        // Everything else, unknown keys and the comment included, is as it was.
        #expect(base.text.contains("# kept as it is"))
        #expect(base.views[1] == BaseFile(parsing: obsidian).views[1])
        #expect(base.filter == BaseFile(parsing: obsidian).filter)
        #expect(base.displayNames == BaseFile(parsing: obsidian).displayNames)
    }

    @Test func changingTheColumnsOfAFlowListReplacesThatLine() {
        var base = BaseFile(parsing: obsidian)
        let done8810 = base.setOrder(["file.name", "due date"], inView: 1)
        #expect(done8810)
        #expect(base.text == obsidian.replacingOccurrences(
            of: "    order: [file.name, owner]\n", with: "    order:\n      - file.name\n      - due date\n"))
        #expect(base.views[1].order == ["file.name", "due date"])
        #expect(base.views[0] == BaseFile(parsing: obsidian).views[0])
    }

    @Test func aMissingKeyIsAddedAfterTheView() {
        var base = BaseFile(parsing: "views:\n  - type: table\n    name: T\n  - type: table\n    name: U\n")
        let done6673 = base.setSort([BaseSort(property: "a")], inView: 0)
        #expect(done6673)
        #expect(base.text == "views:\n  - type: table\n    name: T\n    sort:\n      - property: a\n        direction: ASC\n  - type: table\n    name: U\n")
        #expect(base.views[1].sort.isEmpty)
    }

    @Test func aKeyOnTheLineOfTheDashKeepsTheDash() {
        var base = BaseFile(parsing: "views:\n  - order: [a]\n    type: table\n")
        let done6685 = base.setOrder(["a", "b"])
        #expect(done6685)
        #expect(base.text == "views:\n  - order:\n      - a\n      - b\n    type: table\n")
        #expect(base.views[0].type == "table")
        #expect(base.views[0].order == ["a", "b"])
    }

    @Test func lineEndingsStay() {
        var base = BaseFile(parsing: "views:\r\n  - type: table\r\n    order:\r\n      - a\r\n")
        let done7445 = base.setOrder(["b"])
        #expect(done7445)
        #expect(base.text == "views:\r\n  - type: table\r\n    order:\r\n      - b\r\n")
    }

    @Test func whatCannotBeChangedIsLeftAlone() {
        for text in ["", "views: []\n", "views:\n  - type: table\n", "views: 3\n", "filters:\n  and: []\n"] {
            var base = BaseFile(parsing: text)
            let done8006 = base.setSort([BaseSort(property: "a")], inView: 5)
            #expect(!done8006)
            #expect(base.text == text)
        }
        var empty = BaseFile(parsing: "views:\n  - {type: table}\n")
        let done8411 = empty.setOrder(["a"])
        #expect(!done8411)
        #expect(empty.text == "views:\n  - {type: table}\n")
    }

    @Test func aNewTableReadsBackAndNeedsQuotesWhereYAMLDoes() {
        let base = BaseFile(
            table: "Open: Larkspur", filter: ["file.inFolder(\"Findings\")", "status != \"Fixed\""],
            columns: ["file.name", "due date", "2026", "yes", "a: b"], sort: [BaseSort(property: "due date", descending: true)])
        #expect(base.views.count == 1)
        #expect(base.views[0].name == "Open: Larkspur")
        #expect(base.views[0].order == ["file.name", "due date", "2026", "yes", "a: b"])
        #expect(base.views[0].sort == [BaseSort(property: "due date", descending: true)])
        #expect(base.filter == .and([.expression("file.inFolder(\"Findings\")"), .expression("status != \"Fixed\"")]))
        #expect(BaseFile(parsing: base.text) == base)
    }

    @Test func sortsChangeBackAndForthWithoutDrift() {
        var base = BaseFile(parsing: obsidian)
        for _ in 0..<3 {
            let done8657 = base.setSort([BaseSort(property: "x")], inView: 0)
            #expect(done8657)
            let done6000 = base.setSort([BaseSort(property: "severity", descending: true)], inView: 0)
            #expect(done6000)
        }
        #expect(base.text == obsidian)
    }

    @Test func propertyNamesInAnyScriptDoNotCutTheViewsOff() {
        let file = """
        properties:
          note.Größe:
            displayName: Größe
          note.Статус:
            displayName: Статус
          "note.it's/odd":
            displayName: Odd
          note.O'Neil:
            displayName: O'Neil
        views:
          - type: table
            name: Findings
            order:
              - file.name
              - note.Größe
              - note.Статус
            sort:
              - property: note.Größe
                direction: DESC
        """
        let base = BaseFile(parsing: file)
        #expect(base.views.count == 1)
        #expect(base.views[0].order == ["file.name", "note.Größe", "note.Статус"])
        #expect(base.views[0].sort == [BaseSort(property: "note.Größe", descending: true)])
        #expect(base.displayNames["note.Статус"] == "Статус")
        #expect(base.displayNames["note.O'Neil"] == "O'Neil")
        var changed = base
        let renamed = changed.setName("Renamed", inView: 0)
        #expect(renamed)
        #expect(changed.text.contains("name: Renamed"))
    }
}
