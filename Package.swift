// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Context",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ContextAutomation", targets: ["ContextAutomation"]),
        .executable(name: "contextctl", targets: ["contextctl"]),
        .executable(name: "context-reader", targets: ["context-reader"]),
        .library(name: "ContextDomain", targets: ["ContextDomain"]),
        .library(name: "ContextMath", targets: ["ContextMath"]),
        .library(name: "ContextVault", targets: ["ContextVault"]),
        .library(name: "ContextStore", targets: ["ContextStore"]),
        .library(name: "ContextHarness", targets: ["ContextHarness"]),
        .library(name: "ContextAI", targets: ["ContextAI"]),
        .library(name: "ContextExport", targets: ["ContextExport"]),
        .library(name: "InkCore", targets: ["InkCore"]),
        .library(name: "ContextSQLite", targets: ["ContextSQLite"]),
        .library(name: "ContextIndex", targets: ["ContextIndex"]),
        .library(name: "ContextMeter", targets: ["ContextMeter"]),
        .executable(name: "context-bench", targets: ["ContextBench"]),
        .executable(name: "Context", targets: ["ContextApp"]),
    ],
    dependencies: [.package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2")],
    targets: [
        .target(name: "ContextAutomation", dependencies: ["ContextStore", "ContextVault", "ContextHarness", "ContextDomain", "ContextDocuments", "ContextIndex"]),
        .executableTarget(name: "contextctl", dependencies: ["ContextAutomation", "ContextVault", "ContextStore"]),
        .testTarget(name: "ContextAutomationTests", dependencies: ["ContextAutomation", "ContextStore", "ContextVault", "ContextDocuments", "ContextDomain", "ContextIndex", "ContextSQLite", "context-reader"]),
        .executableTarget(name: "ContextBench", dependencies: ["ContextVault"]),
        .target(name: "ContextDomain"),
        .target(name: "ContextMath", dependencies: ["ContextDomain"]),
        .target(name: "ContextVault"),
        .target(name: "ContextStore", dependencies: ["ContextDomain", "ContextVault", "ContextSQLite", "Yams"]),
        .target(name: "ContextHarness", dependencies: ["ContextStore", "ContextVault", "ContextDomain", "ContextSQLite"]),
        .target(name: "ContextAI"),
        .target(name: "ContextExport", dependencies: ["ContextDomain"]),
        .target(name: "ContextIndex", dependencies: ["ContextDomain", "ContextSQLite", "ContextVault"]),
        // Copied in from InkDraw (MIT). See Docs/ADR/0004 and THIRD-PARTY-NOTICES.md.
        .target(name: "RoughSwift", exclude: ["LICENSE"]),
        .target(name: "InkCore", dependencies: ["RoughSwift"], exclude: ["Upstream/LICENSE"]),
        .target(name: "ContextSQLite", linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "ContextMeter", dependencies: ["ContextAI", "ContextDomain", "ContextSQLite"]),
        .executableTarget(
            name: "ContextApp",
            dependencies: ["ContextDomain", "ContextMath", "ContextVault", "ContextStore", "ContextHarness", "ContextAI", "ContextExport", "ContextMeter", "ContextIndex", "ContextDocuments", "ContextAutomation", "InkCore"],
            path: "Apps/Context"
        ),
        .testTarget(name: "ContextDomainTests", dependencies: ["ContextDomain", "ContextExport"], path: "Tests/ContextDomainTests"),
        .testTarget(name: "ContextMathTests", dependencies: ["ContextMath", "ContextDomain"], path: "Tests/ContextMathTests"),
        .testTarget(name: "ContextAppTests", dependencies: ["ContextApp", "ContextStore", "ContextVault", "ContextDomain", "ContextDocuments", "ContextIndex", "InkCore", "QuietWindows", "ContextAutomation"], path: "Tests/ContextAppTests"),
        // Turns window animations off while testing; see QuietWindows.m.
        .target(name: "QuietWindows", path: "Tests/QuietWindows"),
        .testTarget(name: "ContextStoreTests", dependencies: ["ContextStore", "ContextDomain", "ContextVault", "ContextSQLite"], path: "Tests/ContextStoreTests"),
        .testTarget(name: "ContextHarnessTests", dependencies: ["ContextHarness", "ContextStore", "ContextVault", "ContextDomain"], path: "Tests/ContextHarnessTests"),
        .testTarget(name: "ContextAITests", dependencies: ["ContextAI"], path: "Tests/ContextAITests"),
        .testTarget(name: "InkCoreTests", dependencies: ["InkCore"], exclude: ["Fixtures"]),
        .testTarget(name: "ContextVaultTests", dependencies: ["ContextVault"], path: "Tests/ContextVaultTests"),
        .testTarget(name: "ContextSQLiteTests", dependencies: ["ContextSQLite"], path: "Tests/ContextSQLiteTests"),
        .testTarget(name: "ContextMeterTests", dependencies: ["ContextMeter", "ContextAI", "ContextDomain", "ContextSQLite"], path: "Tests/ContextMeterTests"),
        // Readers that need PDFKit, Vision, ImageIO, AppKit or SQLite (ADR-0003).
        .target(name: "ContextDocuments", dependencies: ["ContextDomain", "ContextSQLite"]),
        // Opens PDFs and pictures for the app and contextctl (ADR-0003).
        .executableTarget(name: "context-reader", dependencies: ["ContextDocuments"], path: "Sources/ContextReaderTool"),
        .testTarget(name: "ContextDocumentsTests", dependencies: ["ContextDocuments", "ContextDomain", "ContextSQLite", "context-reader"], exclude: ["TableFixtures"]),
        .testTarget(name: "ContextIndexTests", dependencies: ["ContextIndex", "ContextDomain", "ContextSQLite", "ContextVault"], path: "Tests/ContextIndexTests"),
    ]
)
