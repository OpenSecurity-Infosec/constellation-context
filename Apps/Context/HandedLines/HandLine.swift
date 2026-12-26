import AppKit
import ContextDomain
import ContextStore

/// Handing the checkbox line at the cursor to one AI.
extension ContextWindowController {
    enum HandedOver: Equatable {
        case handed(mayAnswer: Bool)
        case alreadyHanded
        case refused(HandedLineError)
        case failed

        func message(for name: String) -> String {
            switch self {
            case .handed(mayAnswer: true): "Handed to \(name). The answer comes below the line."
            case .handed(mayAnswer: false): "Handed to \(name), but it may only read. To let it answer here, change that in Settings, AIs."
            case .alreadyHanded: "\(name) already has this line."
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
    func handLine(to agent: String, called name: String) {
        let message = handLine(to: agent).message(for: name)
        switch aiState {
        case .idle, .failed:
            aiState = .failed(message)
            render(preservingFocus: true)
        // A proposal is on the page, or being made. It stays.
        case .thinking, .ready: alert(message)
        }
    }

    /// Hands over the line without a word to the person.
    func handLine(to agent: String, at now: Date = Date()) -> HandedOver {
        guard let view = ContextTextView.active, view.window === window else { return .refused(.notCheckbox) }
        flushNow()
        let text = view.string as NSString, selection = view.selectedRange()
        // The text on the page and the text that was saved are the same now.
        guard text as String == openText, NSMaxRange(selection) <= text.length else { return .refused(.changed) }
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        // One line at a time, so that nothing is handed over unseen.
        guard selection.length == 0 || NSMaxRange(selection) <= NSMaxRange(line) else { return .refused(.notCheckbox) }
        let number = text.substring(to: line.location).utf8.count { $0 == 0x0A }
        do {
            let command = HandedLineCommand.hand(pad, note: noteID, line: number, text: text.substring(with: line), to: agent, at: now)
            guard case .handedLine(.handed(let isNew)) = try workspace.apply(.handedLine(command), patience: .milliseconds(200)) else { return .failed }
            guard isNew else { return .alreadyHanded }
            return .handed(mayAnswer: ContextSettings.shared.ais.grant(for: agent).level != .reads)
        } catch let error as HandedLineError { return .refused(error) } catch { return .failed }
    }
}
