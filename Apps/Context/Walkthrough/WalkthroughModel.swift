import ContextDomain
import Foundation
import Observation

/// IDs have meaning only on this presentation step. A row is indexed in
/// the already filtered result, so even two identical rows stay distinct.
struct WalkthroughTarget: Hashable, Sendable {
    enum Detail: Hashable, Sendable { case whole, row(Int), shape(String) }
    let pane: Int
    let detail: Detail

    init(_ pane: Int, _ detail: Detail = .whole) {
        self.pane = pane
        self.detail = detail
    }
}

/// Where the person is in a walkthrough, and what the panes of that step show.
@MainActor
@Observable
final class WalkthroughModel {
    let walkthrough: Walkthrough
    /// The label of the AI that sent it. It says who, and allows nothing.
    let agent: String
    private(set) var index = 0
    /// Nil while a pane is being read.
    private(set) var contents: [WalkthroughContent?] = []
    /// A spoken reference is a preview on this step only. Pane numbers are
    /// local indices and never identify a file to the speaker.
    private(set) var references: [PointingSession<WalkthroughTarget>.Preview] = []
    private(set) var previewID = UUID()
    var speechStatus: String?
    @ObservationIgnored private(set) var pageID = UUID()
    @ObservationIgnored var cancelSpeech: () -> Void = {}
    @ObservationIgnored private var pointing: PointingSession<WalkthroughTarget>?
    @ObservationIgnored private var utterance: UUID?
    @ObservationIgnored var layout = WalkthroughLayout() {
        didSet {
            if layout != oldValue, utterance != nil || speechStatus != nil || !references.isEmpty { clearReferences() }
        }
    }

    @ObservationIgnored var onEnd: () -> Void = {}
    @ObservationIgnored var onStep: (Walkthrough.Step) -> Void = { _ in }
    /// False once the window shows another vault.
    @ObservationIgnored var isCurrent: () -> Bool = { true }
    @ObservationIgnored private let loader: WalkthroughLoader
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(_ walkthrough: Walkthrough, agent: String, loader: WalkthroughLoader) {
        (self.walkthrough, self.agent, self.loader) = (walkthrough, agent, loader)
        contents = Array(repeating: nil, count: walkthrough.steps.first?.panes.count ?? 0)
    }

    var step: Walkthrough.Step { walkthrough.steps[index] }
    var isFirst: Bool { index == 0 }
    var isLast: Bool { index == walkthrough.steps.count - 1 }
    var progress: String { "\(index + 1) of \(walkthrough.steps.count)" }
    var isReady: Bool { contents.allSatisfy { $0 != nil } }

    /// The Mac isn't ready to open pictures yet.
    func isWaiting(_ number: Int) -> Bool {
        guard contents.indices.contains(number), case .sentence(WalkthroughContent.notReady)? = contents[number] else { return false }
        return true
    }

    /// The project all files of this step are in, for the top of the window.
    var place: String {
        let projects = Set(step.panes.map { pane -> String in
            let parts = pane.path.split(separator: "/")
            return parts.count > 2 && parts[0] == "Projects" ? String(parts[1]) : ""
        })
        return projects.count == 1 ? projects.first ?? "" : ""
    }

    func start() { show(0) }
    func next() { if !isLast { show(index + 1) } }
    func previous() { if !isFirst { show(index - 1) } }
    func stop() { loading?.cancel(); clearReferences() }

    func clearReferences() {
        pageID = UUID()
        cancelSpeech()
        speechStatus = nil
        pointing = nil
        utterance = nil
        references = []
    }

    /// Start only after the person opts in and speech begins. Observations
    /// and results from a previous step or utterance must never carry over.
    func beginPointing() -> UUID? {
        guard isCurrent(), isReady else { return nil }
        references = []
        let id = UUID()
        utterance = id
        pointing = PointingSession()
        return id
    }

    func isPointing(during id: UUID) -> Bool { utterance == id && isCurrent() }

    func observe(pane: Int?, at time: Int, during id: UUID) {
        observe(target: pane.map { WalkthroughTarget($0) }, at: time, during: id)
    }

