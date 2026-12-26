import AppKit
import ContextAI

/// ⇧⌘A, "Circle and Ask…": on a board, circle part of it; in a note, ask about
/// the words selected, in the one prompt box the note already has.
extension ContextWindowController {
    private static let askKey = "ask.circle"

    /// The ask that is open in this window, if any.
    var circleAsk: AskCircle? {
        get { features.store[Self.askKey] as? AskCircle }
        set { features.store[Self.askKey] = newValue }
    }

    /// The board on the Library's canvas, if that is what is showing.
    var libraryBoard: OpenBoard? { library.model?.file.pane?.board }

    func askEnvironment() -> AskEnvironment {
        let first = workspace
        return AskEnvironment(
            workspace: { [weak self] in self?.workspace ?? first },
            client: { [weak self] in self?.aiClient() ?? AIConfig.client })
    }

    /// Starts an ask about what the person is looking at. Returns what it did.
    @discardableResult
    func circleAndAsk() -> AskStart {
        // One at a time: asking again lets go of the first.
        circleAsk?.close()
        circleAsk = nil
        if library.window?.isKeyWindow == true, let board = libraryBoard {
            return startCircle(on: board)
        }
        if library.window?.isKeyWindow == true { return library.prompt.open() ? .note : .nothing }
        if !window.isKeyWindow { show() }
        return prompt.open() ? .note : .nothing
    }

    @discardableResult
    func startCircle(on board: OpenBoard) -> AskStart {
        let ask = AskCircle(board: board, environment: askEnvironment())
        ask.onClose = { [weak self, weak ask] in
            if self?.circleAsk === ask { self?.circleAsk = nil }
        }
        circleAsk = ask
        ask.begin()
        return .board
    }
}

/// What ⇧⌘A did.
enum AskStart: Equatable { case board, note, nothing }
