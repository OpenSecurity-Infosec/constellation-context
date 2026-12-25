import Foundation
import Testing
@testable import ContextIndex

private final class BundleMarker {}

/// The app and `contextctl` at once, as two real processes.
@Suite(.serialized) struct IndexProcessTests {
    private func probe(_ arguments: [String]) throws -> (Process, Pipe) {
        // Beside the test bundle in the build folder.
        let folder = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        let output = Pipe()
        process.executableURL = folder.appendingPathComponent("index-probe")
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        return (process, output)
    }

    private func vault(_ count: Int) throws -> TempVault {
        let vault = try TempVault()
        for number in 0..<count { try vault.write("Folder \(number % 9)/n\(number).md", "# Note \(number)\n\nprocessword g\(number % 10)x\n") }
        return vault
    }

    @Test func oneRebuildsWhileTheOtherSearches() async throws {
        let vault = try vault(1_000)
        let (store, reader) = try await vault.built()
        let (writer, writerOutput) = try probe(["rebuild", vault.root.path, vault.index.path])
        defer { writer.terminate() }
        let (searcher, output) = try probe(["search", vault.root.path, vault.index.path, "g3x", "100", "6"])
        // This process writes too.
        for round in 0..<20 {
            try vault.write("Mine \(round).md", "mineword\n")
            try await store.update(["Mine \(round).md"])
            #expect(try await reader.person("g7x").count == 100)
        }
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        searcher.waitUntilExit()
        #expect(searcher.terminationStatus == 0 && said.hasPrefix("ok"), "\(said)")
        #expect(writer.isRunning, "the writer met no error")
        writer.terminate()
        let written = String(decoding: writerOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        print("two processes: searcher \(said.trimmingCharacters(in: .newlines)); writer \(written.split(separator: "\n").count - 1) full rebuilds")
        try await store.rebuild()
        #expect(try await reader.person("mineword").count == 20)
        #expect(try await reader.person("g3x").count == 100)
    }

    /// Stopped by force at different moments of its first scan.
    @Test func aKilledWriterLeavesAnIndexThatCanGoOn() async throws {
        let vault = try vault(1_500)
        var leftUnfinished = 0
        for milliseconds in [20, 80, 160, 300, 500, 800] {
            let (writer, output) = try probe(["rebuild", vault.root.path, vault.index.path])
            _ = output.fileHandleForReading.availableData // "started"
            try await Task.sleep(for: .milliseconds(milliseconds))
            kill(writer.processIdentifier, SIGKILL)
            writer.waitUntilExit()
            do { _ = try await vault.reader().person("processword") } catch let error as IndexError {
                #expect([.noIndex, .notBuilt].contains(error), "never damaged: \(error)")
                leftUnfinished += 1
            }
        }
        print("killed writer: unfinished \(leftUnfinished) of 6 times")
        #expect(leftUnfinished > 0, "the test must hit the first scan at least once")
        let (_, reader) = try await vault.built()
        for group in 0..<10 { #expect(try await reader.person("g\(group)x").count == 150) }
    }
}
