// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Context",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ContextAutomation", targets: ["ContextAutomation"]),
        .executable(name: "contextctl", targets: ["contextctl"]),
        .library(name: "ContextDomain", targets: ["ContextDomain"]),
        .library(name: "ContextMath", targets: ["ContextMath"]),
        .library(name: "ContextVault", targets: ["ContextVault"]),
        .library(name: "ContextStore", targets: ["ContextStore"]),
        .library(name: "ContextHarness", targets: ["ContextHarness"]),
        .library(name: "ContextAI", targets: ["ContextAI"]),
        .library(name: "ContextExport", targets: ["ContextExport"]),
        .library(name: "ContextSQLite", targets: ["ContextSQLite"]),
        .library(name: "ContextIndex", targets: ["ContextIndex"]),
        .executable(name: "context-bench", targets: ["ContextBench"]),
        .executable(name: "Context", targets: ["ContextApp"]),
    ],
    targets: [
        .target(name: "ContextAutomation", dependencies: ["ContextStore", "ContextVault", "ContextHarness"]),
        .executableTarget(name: "contextctl", dependencies: ["ContextAutomation", "ContextVault"]),
        .testTarget(name: "ContextAutomationTests", dependencies: ["ContextAutomation", "ContextStore", "ContextVault"]),
        .executableTarget(name: "ContextBench", dependencies: ["ContextVault"]),
        .target(name: "ContextDomain"),
        .target(name: "ContextMath", dependencies: ["ContextDomain"]),
        .target(name: "ContextVault"),
        .target(name: "ContextStore", dependencies: ["ContextDomain", "ContextVault"]),
        .target(name: "ContextHarness", dependencies: ["ContextStore", "ContextVault"]),
        .target(name: "ContextAI"),
        .target(name: "ContextExport", dependencies: ["ContextDomain"]),
        .target(name: "ContextIndex", dependencies: ["ContextDomain", "ContextSQLite", "ContextVault"]),
        // A second process for the index tests, and the 10,000-note benchmark.
        .executableTarget(name: "index-probe", dependencies: ["ContextIndex"], path: "Tests/IndexProbe"),
        .target(name: "ContextSQLite", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "ContextApp",
            dependencies: ["ContextDomain", "ContextMath", "ContextVault", "ContextStore", "ContextHarness", "ContextAI", "ContextExport"],
            path: "Apps/Context"
        ),
        .testTarget(name: "ContextDomainTests", dependencies: ["ContextDomain", "ContextExport"], path: "Tests/ContextDomainTests"),
        .testTarget(name: "ContextMathTests", dependencies: ["ContextMath", "ContextDomain"], path: "Tests/ContextMathTests"),
        .testTarget(name: "ContextAppTests", dependencies: ["ContextApp", "ContextStore", "ContextVault", "ContextDomain"], path: "Tests/ContextAppTests"),
        .testTarget(name: "ContextStoreTests", dependencies: ["ContextStore", "ContextDomain", "ContextVault"], path: "Tests/ContextStoreTests"),
        .testTarget(name: "ContextHarnessTests", dependencies: ["ContextHarness", "ContextStore", "ContextVault", "ContextDomain"], path: "Tests/ContextHarnessTests"),
        .testTarget(name: "ContextAITests", dependencies: ["ContextAI"], path: "Tests/ContextAITests"),
        .testTarget(name: "ContextVaultTests", dependencies: ["ContextVault"], path: "Tests/ContextVaultTests"),
        .testTarget(name: "ContextSQLiteTests", dependencies: ["ContextSQLite"], path: "Tests/ContextSQLiteTests"),
        // Readers that need PDFKit, Vision, ImageIO, AppKit or SQLite (ADR-0003).
        .target(name: "ContextDocuments", dependencies: ["ContextDomain"]),
        .testTarget(name: "ContextDocumentsTests", dependencies: ["ContextDocuments", "ContextDomain"]),
        .testTarget(name: "ContextSQLiteTests", dependencies: ["ContextSQLite"], path: "Tests/ContextSQLiteTests"),
        .testTarget(name: "ContextIndexTests", dependencies: ["ContextIndex", "ContextDomain", "ContextSQLite", "ContextVault", "index-probe"], path: "Tests/ContextIndexTests"),
    ]
)