    func observe(target: WalkthroughTarget?, at time: Int, during id: UUID) {
        guard id == utterance else { return }
        guard isCurrent() else { return clearReferences() }
        let available = target.flatMap { hit -> WalkthroughTarget? in
            guard contents.indices.contains(hit.pane), let content = contents[hit.pane] else { return nil }
            switch (content, hit.detail) {
            case (.table(let table), .row(let index)) where table.rows.indices.contains(index): return hit
            case (.board, .shape): return hit
            case (.words, .whole), (.word, .whole), (.picture, .whole): return hit
            default: return nil
            }
        }
        pointing?.observe(available, at: time)
    }

    func preview(words: [Range<Int>], at time: Int, during id: UUID) {
        guard id == utterance else { return }
        guard isCurrent() else { return clearReferences() }
        references = pointing?.finish(words: words, at: time) ?? []
        previewID = UUID()
        pointing = nil
        utterance = nil
    }

    var question: (number: Int, targets: [WalkthroughTarget])? {
        var missing: Int?
        for (i, reference) in references.enumerated() {
            guard case .ask(let targets) = reference else { continue }
            if !targets.isEmpty { return (i + 1, targets) }
            if missing == nil { missing = i + 1 }
        }
        return missing.map { ($0, []) }
    }

    /// A clarification changes only the local preview. An old button cannot
    /// answer a later question, even if the candidate panes are identical.
    func clarify(_ target: WalkthroughTarget, number: Int, preview: UUID) {
        guard isCurrent(), previewID == preview, let question, question.number == number,
              question.targets.contains(target) else { return }
        references[number - 1] = .highlight(target)
    }

    func badges(for pane: Int) -> [String] { badges(for: WalkthroughTarget(pane)) }

    func badges(for target: WalkthroughTarget) -> [String] {
        references.enumerated().compactMap { index, match in
            switch match {
            case .highlight(let hit): hit == target ? "\(index + 1)" : nil
            case .ask(let candidates): candidates.contains(target) ? "\(index + 1)?" : nil
            }
        }
    }

    func badgeText(for target: WalkthroughTarget) -> String? {
        let spoken = badges(for: target).joined(separator: " · ")
        guard !spoken.isEmpty else { return nil }
        if let choice = question?.targets.firstIndex(of: target) {
            return (choice == 0 ? "A" : "B") + " · " + spoken
        }
        return spoken
    }

    func shapes(in pane: Int) -> [String: String] {
        var result = [String: String]()
        for reference in references {
            let hits: [WalkthroughTarget] = switch reference {
            case .highlight(let target): [target]
            case .ask(let targets): targets
            }
            for hit in hits where hit.pane == pane {
                if case .shape(let id) = hit.detail { result[id] = badgeText(for: hit) }
            }
        }
        return result
    }

    private func show(_ next: Int) {
        clearReferences()
        guard isCurrent() else { return onEnd() }
        loading?.cancel()
        index = next
        let panes = step.panes
        contents = Array(repeating: nil, count: panes.count)
        onStep(step)
        let near = walkthrough.steps[max(0, next - 1)...min(walkthrough.steps.count - 1, next + 1)]
        let paths = Set(near.flatMap { $0.panes.map(\.path) })
        let ahead = isLast ? [] : walkthrough.steps[next + 1].panes
        loading = Task { [loader, weak self] in
            await loader.keep(paths)
            await withTaskGroup(of: (Int, WalkthroughContent)?.self) { group in
                for (number, pane) in panes.enumerated() {
                    group.addTask { (try? await loader.load(pane)).map { (number, $0) } }
                }
                for await found in group {
                    guard let self, !Task.isCancelled, let (number, content) = found else { continue }
                    self.contents[number] = content
                }
            }
            // On a new Mac a picture can't be opened for the first minutes.
            // The pane says so, and shows it as soon as it can.
            for (number, pane) in panes.enumerated() {
                while !Task.isCancelled, self?.isWaiting(number) == true {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled, let content = try? await loader.load(pane), !Task.isCancelled else { break }
                    self?.contents[number] = content
                }
            }
            // Finding the words in a picture is slow, so the next one is
            // opened already. It is asked for again when it is shown.
            for pane in ahead where !Task.isCancelled { _ = try? await loader.load(pane) }
        }
    }
}
