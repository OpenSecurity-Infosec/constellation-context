import AppKit
import ContextDomain
import ContextHarness
import ContextIndex
import ContextStore
import ContextVault

@main
@MainActor
final class ContextAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var main: ContextWindowController?
    private var status: ContextStatusItem?
    /// URLs that arrived before the window existed (cold start), drained
    /// by `applicationDidFinishLaunching` before anything is shown.
    private(set) var pendingURLs: [URL] = []
    private var hiddenListWatcher: HiddenListWatcher?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = ContextAppDelegate()
        app.delegate = delegate
        app.run()
    }

    /// Dock / menu-bar placement. Dock on by default; menu-bar-only uses
    /// accessory policy so Context lives in the menu bar like Antinote.
    func applyPlacement() {
        if ContextSettings.shared.showInDock {
            NSApp.setActivationPolicy(.regular)
        } else {
            NSApp.setActivationPolicy(.accessory)
        }
        status?.refresh(
            toggle: { [weak self] in self?.main?.toggle() },
            newNote: { [weak self] in self?.main?.newNote() }
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        // The keys the person changed in Settings.
        KeyBindings.applyMenu(ContextSettings.shared, to: NSApp.mainMenu)
        // Before anything opens a vault, which asks it what AIs may see.
        HiddenList.standard = .settings(ContextSettings.fileURL)
        migrateObsidianSetting()
        let controller = ContextWindowController(index: AppIndex(databaseURL: IndexStore.defaultDatabaseURL()))
        main = controller
        WritingHooks.controller = controller
        PackEnvironment.current.indexURL = IndexStore.defaultDatabaseURL()
        let status = ContextStatusItem()
        self.status = status
        status.install(
            toggle: { [weak controller] in controller?.toggle() },
            newNote: { [weak controller] in controller?.newNote() }
        )
        PlacementRelayer.dockChanged = { [weak self] in self?.applyPlacement() }
        PlacementRelayer.menuBarChanged = { [weak self] in self?.applyPlacement() }
        PinRelayer.onChange = { [weak controller] _ in controller?.updatePin() }
        ThemeRelayer.lookChanged = { [weak controller] in controller?.applyLook() }
        VaultRelayer.baseVaultChanged = { [weak controller] url in controller?.switchVault(to: url) }
        applyPlacement()
        ContextHotKeys.install { [weak controller] in controller?.toggle() }
        ContextHotKeys.onCapture { [weak controller] in controller?.captureScreenshotToText() }
        controller.startClipboardHistory()
        UsageMetering.refreshRules()
        ClipboardRelayer.changed = { [weak controller] in controller?.startClipboardHistory() }
        HiddenListRelayer.changed = { [weak controller] in controller?.hiddenListChanged() }
        hiddenListWatcher = HiddenListWatcher(url: ContextSettings.fileURL) {
            guard HiddenListWatcher.adopt(from: ContextSettings.fileURL, into: &ContextSettings.shared) else { return }
            HiddenListRelayer.panel?.refreshHiddenListFromStore()
            HiddenListRelayer.changed()
        }
        // Cold start: a queued link is handled before the window first
        // fronts, so `show` lands on its note instead of flashing the
        // last one. Only when no link presented anything (e.g. a missing
        // note) does the window open on the current note as before.
        let pending = pendingURLs
        pendingURLs = []
        if pending.isEmpty {
            controller.show()
        } else {
            var presented = false
            for url in pending { presented = handleSchemeURL(url) || presented }
            if !presented { controller.show() }
        }
        controller.onFilesChanged = { RefreshCenter.current?.heard($0) }
        controller.startIndex()
        RefreshCenter.start(for: controller)
        ReaderWarmUp.start()
    }

    /// The old "Obsidian vault folder" setting becomes a linked vault once.
    private func migrateObsidianSetting() {
        guard let path = ContextSettings.shared.obsidianVaultPath, !path.isEmpty else { return }
        try? LinkedVaultRegistry.standard?.linkObsidian(folder: URL(fileURLWithPath: path, isDirectory: true))
        ContextSettings.shared.obsidianVaultPath = nil
        ContextSettings.shared.save()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Handles `context://` URLs from Raycast/Alfred/scripts/Shortcuts.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { deliver(url) }
    }

    /// Every `context://` arrival goes through here. Before the window
    /// exists (launching via `open 'context://…'`) the URL is queued for
    /// `applicationDidFinishLaunching`; afterwards it is handled at once.
    private func deliver(_ url: URL) {
        guard URLScheme.parse(url) != nil else { return }
        if main == nil {
            pendingURLs.append(url)
        } else {
            _ = handleSchemeURL(url)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReply:)),
            forEventClass: UInt32(kInternetEventClass),
            andEventID: UInt32(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReply _: NSAppleEventDescriptor) {
        if let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
           let url = URL(string: s)
        {
            deliver(url)
        }
    }

    /// Runs one parsed intent. True when it presented a window, so a
    /// cold-start drain knows whether the main window still needs showing.
    @discardableResult
    private func handleSchemeURL(_ url: URL) -> Bool {
        guard let intent = URLScheme.parse(url) else { return false }
        switch intent {
        case .open:
            main?.show()
            return true
        case .newNote(let text):
            main?.newNoteWithText(text)
            return true
        case .search(let query):
            main?.find(query)
            return true
        case .append(let text):
            main?.appendToCurrent(text)
            return true
        case .show(let path, let openedBy):
            guard let main else { return false }
            guard let openedBy else { return main.showNote(path: path) }
            _ = main.pageRequests.deliver(path, from: openedBy, on: main)
            return true
        case .present(let id):
            // A stale link, a different vault or a declined request must never front a window.
            guard let main, let envelope = DisplayExchange(main.workspace.vault).take(id) else { return true }
            _ = main.pageRequests.receive(envelope, on: main)
            return true
        }
    }

    /// An open board is saved first, or the person says what to do with it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        main?.shouldQuit { sender.reply(toApplicationShouldTerminate: $0) } ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        main?.quit()
    }

    @objc func toggleWindow(_ sender: Any?) { main?.toggle() }
    @objc func openDailyNote(_ sender: Any?) { main?.openDailyNote() }
    @objc func newNoteFromTemplate(_ sender: Any?) { main?.newNoteFromTemplate() }
    @objc func newNote(_ sender: Any?) { main?.newNote() }
    @objc func nextNote(_ sender: Any?) { main?.nextNote() }
    @objc func prevNote(_ sender: Any?) { main?.prevNote() }
    @objc func sendToAppleNotes(_ sender: Any?) { main?.sendToAppleNotes() }
    @objc func sendToObsidian(_ sender: Any?) { main?.sendToObsidian() }
    @objc func sendToBear(_ sender: Any?) { main?.sendToBear() }
    @objc func toggleFinder(_ sender: Any?) { main?.toggleFinder() }
    @objc func captureScreenshot(_ sender: Any?) { main?.captureScreenshotToText() }
    @objc func showSettings(_ sender: Any?) { main?.openSettings() }
    @objc func showVoid(_ sender: Any?) { main?.openVoid() }
    @objc func showAbout(_ sender: Any?) {
        let text = BuildInfo.aboutText(from: Bundle.main.infoDictionary ?? [:])
        let credits = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc func newProject(_ sender: Any?) { main?.promptNewProject() }
    @objc func showAIHistory(_ sender: Any?) { main?.showAIHistory() }
    @objc func openLibrary(_ sender: Any?) { main?.openLibrary() }
    @objc func switchPad(_ sender: NSMenuItem) { main?.switchPad(number: sender.tag) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        switch menu.title {
        case "Note":
            menu.removeAllItems()
            main?.noteMenuItems(for: .menuBar).forEach(menu.addItem)
        case "Window":
            refreshFeatureItems(in: menu, from: main?.features.windowMenuItems ?? [])
        case "Edit":
            refreshFeatureItems(in: menu, from: main?.features.editMenuItems ?? [])
        default:
            break
        }
    }

    /// Puts the items features added at the end of a menu, in place of the
    /// ones put there before. With none, the menu is as built.
    func refreshFeatureItems(in menu: NSMenu, from items: [FeatureMenuItem]) {
        for item in menu.items where item.identifier?.rawValue.hasPrefix("feature.") == true { menu.removeItem(item) }
        for feature in items {
            let item = ActionMenuItem(feature.title, key: feature.key, modifiers: feature.modifiers) { [weak self] in
                if let main = self?.main { feature.run(main) }
            }
            item.identifier = NSUserInterfaceItemIdentifier("feature." + feature.id)
            menu.addItem(item)
        }
        KeyBindings.apply(ContextSettings.shared, to: menu.items)
    }

    /// Internal (not private) so EditMenuTests can build the real menu.
    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Context", action: #selector(showAbout(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Context", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem(); appItem.submenu = appMenu; menu.addItem(appItem)
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Note", action: #selector(newNote(_:)), keyEquivalent: "n")
        let daily = file.addItem(withTitle: "Open Daily Note", action: #selector(openDailyNote(_:)), keyEquivalent: "d")
        daily.keyEquivalentModifierMask = [.command, .shift]
        daily.identifier = NSUserInterfaceItemIdentifier("file.dailyNote")
        let template = file.addItem(withTitle: "New Note from Template…", action: #selector(newNoteFromTemplate(_:)), keyEquivalent: "n")
        template.keyEquivalentModifierMask = [.command, .option]
        template.identifier = NSUserInterfaceItemIdentifier("file.noteFromTemplate")
        file.addItem(withTitle: "Next Note", action: #selector(nextNote(_:)), keyEquivalent: "]")
        file.addItem(withTitle: "Previous Note", action: #selector(prevNote(_:)), keyEquivalent: "[")
        file.addItem(.separator())
        let void = file.addItem(withTitle: "The Void", action: #selector(showVoid(_:)), keyEquivalent: "v")
        void.keyEquivalentModifierMask = [.command, .option]
        let find = file.addItem(withTitle: "Find…", action: #selector(toggleFinder(_:)), keyEquivalent: "k")
        find.identifier = NSUserInterfaceItemIdentifier("file.find")
        // ⌘F was the old search window's key, and still finds.
        let findToo = file.addItem(withTitle: "Find…", action: #selector(toggleFinder(_:)), keyEquivalent: "f")
        findToo.isHidden = true
        findToo.allowsKeyEquivalentWhenHidden = true
        file.addItem(.separator())
        let shot = NSMenuItem(title: "Capture Screenshot to Text", action: #selector(captureScreenshot(_:)), keyEquivalent: "s")
        shot.keyEquivalentModifierMask = [.option, .shift]
        file.addItem(shot)
        let fileItem = NSMenuItem(); fileItem.submenu = file; menu.addItem(fileItem)
        let editMenu = EditMenu.make()
        editMenu.delegate = self
        let editItem = NSMenuItem(); editItem.submenu = editMenu; menu.addItem(editItem)
        // Note actions live here and in the canvas's right-click menu, so
        // the canvas itself shows no controls. Rebuilt on open.
        let note = NSMenu(title: "Note")
        note.delegate = self
        let noteItem = NSMenuItem(); noteItem.submenu = note; menu.addItem(noteItem)
        let pads = NSMenu(title: "Pads")
        for n in 1...9 {
            let title = n == 1 ? "Scratch" : n == 2 ? "Clipboard" : "Project \(n - 2)"
            let item = NSMenuItem(title: title, action: #selector(switchPad(_:)), keyEquivalent: "\(n)")
            item.tag = n
            pads.addItem(item)
        }
        pads.addItem(.separator())
        let newProject = NSMenuItem(title: "New Project…", action: #selector(newProject(_:)), keyEquivalent: "n")
        newProject.keyEquivalentModifierMask = [.command, .shift]
        pads.addItem(newProject)
        let padsItem = NSMenuItem(); padsItem.submenu = pads; menu.addItem(padsItem)
        let share = NSMenu(title: "Share")
        share.addItem(withTitle: "Send to Apple Notes", action: #selector(sendToAppleNotes(_:)), keyEquivalent: "")
        share.addItem(withTitle: "Send to Obsidian", action: #selector(sendToObsidian(_:)), keyEquivalent: "")
        share.addItem(withTitle: "Send to Bear", action: #selector(sendToBear(_:)), keyEquivalent: "")
        let shareItem = NSMenuItem(); shareItem.submenu = share; menu.addItem(shareItem)
        let window = NSMenu(title: "Window")
        window.delegate = self
        // No key equivalent: ⌘A is Select All (Edit menu). The global
        // ⌥A hotkey (ContextHotKeys) still toggles the window.
        window.addItem(withTitle: "Toggle Context", action: #selector(toggleWindow(_:)), keyEquivalent: "")
        let library = NSMenuItem(title: "Library", action: #selector(openLibrary(_:)), keyEquivalent: "l")
        library.keyEquivalentModifierMask = [.command, .shift]
        window.addItem(library)
        let history = window.addItem(withTitle: "What the AIs changed…", action: #selector(showAIHistory(_:)), keyEquivalent: "")
        history.identifier = NSUserInterfaceItemIdentifier("window.aiHistory")
        let windowItem = NSMenuItem(); windowItem.submenu = window; menu.addItem(windowItem)
        return menu
    }
}
