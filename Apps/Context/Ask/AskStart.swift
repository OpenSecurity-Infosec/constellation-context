import AppKit
import ContextAI
import ContextDomain

/// ⇧⌘A, "Circle and Ask…": on a board or a PDF, circle part of it; in a note, ask about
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
            client: { [weak self] in self?.aiClient() ?? AIConfig.client },
            models: { AskEnvironment.models(settings: ContextSettings.shared) },
            takesHeader: { [weak self] in self?.library.model?.file.isUnderCard = $0 })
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
        if library.window?.isKeyWindow == true, let file = library.model?.file, let ground = PageGround(file) { return startCircle(on: ground) }
        if library.window?.isKeyWindow == true { return library.prompt.open() ? .note : .nothing }
        if !window.isKeyWindow { show() }
        return prompt.open() ? .note : .nothing
    }

    @discardableResult
    func startCircle(on board: OpenBoard) -> AskStart {
        start(AskCircle(board: board, environment: askEnvironment()))
        return .board
    }

    @discardableResult
    func startCircle(on page: PageGround) -> AskStart {
        let ask = AskCircle(on: page, environment: askEnvironment())
        page.ask = ask
        start(ask)
        return .page
    }

    private func start(_ ask: AskCircle) {
        ask.onClose = { [weak self, weak ask] in
            if self?.circleAsk === ask { self?.circleAsk = nil }
        }
        circleAsk = ask
        ask.begin()
    }
}

/// What ⇧⌘A did.
enum AskStart: Equatable { case board, page, note, nothing }

extension AskEnvironment {
    /// The models ⇥ goes through: the one the Ask job uses first, then the
    /// router models of the writing list. A model typed in Settings, or an
    /// endpoint of the person's own, is the only one: the router's names mean
    /// nothing there.
    static func models(settings: ContextSettings) -> [ModelConfig] {
        let (first, _) = AIConfig.jobConfig(for: .ask, settings: settings)
        let typed = settings.aiModel.flatMap { $0.isEmpty ? nil : $0 } != nil
        guard !typed, settings.aiBaseURL.flatMap(URL.init(string:)) == nil else { return [first] }
        var seen: Set<String> = [first.model]
        var list = [first]
        for name in settings.writing.models where !name.isEmpty && seen.insert(name).inserted {
            list.append(ModelConfig(baseURL: first.baseURL, model: name))
        }
        return list
    }
}
