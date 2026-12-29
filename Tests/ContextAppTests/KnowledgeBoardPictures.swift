import AppKit
@testable import ContextApp
import ContextDomain
import ContextIndex
import ContextStore
import ContextVault
import Foundation
import Testing

/// Pictures of board 22 (Settings, where knowledge lives) and 23 (⌘K across
/// sources), with vaults and notes made up here. Opt-in with CONTEXT_BOARD_DIR.
/// CONTEXT_LOOK_DIR makes the same in a light theme and a small window.
@MainActor
@Suite(.serialized) struct KnowledgeBoardPictures {
    private static let team = LinkedVault(id: "team", kind: .anytype, name: "Team notes", spaceID: "s", tags: ["#team", "#process"], onlyForTags: true)
    nonisolated private static let look = ProcessInfo.processInfo.environment["CONTEXT_LOOK_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    private func themed(_ theme: ColorTheme, _ run: () async throws -> Void) async rethrows {
        let (size, old, appearance) = (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme, NSApp?.appearance)
        defer {
            (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (size, old)
            NSApp?.appearance = appearance
            ContextTheme.themeChanged()
        }
        _ = NSApplication.shared
        (ContextSettings.shared.fontSize, ContextSettings.shared.colorTheme) = (18, theme)
        NSApp.appearance = ContextTheme.appearance(for: theme)
        ContextTheme.themeChanged()
        try await run()
    }

    // MARK: - Settings

    private func settings(_ theme: ColorTheme, _ size: NSSize, question: String?, asking: Bool = false, _ take: (NSWindow) async throws -> Void) async throws {
        try await themed(theme) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-board-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let base = BaseVault(root: folder.appendingPathComponent("Context"), hiddenList: .onlyPrivate)
            for number in 0..<84 {
                let url = base.root.appendingPathComponent("Scratch/\(number).md")
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
            let registry = LinkedVaultRegistry(fileURL: folder.appendingPathComponent("vaults.json"))
            let main = LinkedVault(id: "main", kind: .obsidian, name: "Main", path: "/nowhere/Main")
            let clients = LinkedVault(id: "clients", kind: .obsidian, name: "Clients", path: "/nowhere/Clients", tags: ["#client", "#deal", "#campaign", "#lead"], onlyForTags: true)
            try registry.save([main, clients, Self.team])
            var values = ContextSettings()
            (values.fontSize, values.general.theme, values.baseVaultPath) = (18, theme, base.root.path)
            let model = SettingsPanelModel(store: BoxSettingsStore(value: values) { _ in }, relayers: .init(
                dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in }, lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in }, vimChanged: { _ in },
                usageChanged: {}, hiddenListChanged: {}, keysChanged: {}))
            model.linkedVaults = LinkedVaultsModel(
                registry: registry, secrets: MemorySecretStore(),
                context: .init(standing: { .ready }, source: ContextVaultSource { PersonAnswer(hits: [finderHit("a.md", title: "Larkspur findings"), finderHit("b.md")], terms: [$0]) }),
                undo: model.undoManager,
                connect: { vault in
                    ListedVault(vault) {
                        if vault.kind == .anytype { throw VaultError.unavailable("Anytype isn't running. Open it and try again.") }
                        return (0..<(vault.id == "main" ? 312 : 46)).map { listedNote(vault.id, "\($0)", $0 == 0 ? "Larkspur Health" : nil, daysAgo: Double($0)) }
                    }
                },
                base: { base })
            model.selectedTab = .knowledge
            model.knowledgeSelection = "clients"
            let controller = SettingsWindowController(model: model), window = controller.window
            defer { window.orderOut(nil) }
            window.setFrame(NSRect(origin: NSPoint(x: 80, y: 80), size: size), display: true)
            window.makeKeyAndOrderFront(nil)
            #expect(await finderWait { model.linkedVaults.health.count == 3 && !model.linkedVaults.health.values.contains(.checking) && model.linkedVaults.cards.count == 3 })
            if let question { model.linkedVaults.question = question }
            if asking {
                model.linkedVaults.tryIt()
                #expect(await finderWait { !model.linkedVaults.tried.isEmpty && model.linkedVaults.tried.allSatisfy { $0.outcome != .waiting } })
            }
            // The count of the files comes from another thread, and is drawn after.
            for _ in 0..<20 { try await Task.sleep(for: .milliseconds(50)) }
            window.makeFirstResponder(nil)
            try await take(window)
        }
    }

    /// The last line of "Try it" can be the one that says who gave no answer.
    @Test func theAnswersComeIntoSight() async throws {
        try await settings(.navy, NSSize(width: 860, height: 520), question: "larkspur #client #team", asking: true) { window in
            func scrolls(in view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
            let content = try #require(window.contentView)
            let right = try #require(scrolls(in: content).max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
            #expect(right.convert(right.bounds, to: nil).minX > 200)
            #expect(await finderWait {
                let shown = right.documentVisibleRect, all = right.documentView?.bounds.height ?? 0
                return all > shown.height + 100 && shown.maxY > all - 120
            })
        }
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board22() async throws {
        try await settings(.navy, boardWindowSize, question: "which #campaign brought in Larkspur?") { try boardPicture($0, 22) }
    }

    @Test(.enabled(if: look != nil)) func knowledgeElsewhere() async throws {
        let dir = try #require(Self.look)
        try await settings(.navy, boardWindowSize, question: "larkspur #client #team", asking: true) { try save($0, "knowledge-answered", in: dir) }
        try await settings(.paper, NSSize(width: 860, height: 520), question: "larkspur", asking: true) { try save($0, "knowledge-small", in: dir) }
    }

    private func save(_ window: NSWindow, _ name: String, in dir: URL) throws {
        let view = try #require(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name + ".png"))
    }

    // MARK: - ⌘K

    private func page(_ size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = ContextTheme.appearance(for: ContextSettings.shared.colorTheme)
        window.backgroundColor = ContextTheme.editorBackground
        window.contentView = NSView(frame: NSRect(origin: .zero, size: size))
        window.orderFront(nil)
        return window
    }

    private func everywhere(_ theme: ColorTheme, _ size: NSSize, isLate: Bool = false, text: String = "Larkspur", _ take: (NSWindow) throws -> Void) async throws {
        try await themed(theme) {
            let vault = try FinderVault()
            defer { vault.finish() }
            let calendar = Calendar.current, midnight = calendar.startOfDay(for: Date())
            func ago(_ hour: Int, _ minute: Int, days: Int = 0) -> Double {
                let at = calendar.date(byAdding: .minute, value: hour * 60 + minute - days * 1_440, to: midnight) ?? Date()
                return max(0, Date().timeIntervalSince(at) / 86_400)
            }
            try vault.write("Scratch/Larkspur findings.md", "# Larkspur findings\n\n4 open, two of them high\n", daysAgo: ago(9, 40, days: 1))
            try vault.write("Scratch/Where Larkspur stands.md", "# Where Larkspur stands\n\nTesting starts Jan 11\n", daysAgo: ago(7, 2, days: 1))
            let main = vault.folder.appendingPathComponent("Main", isDirectory: true)
            func put(_ name: String, _ text: String, _ days: Double) throws {
                try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
                let url = main.appendingPathComponent(name + ".md")
                try Data(text.utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
            }
            try put("Larkspur Health, deal", "---\nstage: Contract signed\nowner: Dana Cho\ncame_from: October webinar\nnext_step: Report review, Jan 25\n---\nContract signed, kickoff done\n", 3)
            try put("Larkspur invoice 1042", "Sent Dec 18, not paid yet\n", 10)
            let registry = LinkedVaultRegistry(fileURL: vault.folder.appendingPathComponent("vaults.json"))
            try registry.save([LinkedVault(id: "main", kind: .obsidian, name: "Main", path: main.path), LinkedVault(id: "team", kind: .anytype, name: "Team notes", spaceID: "s"), LinkedVault(id: "old", kind: .obsidian, name: "Archive", path: "/nowhere/Archive", isPaused: true)])
            await vault.start()
            let base = BaseVault(root: vault.root, hiddenList: .onlyPrivate)
            let sources = LinkedSources(
                registry: { registry }, base: { base }, asker: SourceAsker(wait: { _ in if !isLate { try await Task.sleep(for: .seconds(3600)) } }),
                connect: { vault in
                    // The space never answers here.
                    vault.kind == .anytype ? ListedVault(vault) { try await Task.sleep(for: .seconds(3600)); return [] } : Connectors.make(vault, secrets: MemorySecretStore())
                })
            await sources.look().value
            let window = page(size)
            defer { window.orderOut(nil) }
            var actions = FinderActions(open: { _, _ in })
            actions.reveal = { _ in }
            let finder = FinderController(index: vault.index, actions: actions, linked: sources), model = finder.model
            finder.staysOpen()
            defer { finder.close() }
            finder.show(over: window, text: text)
            guard text == "Larkspur" else {
                #expect(await finderWait { model.message?.contains("Team notes") == true })
                return try picture(finder, window, take)
            }
            #expect(await finderWait { model.isCurrent && model.rows.contains { $0.item?.source != nil } && (!isLate || model.notice != nil) })
            model.mark(try #require(model.rows.firstIndex { $0.item?.name == "Larkspur Health, deal" }))
            let want = model.markedItem?.id
            #expect(await finderWait { model.preview?.id == want })
            try picture(finder, window, take)
        }
    }

    /// The finder in the window itself: a child window is not in its picture.
    private func picture(_ finder: FinderController, _ window: NSWindow, _ take: (NSWindow) throws -> Void) throws {
        let scrim = finder.scrim
        scrim.removeFromSuperview()
        scrim.frame = window.contentView?.bounds ?? .zero
        scrim.titleBar = 0
        window.contentView?.addSubview(scrim)
        scrim.layoutSubtreeIfNeeded()
        finder.view.layoutSubtreeIfNeeded()
        try take(window)
    }

    @Test(.enabled(if: boardPicturesEnabled)) func board23() async throws {
        try await everywhere(.navy, boardWindowSize) { try boardPicture($0, 23) }
    }

    @Test(.enabled(if: look != nil)) func everywhereElsewhere() async throws {
        let dir = try #require(Self.look)
        try await everywhere(.paper, NSSize(width: 760, height: 520), isLate: true) { try save($0, "finder-late", in: dir) }
        try await everywhere(.navy, NSSize(width: 760, height: 520), isLate: true, text: "Nowhere") { try save($0, "finder-nothing", in: dir) }
    }
}
