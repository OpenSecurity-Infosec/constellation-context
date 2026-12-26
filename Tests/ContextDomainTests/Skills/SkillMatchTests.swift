import Foundation
import Testing
@testable import ContextDomain

@Suite struct SkillMatchTests {
    private let rules = [
        SkillRule(name: "client-report", tags: ["report", "retest"], folders: ["Clients"]),
        SkillRule(name: "severity-words", tags: ["finding"], folders: []),
        SkillRule(name: "birch-report", tags: [], folders: ["Clients/Birch"]),
        SkillRule(name: "unrelated", tags: ["cooking"], folders: ["Recipes"]),
    ]

    private func names(_ note: NoteSkillFacts) -> [String] { SkillMatcher.match(note, among: rules).names }

    @Test func aTagBringsItsSkill() {
        #expect(names(NoteSkillFacts(path: "Scratch/a.md", tags: ["retest"])) == ["client-report"])
        // Case and a leading # do not count.
        #expect(names(NoteSkillFacts(path: "Scratch/a.md", tags: ["#ReTest"])) == ["client-report"])
        #expect(names(NoteSkillFacts(path: "Scratch/a.md", tags: ["retests"])).isEmpty)
        // A tag under the skill's tag carries it.
        #expect(names(NoteSkillFacts(path: "Scratch/a.md", tags: ["report/q3"])) == ["client-report"])
        #expect(names(NoteSkillFacts(path: "Scratch/a.md", tags: ["reporting"])).isEmpty)
    }

    @Test func aFolderBringsItsSkillAtAFolderEdge() {
        #expect(names(NoteSkillFacts(path: "Clients/Halden/Notes.md")) == ["client-report"])
        #expect(names(NoteSkillFacts(path: "clients/halden/Notes.md")) == ["client-report"])
        #expect(names(NoteSkillFacts(path: "Clients Old/Notes.md")).isEmpty)
        #expect(names(NoteSkillFacts(path: "Clients.md")).isEmpty)
        #expect(names(NoteSkillFacts(path: "Clients/Birch/Notes.md")) == ["birch-report", "client-report"])
    }

    @Test func aDirectLinkBringsItsSkillInAnyOfItsSpellings() {
        for link in ["severity-words", "Severity-Words", "Skills/severity-words", "Skills/severity-words/SKILL", "Skills/severity-words/SKILL.md", "Skills/severity-words.md"] {
            #expect(names(NoteSkillFacts(path: "Scratch/a.md", links: [link])) == ["severity-words"], "\(link)")
        }
        #expect(names(NoteSkillFacts(path: "Scratch/a.md", links: ["severity-words-2"])).isEmpty)
    }

    @Test func skillsOffSwitchesOneOffForTheNoteOnly() {
        let note = NoteSkillFacts(path: "Clients/Halden/a.md", tags: ["finding"], links: ["client-report"], skillsOff: ["Client-Report"])
        let result = SkillMatcher.match(note, among: rules)
        #expect(result.names == ["severity-words"])
        #expect(result.switchedOff.map(\.name) == ["client-report"])
        #expect(result.switchedOff.first?.reasons == [.link, .folder("Clients")])
        // Other notes still get it.
        #expect(names(NoteSkillFacts(path: "Clients/Halden/b.md")) == ["client-report"])
    }

    @Test func reasonsAreKeptAndOrderIsALinkThenATagThenAFolder() {
        let note = NoteSkillFacts(path: "Clients/Birch/a.md", tags: ["finding", "report"], links: ["birch-report"])
        let result = SkillMatcher.match(note, among: rules)
        #expect(result.names == ["birch-report", "client-report", "severity-words"])
        #expect(result.matches[0].reasons == [.link, .folder("Clients/Birch")])
        #expect(result.matches[1].reasons == [.tag("report"), .folder("Clients")])
        #expect(result.matches[2].reasons == [.tag("finding")])
    }

    @Test func twoSkillsOfTheSameNameCountOnce() {
        let twice = rules + [SkillRule(name: "Client-Report", tags: ["finding"])]
        #expect(SkillMatcher.match(NoteSkillFacts(path: "x.md", tags: ["finding"]), among: twice).names == ["severity-words"])
    }

    @Test func moreThanThreeSendTheExtraNamesAlone() {
        let many = (1...6).map { SkillRule(name: "s\($0)", tags: ["all"]) }
        let result = SkillMatcher.match(NoteSkillFacts(path: "x.md", tags: ["all"]), among: many)
        #expect(result.names.count == 6)
        #expect(SkillMatches.mostWithText == 3)
        #expect(result.offer.withText == ["s1", "s2", "s3"])
        #expect(result.offer.namesOnly == ["s4", "s5", "s6"])
        let few = SkillMatcher.match(NoteSkillFacts(path: "x.md", tags: ["all"]), among: Array(many.prefix(3)))
        #expect(few.offer.withText.count == 3 && few.offer.namesOnly.isEmpty)
        let exactlyFour = SkillMatcher.match(NoteSkillFacts(path: "x.md", tags: ["all"]), among: Array(many.prefix(4)))
        #expect(exactlyFour.offer.namesOnly == ["s4"])
    }

    @Test func nothingMatchesNothing() {
        #expect(SkillMatcher.match(NoteSkillFacts(path: "x.md"), among: rules).matches.isEmpty)
        #expect(SkillMatcher.match(NoteSkillFacts(path: "x.md", tags: ["report"]), among: []).matches.isEmpty)
        // A skill with no tags and no folders is only ever brought by a link.
        #expect(SkillMatcher.match(NoteSkillFacts(path: "x.md", tags: [""], links: [""]), among: [SkillRule(name: "bare")]).matches.isEmpty)
    }

    @Test func whatATagBringsBeforeItIsPicked() {
        #expect(SkillMatcher.bringing(tag: "#retest", among: rules).map(\.name) == ["client-report"])
        #expect(SkillMatcher.bringing(tag: "report", among: rules).map(\.name) == ["client-report"])
        #expect(SkillMatcher.bringing(tag: "ret", among: rules).isEmpty)
        #expect(SkillMatcher.bringing(tag: "", among: rules).isEmpty)
        #expect(SkillMatcher.bringing(tag: "#", among: rules).isEmpty)
    }
}
