import ContextDocuments
import ContextDomain
import Foundation
import Testing

@Suite struct DocumentReadersTests {
    @Test func contextReadsNotes() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-readers-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Hi\n".utf8).write(to: url)
        let opened = try await DocumentRegistry.context.open(url)
        #expect(!opened.isNameOnly)
        #expect(try opened.textForAI(leaving: .nothing) == "# Hi\n")
    }
}
