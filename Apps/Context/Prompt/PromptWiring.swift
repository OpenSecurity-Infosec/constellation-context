import AppKit
import ContextAI
import ContextStore

/// Where the prompt box is hooked into the overlay and the Library.
extension ContextWindowController {
    func installPrompt() {
        guard let container = window.contentView else { return }
        var environment = PromptEnvironment(
            editor: editor,
            workspace: currentWorkspace,
            note: { [weak self] in self.map { ($0.pad, $0.noteID) } },
            client: { [weak self] in self?.aiClient() ?? AIConfig.client },
            flush: { [weak self] in self?.flushNow() },
            takenBelow: { [weak self] in self?.openerRoom },
            openSettings: { SettingsWindowController.shared.show(settingID: "aiModel") })
        fitPrompt(&environment)
        prompt.install(in: container, environment: environment)
    }

    /// What is the same for the box of every window.
    func fitPrompt(_ environment: inout PromptEnvironment) {
        environment.jobClient = { [weak self] in self?.jobClient($0) ?? AIConfig.client(for: $0) }
        environment.commands = { [weak self] in self?.features.promptCommands ?? [] }
    }

    /// The box of the window that has the keyboard, or of the overlay.
    var promptInUse: PromptBox { library.window?.isKeyWindow == true ? library.prompt : prompt }

    /// ⌘J, "Ask…": the box of the window that has the keyboard.
    func askAI() {
        if library.window?.isKeyWindow == true, library.prompt.open() { return }
        if !window.isKeyWindow { show() }
        prompt.open()
    }

    /// Has the note of `promptInUse` on the screen.
    func showForPrompt() {
        if library.window?.isKeyWindow != true, !window.isKeyWindow { show() }
    }
}

extension PromptEnvironment {
    /// The Library's editor. Only for notes of the pads; a linked note or a
    /// file is left out for now.
    @MainActor
    static func library(_ model: LibraryModel, _ workspace: @escaping () -> Workspace) -> PromptEnvironment {
        PromptEnvironment(
            editor: model.editor,
            workspace: workspace,
            note: { [weak model] in
                guard case .note(let pad, let id)? = model?.selection else { return nil }
                return (pad, id)
            },
            hasPage: { [weak model] in model?.showsKind != true },
            client: { AIConfig.client },
            flush: { [weak model] in model?.notes.save() })
    }
}
