import AppKit
import ContextAI
@testable import ContextApp
import ContextDomain
import ContextHarness
@testable import ContextStore
import ContextVault
import Foundation
import SwiftUI
import Testing

/// "No AI ever sees" on the AIs tab, on made-up settings and a temp vault.
@MainActor
@Suite(.serialized) struct HiddenListTests {
    @MainActor final class Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-list-\(UUID().uuidString)", isDirectory: true)
        let settingsURL: URL
        let vault: BaseVault
        let panel: SettingsPanelModel
        private(set) var told = 0
        var canSave = true

        init(json: String = "{}") throws {
            settingsURL = folder.appendingPathComponent("support/settings.json")
            let list = HiddenList.settings(settingsURL)
            vault = BaseVault(root: folder.appendingPathComponent("vault"), hiddenList: list)
            for path in ["Clients/Acme", "Old/Acme", "Files", ".trash/x"] {
                try FileManager.default.createDirectory(at: vault.root.appendingPathComponent(path), withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: settingsURL)
            var tell: () -> Void = {}, save: (ContextSettings) -> Void = { _ in }
            var relayers = SettingsPanelModel.Relayers(
                dockChanged: {}, menuBarChanged: {}, pinChanged: { _ in },
                lookChanged: {}, clipboardChanged: {}, vaultChanged: { _ in }, usageChanged: {})
            relayers.hiddenListChanged = { tell() }
            let vault = vault
            panel = SettingsPanelModel(
                store: BoxSettingsStore(value: ContextSettings.load(from: settingsURL)) { save($0) }, relayers: relayers,
                hiddenPlace: .init(vault: { vault }, saved: { try? list.entries() }))
            tell = { [weak self] in self?.told += 1 }
            save = { [weak self] in
                guard let self, canSave else { return }
                try? $0.save(to: settingsURL)
            }
            panel.refreshFromStore()
            panel.undoManager.groupsByEvent = false
        }

        /// One thing the person does, and one step of undo.
        @discardableResult
        func step<T>(_ body: (SettingsPanelModel) -> T) -> T {
            panel.undoManager.beginUndoGrouping()
            defer { panel.undoManager.endUndoGrouping() }
            return body(panel)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        func url(_ path: String) -> URL { vault.root.appendingPathComponent(path, isDirectory: true) }
        /// The list as `contextctl` reads it. Nil: nobody knows.
        var saved: [String]? { try? ContextSettings.noAIEverSees(in: Data(contentsOf: settingsURL)) }
        var titles: [String] { panel.hiddenRows.map(\.title) }
        func row(_ title: String) throws -> SettingsPanelModel.HiddenRow { try #require(panel.hiddenRows.first { $0.title == title }) }
    }

    @Test func addingRemovingAndUndoCountAtOnce() throws {
        let b = try Bench()
        #expect(b.titles == ["#private"] && b.panel.hiddenRows[0].isFixed)
        #expect(b.step { $0.addHiddenTag(" client ") } && b.step { $0.addHiddenFolder(b.url("Clients/Acme")) })
        #expect(b.titles == ["#private", "#client", "Acme/"])
        #expect(b.saved == ["#private", "#client", "Clients/Acme/"] && b.told == 2)
        #expect(try b.vault.hiddenFromAIs().hides(text: "#client/x") && b.vault.hiddenFromAIs().hides(at: b.url("Clients/Acme")))
        // Two folders of one name say where they are, never with a full path.
        #expect(b.step { $0.addHiddenFolder(b.url("Old/Acme")) })
        #expect(b.titles == ["#private", "#client", "Acme/ in Clients", "Acme/ in Old"])
        #expect(!b.panel.hiddenRows.contains { $0.spoken.contains("/") || $0.title.contains(b.folder.lastPathComponent) })

        do {
            let row = try b.row("#client")
            b.step { $0.removeHidden(row) }
        }
        #expect(b.saved == ["#private", "Clients/Acme/", "Old/Acme/"])
        b.panel.undoManager.undo()
        #expect(b.saved == ["#private", "#client", "Clients/Acme/", "Old/Acme/"], "back in its place")
        b.panel.undoManager.redo()
        #expect(b.saved == ["#private", "Clients/Acme/", "Old/Acme/"])

        // `#private` is fixed, listed or not.
        do {
            let row = b.panel.hiddenRows[0]
            b.step { $0.removeHidden(row) }
        }
        #expect(b.titles.first == "#private" && b.saved?.first == "#private")
        #expect(try b.vault.hiddenFromAIs().hides(text: "#private"))
        let empty = try Bench(json: #"{"ais":{"noAIEverSees":[]}}"#)
        #expect(empty.titles == ["#private"] && empty.panel.hiddenProblem == nil)
    }

    /// Undo takes back one change, and shows AIs nothing that was hidden since.
    @Test func undoLeavesWhatWasAddedInTheFileMeanwhile() throws {
        let b = try Bench()
        #expect(b.step { $0.addHiddenTag("client") })
        b.panel.store.update { $0.ais.noAIEverSees.append("#other") }
        b.panel.undoManager.undo()
        #expect(b.saved == ["#private", "#other"])
    }

    @Test func whatIsNoTagOrFolderIsRefused() throws {
        let b = try Bench()
        for tag in ["", "#", "two words", "#a#b"] {
            #expect(!b.step { $0.addHiddenTag(tag) } && b.panel.hiddenError == "A tag is one word, like #client.", "\(tag)")
        }
        #expect(b.step { $0.addHiddenTag("Client") })
        #expect(b.panel.hiddenError == nil)
        for tag in ["#client", "CLIENT/", "private"] { #expect(!b.step { $0.addHiddenTag(tag) } && b.panel.hiddenError == "That is already listed.") }
        for folder in [b.vault.root, b.folder, b.url(".trash"), b.url("None"), URL(fileURLWithPath: "/")] {
            #expect(!b.step { $0.addHiddenFolder(folder) } && b.panel.hiddenError == "Choose a folder inside your vault.")
        }
        #expect(b.saved == ["#private", "#Client"])
        let limits = VaultFoldersOnly(vault: b.vault)
        #expect(limits.panel(self, shouldEnable: b.url("Clients")) && !limits.panel(self, shouldEnable: b.folder))
        #expect(throws: (any Error).self) { try limits.panel(self, validate: b.vault.root) }
        try limits.panel(self, validate: b.url("Clients/Acme"))
    }

    @Test func aRenamedFolderIsNamedAndPutRight() throws {
        let b = try Bench(json: ##"{"ais":{"noAIEverSees":["#private","Clients/","word"]}}"##)
        #expect(b.panel.hiddenProblem?.contains("“word”") == true)
        #expect(throws: HiddenListError.unreadable) { try b.vault.hiddenFromAIs() }
        do {
            let row = try b.row("word")
            b.step { $0.removeHidden(row) }
        }
        #expect(b.panel.hiddenProblem == nil)
        try FileManager.default.moveItem(at: b.url("Clients"), to: b.url("Customers"))
        b.panel.refreshHiddenList()
        #expect(try b.row("Clients/").isMissing && b.panel.hiddenProblem?.contains("“Clients/” isn't in your vault any more") == true)
        #expect(throws: HiddenListError.folderMissing("Clients")) { try b.vault.hiddenFromAIs() }
        #expect(b.step { $0.addHiddenFolder(b.url("Customers")) })
        do {
            let row = try b.row("Clients/")
            b.step { $0.removeHidden(row) }
        }
        #expect(b.panel.hiddenProblem == nil)
        #expect(try b.vault.hiddenFromAIs().hides(at: b.url("Customers/Acme")))
    }

    /// Nothing the app saves makes a lost list look like a chosen one.
    @Test(arguments: ["{", ##"{"ais":{"noAIEverSees":["#client",7]}}"##])
    func aLostListWaitsForThePerson(json: String) throws {
        let b = try Bench(json: json)
        #expect(!b.panel.knowsHiddenList && b.panel.hiddenProblem != nil && b.saved == nil)
        #expect(b.step { $0.addHiddenTag("other") })
        #expect(b.titles.contains("#other") && b.saved == nil && b.told == 0)
        b.step { $0.useHiddenList() }
        #expect(b.panel.knowsHiddenList && b.panel.hiddenProblem == nil && b.told == 1)
        #expect(b.saved?.contains("#other") == true && b.saved?.contains("#client") == json.contains("#client"))
        b.panel.undoManager.undo()
        #expect(!b.panel.knowsHiddenList && b.saved == nil && b.titles.contains("#other"))
        b.panel.undoManager.redo()
        #expect(b.panel.knowsHiddenList && b.saved?.contains("#other") == true)
    }

    @Test func aSaveThatFailsSaysSo() throws {
        let b = try Bench()
        b.canSave = false
        #expect(b.step { $0.addHiddenTag("client") })
        #expect(b.panel.hiddenError == "This couldn't be saved, so it doesn't count yet.")
    }

    // MARK: - Changed in the file

    @Test func aChangeInTheFileIsTakenOver() throws {
        let b = try Bench()
        var settings = ContextSettings.load(from: b.settingsURL)
        settings.fontSize = 19
        try Data(##"{"fontSize":12,"ais":{"noAIEverSees":["#client"]}}"##.utf8).write(to: b.settingsURL)
        #expect(HiddenListWatcher.adopt(from: b.settingsURL, into: &settings))
        #expect(settings.ais.noAIEverSees == ["#client"] && settings.fontSize == 19)
        #expect(!HiddenListWatcher.adopt(from: b.settingsURL, into: &settings))
        try Data("{".utf8).write(to: b.settingsURL)
        #expect(HiddenListWatcher.adopt(from: b.settingsURL, into: &settings) && !settings.ais.knowsWhatNoAISees)
        // What was listed until then stays in view, and in the file after a save.
        #expect(settings.ais.noAIEverSees.contains("#client"))
        #expect(!HiddenListWatcher.adopt(from: b.settingsURL, into: &settings))
        try settings.save(to: b.settingsURL)
        let loaded = ContextSettings.load(from: b.settingsURL)
        #expect(!loaded.ais.knowsWhatNoAISees && loaded.ais.noAIEverSees.contains("#client"))
        #expect(!HiddenListWatcher.adopt(from: b.settingsURL, into: &settings))
    }

    /// One wrong key in another part of the file, found while Context runs and
    /// when it starts: a change of anything else must not cost the list.
    @Test func aKeyTwiceElsewhereCostsNothing() throws {
        let b = try Bench(json: ##"{"fontSize":12,"fontSize":13,"ais":{"noAIEverSees":["#private","#client","Clients/"]}}"##)
        #expect(b.panel.knowsHiddenList && b.panel.hiddenProblem == nil && b.titles == ["#private", "#client", "Clients/"])
        #expect(b.saved == ["#private", "#client", "Clients/"])
        b.step { $0.setNumber("fontSize", 20) }
        #expect(b.saved == ["#private", "#client", "Clients/"])
        #expect(try b.vault.hiddenFromAIs().hides(at: b.url("Clients")))
    }

    @Test func theWatcherHearsBothKindsOfSave() async throws {
        let b = try Bench()
        var heard = 0
        let watcher = HiddenListWatcher(url: b.settingsURL) { heard += 1 }
        defer { withExtendedLifetime(watcher) {} }
        // Not a run loop: the main queue stands still inside one of its own blocks.
        func wait(for count: Int) async throws {
            let end = ContinuousClock.now + .seconds(300)
            while heard < count, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        }
        let new = Data(##"{"ais":{"noAIEverSees":["#client"]}}"##.utf8)
        try new.write(to: b.settingsURL, options: .atomic)
        try await wait(for: 1)
        #expect(heard == 1)
        // Written into the file itself.
        let file = try FileHandle(forWritingTo: b.settingsURL)
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: Data(##"{"ais":{"noAIEverSees":["#client","#more"]}}"##.utf8))
        try file.close()
        try await wait(for: 2)
        #expect(heard >= 2)
    }

    // MARK: - Notes in the app

    @Test func theBuildingBlockGoesByWordsAndPlace() throws {
        let b = try Bench(json: ##"{"ais":{"noAIEverSees":["#client","Clients/"]}}"##)
        func may(_ text: String, _ path: String?) -> Bool { ContextWindowController.mayRead(text, of: path.map { b.vault.root.appendingPathComponent($0) }, in: b.vault) }
        try Data("x".utf8).write(to: b.url("Files").appendingPathComponent("a.md"))
        try Data("x".utf8).write(to: b.url("Clients").appendingPathComponent("a.md"))
        #expect(may("words", "Files/a.md") && may("words", nil))
        #expect(!may("words #client", "Files/a.md") && !may("words", "Clients/a.md") && !may("#private", nil))
        try Data("{".utf8).write(to: b.settingsURL)
        #expect(!may("words", "Files/a.md") && !may("words", nil))
    }

    // MARK: - Pictures

    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Set CONTEXT_SNAPSHOT_DIR to a folder outside the repo.
    @Test(.enabled(if: dir != nil)) func pictures() throws {
        let dir = try #require(Self.dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func json(_ list: String) -> String { ##"{"ais":{"known":{"claude-code":{"may":"writes"},"servitor":{"may":"suggests"}},"noAIEverSees":\##(list)}}"## }
        let cases: [(String, String, @MainActor (Bench) throws -> Void)] = [
            ("hidden-list", json(##"["#private","#client","Clients/"]"##), { _ in }),
            ("hidden-many", json(##"["#private","#client","#a-rather-long-tag/with-more-in-it","Clients/Acme/","Old/Acme/","Files/"]"##), { _ in }),
            ("hidden-adding", json(##"["#private"]"##), { $0.panel.isAddingHiddenTag = true; $0.panel.hiddenTagDraft = "two words"; $0.step { $0.addHiddenTag("two words") } }),
            ("hidden-missing", json(##"["#private","Clients/","#client"]"##), {
                try FileManager.default.removeItem(at: $0.url("Clients"))
                $0.panel.refreshHiddenList()
            }),
            ("hidden-lost", json("5"), { _ = $0.step { $0.addHiddenTag("client") } }),
        ]
        for (name, json, prepare) in cases {
            let bench = try Bench(json: json)
            try prepare(bench)
            bench.panel.selectedTab = .ais
            let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsPanelView(model: bench.panel, aiLoadKey: { nil }, aiStoreKey: { _ in }))
            defer { window.orderOut(nil) }
            window.makeKeyAndOrderFront(nil)
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                let view = try #require(window.contentView?.superview ?? window.contentView)
                let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(look).png"))
            }
        }
    }
}
