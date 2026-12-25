import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// A pad with many notes: one file is looked at without the others, and a
/// scan of all of them that finishes late undoes nothing.
@Suite struct BigFolderTests {
    @Test func theIndexIsReadAsItWasWritten() throws {
        var index = NoteStore.Index()
        for (n, seconds) in [0, 951_782_400, 951_868_799, 1_709_164_800, 1_709_251_200, 1_800_000_001, -86_401, 4_102_444_799].enumerated() {
            let date = Date(timeIntervalSince1970: Double(seconds))
            index.notes["Scratch/\(n) \"é\" e\u{301}\\\t.md"] = .init(id: UUID(), createdAt: date, trashedAt: n % 2 == 0 ? date : nil, expiresAt: n % 3 == 0 ? date : nil)
        }
        let data = NoteIndexFile.data(index)
        for read in [try #require(NoteIndexFile.index(data)), try JSONDecoder.iso.decode(NoteStore.Index.self, from: data),
                     try #require(NoteIndexFile.index(JSONEncoder.iso.encode(index)))] {
            #expect(read.notes.count == index.notes.count)
            for (path, record) in index.notes {
                #expect(read.notes[path]?.id == record.id)
                #expect(read.notes[path]?.createdAt == record.createdAt)
                #expect(read.notes[path]?.trashedAt == record.trashedAt)
                #expect(read.notes[path]?.expiresAt == record.expiresAt)
            }
        }
        #expect(NoteIndexFile.index(Data("[]".utf8)) == nil)
    }
}
