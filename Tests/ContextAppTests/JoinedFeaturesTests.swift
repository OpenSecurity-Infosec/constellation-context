import AppKit
@testable import ContextApp
@testable import ContextAutomation
import ContextDomain
import ContextIndex
@testable import ContextStore
@testable import ContextVault
import Foundation
import Testing

/// The writer's sources, the PDF page and the live map on one vault, with a
/// PDF the person has kept from AIs, or part of it, and the notes about it.
/// Made-up words only.
@MainActor
@Suite(.serialized) struct JoinedFeaturesTests {
    nonisolated static let pdf = "Work/Statement of work.pdf"
    nonisolated static let note = "Midnight heron"

    /// What a companion says, by what the person did.
    enum Mark: CaseIterable, Sendable {
        case wholeFile, someParts, onlyANote
        func text(hash: String) -> String {
            let head = "---\nsource: Statement of work.pdf\nsource_hash: \(hash)\n"
            switch self {
            case .wholeFile: return head + "private: true\n---\n\(JoinedFeaturesTests.note) one.\n"
            case .someParts: return head + "leave_out:\n  - \"p3#1\"\n---\n\(JoinedFeaturesTests.note) two.\n"
            case .onlyANote: return head + "---\n\(JoinedFeaturesTests.note) three.\n"
            }
        }
    }

    private func put(_ mark: Mark, in vault: BaseVault) throws -> Data {
        let data = try SamplePDF.statement()
        try SampleFiles.write(data, Self.pdf, in: vault.root)
        try SampleFiles.write(Data(mark.text(hash: WriterSources.hash(data)).utf8), Self.pdf + ".md", in: vault.root)
        return data
    }

    /// The writer's one rule on the PDF and on the note about it.
    @Test(arguments: Mark.allCases) func theWriterNeverTakesAKeptPDFOrTheNoteAboutIt(mark: Mark) async throws {
        let d = try await WriterFromDesk("# Now #report\n\nSee [[Statement of work.pdf]]. It held. ", [
            "Work/Autumn report.md": "# Autumn #report\n\n" + writerProse("autumn"),
        ])
        defer { d.end() }
        let data = try put(mark, in: d.desk.vault)
        let gate = try #require(WriterSources.Gate(d.desk.vault))
        let pdfURL = d.desk.vault.url(forRelativePath: Self.pdf), noteURL = d.desk.vault.url(forRelativePath: Self.pdf + ".md")
        if mark != .onlyANote { #expect(gate.refusal(pdfURL, data) != nil, "\(mark): the PDF itself") }
        // The note about a file never goes as a page of the writer.
        #expect(gate.refusal(noteURL, try Data(contentsOf: noteURL)) != nil, "\(mark): the note")
        d.from.add(Self.pdf)
        d.from.add(Self.pdf + ".md")
        try await d.until("another choice") { d.from.rounds > 1 && !d.from.isLooking }
        let sent = try await d.ask()
        #expect(!sent.body.contains(Self.note) && !sent.body.contains("jump box") && !sent.body.contains("Larkspur will provide"), "\(mark)")
        #expect(!d.picked.contains("Statement of work") && !d.picked.contains("Statement of work.pdf"), "\(mark) \(d.picked)")
    }

    /// The map shows a file by name only when an AI could be given it.
    @Test func theMapLeavesOutAKeptPDFAndTheNotesAboutFiles() async throws {
        let desk = try MapDesk([("Scratch/Open.md", "# Open\n\n#marsh\n")])
        defer { desk.end() }
        let root = desk.vault.root
        for (name, mark) in [("Kept whole", Mark.wholeFile), ("Some parts", .someParts), ("Just a note", .onlyANote)] {
            let data = try SamplePDF.statement()
            try SampleFiles.write(data, "Work/\(name).pdf", in: root)
            let text = mark.text(hash: WriterSources.hash(data)).replacingOccurrences(of: "Statement of work.pdf", with: "\(name).pdf")
            try SampleFiles.write(Data(text.utf8), "Work/\(name).pdf.md", in: root)
        }
        await desk.search.start()
        await desk.open()
        await desk.until("the notes") { desk.model.scene.graph.note("Scratch/Open.md") != nil }
        let all = (desk.names + desk.view.lines + desk.model.scene.graph.nodes.map(\.key)).joined(separator: "\n").lowercased()
        #expect(!all.contains("kept whole"), "a file kept from AIs has no dot")
        #expect(!all.contains("heron"), "the person's note is no dot and has no words on the map")
        #expect(!all.contains(".pdf.md"))
    }
}
