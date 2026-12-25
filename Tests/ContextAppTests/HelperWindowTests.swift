import AppKit
import ContextDomain
import ContextStore
import ContextVault
import Foundation
import Testing
@testable import ContextApp

/// Search and The Void open from a local variable, so nothing but the
/// controllers themselves can keep them working or make closing safe.
@MainActor
@Suite(.serialized) struct HelperWindowTests {
    private func workspace() -> Workspace {
        Workspace(vault: BaseVault(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-windows-\(UUID().uuidString)", isDirectory: true)))
    }

    private func visibleWindow(_ title: String) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.title.hasPrefix(title) }
    }

    @Test func searchStaysAliveUntilItCloses() throws {
        weak var held: SearchWindowController?
        autoreleasepool {
            let search = SearchWindowController(store: workspace().store(for: .scratch)) { _ in }
            search.show()
            held = search
        }
        #expect(held != nil, "typing in search needs its controller")
        try autoreleasepool {
            let window = try #require(visibleWindow("Search Notes"))
            #expect(!window.isReleasedWhenClosed)
            window.close()
        }
        #expect(held == nil, "closing lets it go")
    }

    @Test func theVoidStaysAliveUntilItCloses() throws {
        weak var held: VoidWindowController?
        autoreleasepool {
            let void = VoidWindowController(workspace: workspace(), pad: .scratch) { _ in }
            void.show()
            held = void
        }
        #expect(held != nil, "Restore needs its controller")
        try autoreleasepool {
            let window = try #require(visibleWindow("The Void"))
            #expect(!window.isReleasedWhenClosed)
            window.close()
        }
        #expect(held == nil, "closing lets it go")
    }
}
