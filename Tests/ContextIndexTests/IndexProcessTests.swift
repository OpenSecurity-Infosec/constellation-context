import Foundation
import Testing
@testable import ContextIndex

/// What the second process does. Skipped unless `IndexProcessTests` starts it.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CONTEXT_INDEX_PROBE"] != nil)) struct IndexProbe {
    @Test func run() async throws {
        let arguments = (ProcessInfo.processInfo.environment["CONTEXT_INDEX_PROBE"] ?? "").components(separatedBy: "|")
        let vault = URL(fileURLWithPath: arguments[1]), index = URL(fileURLWithPath: arguments[2])
        setvbuf(stdout, nil, _IOLBF, 0)
        print("probe: started")
        // Ends when the tests do, however long they take.
        let parent = getppid()
        if arguments[0] == "rebuild" {
            while getppid() == parent {
                // A new version number makes every file be read and stored again.
                let store = IndexStore(databaseURL: index, vaultRoot: vault, registry: .standard, readersVersion: .random(in: 2...1_000_000))
                try await store.rebuild()
                print("probe: scanned")
                await store.close()
            }
        } else {
            let reader = IndexReader(databaseURL: index, vaultRoot: vault, registry: .standard, timeLimit: .seconds(3600))
            for round in 0..<40 {
                for includePrivate in [true, false] {
                    let found = try await reader.search(query: arguments[3], includePrivate: includePrivate, limit: 200).count
                    guard found == Int(arguments[4]) else { return print("probe: found \(found) in round \(round)") }
                }
            }
            print("probe: ok")
        }
    }
}

/// The app and `contextctl` at once, as two real processes.
@Suite(.serialized, .timeLimit(.minutes(60))) struct IndexProcessTests {
    /// This test program again, running only `IndexProbe`.
    private func probe(_ arguments: [String]) throws -> (Process, Pipe) {
        let process = Process()
        let output = Pipe()
        process.executableURL = Bundle.main.executableURL
        var own = Array(CommandLine.arguments.dropFirst())
        for option in ["--filter", "--skip", "--xunit-output", "--event-stream-output-path"] {
            while let at = own.firstIndex(of: option) { own.removeSubrange(at...min(at + 1, own.count - 1)) }
        }
        process.arguments = own + ["--filter", "IndexProbe"]
        process.environment = ProcessInfo.processInfo.environment.merging(["CONTEXT_INDEX_PROBE": arguments.joined(separator: "|")]) { $1 }
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, output)
    }

    private func wait(for word: String, in output: Pipe) {
        var said = ""
        while !said.contains(word) {
            let data = output.fileHandleForReading.availableData
            guard !data.isEmpty else { return }
            said += String(decoding: data, as: UTF8.self)
        }
    }

    private func vault(of count: Int) throws -> TempVault {
        let vault = try TempVault()
        for number in 0..<count { try vault.write("Folder \(number % 9)/n\(number).md", "# Note \(number)\n\nprocessword g\(number % 10)x\n") }
        return vault
    }

    @Test func oneRebuildsWhileTheOtherSearches() async throws {
        let vault = try vault(of: 1_000)
        let (store, reader) = try await vault.built()
        let (writer, writerOutput) = try probe(["rebuild", vault.root.path, vault.index.path])
        defer { writer.terminate() }
        let (searcher, output) = try probe(["search", vault.root.path, vault.index.path, "g3x", "100"])
        wait(for: "probe: started", in: writerOutput)
        // This process writes too.
        for round in 0..<20 {
            try vault.write("Mine \(round).md", "mineword\n")
            try await store.update(["Mine \(round).md"])
            #expect(try await reader.person("g7x").count == 100)
        }
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try await searcher.ended()
        #expect(said.contains("probe: ok"), "\(said)")
        #expect(writer.isRunning, "the writer met no error")
        writer.terminate()
        let written = String(decoding: writerOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        print("two processes: writer did \(written.components(separatedBy: "probe: scanned").count - 1) full rebuilds")
        try await store.rebuild()
        #expect(try await reader.person("mineword").count == 20)
        #expect(try await reader.person("g3x").count == 100)
    }

    /// Stopped by force at different moments of its first scan.
    @Test func aKilledWriterLeavesAnIndexThatCanGoOn() async throws {
        let vault = try vault(of: 1_500)
        var leftUnfinished = 0
        for milliseconds: UInt32 in [20, 80, 160, 300, 500, 800] {
            let (writer, output) = try probe(["rebuild", vault.root.path, vault.index.path])
            wait(for: "probe: started", in: output)
            // Not `Task.sleep`, which can return minutes late on a busy Mac.
            usleep(milliseconds * 1_000)
            kill(writer.processIdentifier, SIGKILL)
            try await writer.ended()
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
