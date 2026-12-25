import Foundation
import Testing

/// The app must make its metered `ModelClient` in exactly one
/// place (`AIConfig.client` in `AISettings.swift`), so no call path
/// can reach the model without the shared meter's gate and sink.
@Suite struct AppWiringTests {
    @Test func appHasExactlyOneModelClientConstruction() throws {
        // This file lives at <root>/Tests/ContextMeterTests/; walk
        // up to the package root (the folder holding Package.swift).
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            let parent = root.deletingLastPathComponent()
            if parent == root { break }
            root = parent
        }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path))

        let appDirectory = root.appendingPathComponent("Apps/Context")
        let files = try FileManager.default.subpathsOfDirectory(atPath: appDirectory.path)
            .filter { $0.hasSuffix(".swift") }
        var sites: [(file: String, count: Int)] = []
        for file in files {
            let text = try String(contentsOf: appDirectory.appendingPathComponent(file), encoding: .utf8)
            let count = text.components(separatedBy: "ModelClient(").count - 1
            if count > 0 { sites.append((file, count)) }
        }
        #expect(sites.count == 1)
        #expect(sites.first?.file == "AISettings.swift")
        #expect(sites.first?.count == 1)
    }
}
