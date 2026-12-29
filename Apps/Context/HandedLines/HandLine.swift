import AppKit
import ContextDomain
import ContextStore

/// Handing the checkbox line at the cursor to one AI.
extension ContextWindowController {
    enum HandedOver: Equatable {
        case handed(mayAnswer: Bool)
        case resumed
        case alreadyHanded
        case recalled
        case refused(HandedLineError)
        case failed

        func message(for name: String) -> String {
            switch self {
            case .handed(mayAnswer: true): "Handed to \(name). The answer comes below the line."
            case .handed(mayAnswer: false): "Handed to \(name), but it may only read. To let it answer here, change that in Settings, AIs."
            case .resumed: "Ready to continue. Say “Review my handed plan.”"
            case .alreadyHanded: "\(name) already has this line."
            case .recalled: "Took the checkbox back. \(name) can no longer report on it."
            case .refused(.noSuchLine): "No matching checkbox was handed to \(name)."
            case .refused(.notCheckbox): "Put the cursor on a line with a checkbox and something to do."
            case .refused(.ticked): "This line is already ticked."
            case .refused(.notShared): "This note is kept from AIs, so the line was not handed over."
            case .refused(.changed): "The note just changed. Try again."
            case .refused, .failed: "The line could not be handed over. Try again."
            }
        }
    }

    /// For the menu.
    func handLineToServitor() { handLine(to: "servitor", called: "Servitor") }

    /// `agent` is the name the AI connects with.
    func handLine(to agent: String, called name: String, recalling: Bool = false, plan: Bool = false, drafts: Bool = false) {
        let result = handLine(to: agent, recalling: recalling, plan: plan, drafts: drafts)
        let message = switch (plan, result) {
        case (true, .handed(mayAnswer: true)) where drafts: "Plan handed to \(name). Say “Draft my handed plan.”"
        case (true, .resumed) where drafts: "Ready to continue. Say “Draft my handed plan.”"
        case (true, .refused(.permission)): "Use Draft: followed by a topic. Resolve other steps yourself first."
        case (true, .handed(mayAnswer: true)): "Plan handed to \(name). Say “Review my handed plan.”"
        case (true, .refused(.notCheckbox)): "Use a Plan: checkbox with open steps indented two spaces below it."
        case (true, .refused(.lineGone)): "Check that the plan and its steps are unambiguous and can be shared."
        case (true, .alreadyHanded): "This line is already handed over. Take it back to change how it’s shared."
        default: result.message(for: name)
        }
        // Leave a pending proposal and its keyboard shortcuts alone.
        handoffNotice = message
        handoffExpiry?.cancel()
        handoffExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self else { return }
            self.clearHandoffNotice()
            self.render(preservingFocus: true)
        }
        render(preservingFocus: true)
    }

    func clearHandoffNotice() {
        handoffExpiry?.cancel()
        handoffExpiry = nil
        handoffNotice = nil
    }

    /// Hands over the line without a word to the person.
    func handLine(to agent: String, at now: Date = Date(), recalling: Bool = false, plan: Bool = false, drafts: Bool = false) -> HandedOver {
        guard walkthrough == nil, prompt.phase != .solid, let view = editor.view, view.window === window,
              !view.hasMarkedText() else { return .refused(.notCheckbox) }
        flushNow()
        let text = view.string as NSString, selection = view.selectedRange()
        // The text on the page and the text that was saved are the same now.
        guard text as String == openText, NSMaxRange(selection) <= text.length else { return .refused(.changed) }
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        // One line at a time, so that nothing is handed over unseen.
        guard selection.length == 0 || NSMaxRange(selection) <= NSMaxRange(line) else { return .refused(.notCheckbox) }
        let number = text.substring(to: line.location).utf8.count { $0 == 0x0A }
        do {
            if recalling {
                let command = HandedLineCommand.recall(pad, note: noteID, line: number, text: text.substring(with: line), from: agent, at: now)
                guard case .handedLine(.recalled) = try workspace.apply(.handedLine(command), patience: .milliseconds(200)) else { return .failed }
                return .recalled
            }
            let command = HandedLineCommand.hand(pad, note: noteID, line: number, text: text.substring(with: line), to: agent, at: now, plan: plan, drafts: drafts)
            let reply = try workspace.apply(.handedLine(command), patience: .milliseconds(200))
            if case .handedLine(.resumed) = reply { return .resumed }
            guard case .handedLine(.handed(let isNew)) = reply else { return .failed }
            guard isNew else { return .alreadyHanded }
            return .handed(mayAnswer: ContextSettings.shared.ais.grant(for: agent).level != .reads)
        } catch let error as HandedLineError { return .refused(error) } catch { return .failed }
    }
}
