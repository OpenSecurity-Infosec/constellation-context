@testable import ContextDocuments
import ContextDomain
import Foundation
import Testing

/// A temp folder that goes away with the test.
final class TableFolder: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("table-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult func write(_ name: String, _ data: Data) -> URL {
        let file = url.appendingPathComponent(name)
        #expect(throws: Never.self) { try data.write(to: file) }
        return file
    }

    func path(_ name: String) -> String { url.appendingPathComponent(name).path }

    /// Every file with its bytes and modification date.
    func contents() -> [String: [String]] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return Dictionary(uniqueKeysWithValues: names.map { name in
            let file = url.appendingPathComponent(name)
            var info = stat()
            lstat(file.path, &info)
            // The program that has a database open writes its -shm as memory, and
            // the system dates that when it gets round to it.
            let date = name.hasSuffix("-shm") ? "" : "\(info.st_mtimespec)"
            return (name, [(try? Data(contentsOf: file))?.base64EncodedString() ?? "", date, "\(info.st_mode)"])
        })
    }
}

/// The system's `sqlite3` with a database open, as another program would.
final class OtherProgram: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(database: URL) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", "-init", "/dev/null", database.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Returns at once.
    func start(_ sql: String) { input.fileHandleForWriting.write(Data("\(sql)\n".utf8)) }

    func kill() {
        process.terminate()
        _ = output.fileHandleForReading.readDataToEndOfFile()
    }

    /// Returns when the statements are done.
    func run(_ sql: String) {
        let done = "done-\(UUID().uuidString)"
        input.fileHandleForWriting.write(Data("\(sql)\n.print \(done)\n".utf8))
        var seen = Data()
        while seen.range(of: Data(done.utf8)) == nil {
            let more = autoreleasepool { output.fileHandleForReading.availableData }
            guard !more.isEmpty else { break }
            seen += more
        }
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        // Its output ends when it does. `waitUntilExit` can miss the end when
        // the machine is busy, and then waits for ever.
        _ = output.fileHandleForReading.readDataToEndOfFile()
    }
}

extension DocumentRegistry {
    /// As the app reads tables, but a busy Mac can't trip a time limit.
    static var patient: DocumentRegistry {
        let limits = TablePassages.Limits(whole: .seconds(3_600), query: .seconds(3_600))
        return context.adding(SQLiteReader(limits: limits)).adding(CSVReader(limits: limits))
    }
}
