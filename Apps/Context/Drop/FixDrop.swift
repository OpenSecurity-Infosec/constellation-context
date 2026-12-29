import AppKit
import ContextAI
import ContextDomain
import Observation
import SwiftUI

/// An error message dropped on a code file: what would fix it, to be looked
/// at. The file is as it was until the person says yes.
@MainActor @Observable
final class ErrorFix {
    enum Stage: Equatable {
        case waiting
        /// Held long enough. Nothing is asked yet.
        case held
        /// Nobody may be asked about this file.
        case refused
        case asking
        case ready
        case failed(String)
        /// The fix is good, but the file is another one by now.
        case outdated
    }

    struct Line: Equatable, Identifiable {
        var id: Int
        var kind: DiffLine.Kind
        var text: String
    }

    private(set) var stage = Stage.waiting { didSet { if stage != oldValue { onChange() } } }
    private(set) var fix: ProposedFix?
    private(set) var lines: [Line] = []
    /// The file as it was when the message was dropped.
    private(set) var file = ""
    /// Return is a yes. Not anymore once the person writes on.
    var appliesWithReturn = true
    let error: String
    let name: String
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var task: Task<Void, Never>?

    init(_ error: String, name: String) { (self.error, self.name) = (error, name) }

    func hold(_ delay: Duration, refusal: @escaping @Sendable () async -> AIActionError?) {
        task = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            let isRefused = await refusal() != nil
            guard let self, stage == .waiting, !Task.isCancelled else { return }
            stage = isRefused ? .refused : .held
        }
    }

    /// Asks. `refusal` says why not, first and again right before sending.
    func ask(_ fixer: Fixer, file: String, window: LargeJobWindowBox, refusal: @escaping @Sendable () async -> AIActionError?) {
        task?.cancel()
        self.file = file
        let request = FixRequest(fileName: name, file: file, error: error)
        stage = .asking
        task = Task { [weak self] in
            await LargeJobWindow.$current.withValue(window) {
                do {
                    if let reason = await refusal() { throw reason }
                    let fix = try await fixer.fix(for: request, refusal: refusal)
                    try Task.checkCancellation()
                    self?.show(fix)
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.stage = .failed(Self.sentence(error))
                }
            }
        }
    }

    private func show(_ fix: ProposedFix) {
        self.fix = fix
        lines = Self.changed(file, fix.fixed)
        stage = .ready
    }

    func isOutdated() { stage = .outdated }

    func cancel() {
        task?.cancel()
        onChange = {}
    }

    /// The lines that change, and nothing of what stays between them.
    static func changed(_ a: String, _ b: String) -> [Line] {
        var x = a.components(separatedBy: "\n")[...], y = b.components(separatedBy: "\n")[...]
        while let one = x.first, one == y.first { (x, y) = (x.dropFirst(), y.dropFirst()) }
        while let one = x.last, one == y.last { (x, y) = (x.dropLast(), y.dropLast()) }
        // One side is empty: lines were only taken away, or only put in.
        let all = x.isEmpty ? y.map { DiffLine(.added, $0) } : y.isEmpty ? x.map { DiffLine(.removed, $0) }
            : LineDiff.compute(x.joined(separator: "\n"), y.joined(separator: "\n"))
        return all.enumerated().compactMap { $0.element.kind == .same ? nil : Line(id: $0.offset, kind: $0.element.kind, text: $0.element.text) }
    }

    static func sentence(_ error: Error) -> String {
        switch error {
        case let error as FixError: error.message
        case let error as AIActionError: error.message
        case let error as ModelError: error.message
        default: "No fix was found for that."
        }
    }
}

/// The card at the foot of the code page.
struct FixCard: View {
    let work: ErrorFix
    var apply: () -> Void = {}
    var close: () -> Void = {}

    var body: some View {
        let _ = ContextTheme.current
        VStack(alignment: .leading, spacing: 12) {
            switch work.stage {
            case .waiting, .refused: EmptyView()
            case .held:
                words("Let go to see what would fix it. Nothing changes until you say so.", .accent)
            case .asking:
                words("Looking for what causes it in \(work.name)…", .textSoft)
                buttons("Stop")
            case .ready:
                if let fix = work.fix, !fix.summary.isEmpty { words(fix.summary, .text) }
                diff
                buttons("Leave it", yes: true)
            case .failed(let why):
                words(why + " Nothing was changed.", .text)
                buttons("Close")
            case .outdated:
                words("\(work.name) was changed since, so the fix doesn’t fit it anymore. Nothing was changed.", .text)
                buttons("Close")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ctxPanel()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("A fix for the error")
        .accessibilityIdentifier("drop.fix")
    }

    private func words(_ text: String, _ token: ThemeToken) -> some View {
        Text(text).font(.system(size: 15)).foregroundStyle(Color.ctx(token)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("drop.fix.words")
    }

    private var diff: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(work.lines) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Text(line.kind == .added ? "+" : "−").foregroundStyle(Color.ctx(line.kind == .added ? .good : .bad)).frame(width: 10)
                        Text(line.text.isEmpty ? " " : line.text).foregroundStyle(Color.ctx(line.kind == .added ? .text : .secondary)).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 13, design: .monospaced))
                    .padding(.vertical, 2).padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.ctx(line.kind == .added ? .good : .bad).opacity(0.10))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel((line.kind == .added ? "New: " : "Goes: ") + line.text)
                }
            }
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func buttons(_ no: String, yes: Bool = false) -> some View {
        HStack(spacing: 10) {
            if yes { Button(work.appliesWithReturn ? "Apply ↩" : "Apply") { apply() }.buttonStyle(.ctxPrimary).accessibilityLabel("Apply").accessibilityIdentifier("drop.fix.apply") }
            Button(no) { close() }.buttonStyle(.ctxOutline).accessibilityIdentifier("drop.fix.close")
        }
    }
}

/// Takes an error message that is dropped on the page of a code file. Other
/// text, and all text with ⌥, goes in the file where it is dropped, as always.
@MainActor
final class FixDrop: EditorExtension, DropTaker {
    /// Tests put their own here.
    var environment: DropEnvironment
    private let model: CodeFileModel
    private weak var textView: ContextTextView?
    private weak var scroll: NSScrollView?
    private var privacy: WriterPrivacy?
    private(set) var target: DropTarget?
    private var card: PageHost?
    private var drag: (number: Int, error: String?)?
    private(set) var work: ErrorFix?
    /// Where the caret was when the message was let go.
    private var caret: NSRange?

    init(_ model: CodeFileModel, _ environment: DropEnvironment = .live) { (self.model, self.environment) = (model, environment) }

    func install(textView: ContextTextView, scroll: NSScrollView) {
        (self.textView, self.scroll) = (textView, scroll)
        let layer = PageLayer(over: textView), target = DropTarget([.string], taker: self)
        target.frame = layer.bounds
        target.autoresizingMask = [.width, .height]
        layer.addSubview(target)
        self.target = target
        privacy = WriterPrivacy(.init(
            text: { [weak textView] in textView?.page }, file: { [weak model] in model?.place?.file }, vault: { [weak model] in model?.place?.vault },
            hasNote: { [weak model] in model?.place != nil }))
    }

    func textChanged(edit: TextEdit) {
        privacy?.textChanged()
        work?.appliesWithReturn = false
    }

    func selectionChanged(_ range: NSRange) { if isBusy, range != caret { work?.appliesWithReturn = false } }
    func styling(storage: NSTextStorage, lines: NSRange?) { if lines == nil { privacy?.textChanged() } }

    func escape() -> Bool {
        guard isBusy else { return false }
        stop()
        return true
    }

    func keyDown(_ event: NSEvent) -> Bool {
        guard work?.stage == .ready, work?.appliesWithReturn == true, [36, 76].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        apply()
        return true
    }

    // MARK: - A drag

    private var isBusy: Bool { work.map { ![.waiting, .held, .refused].contains($0.stage) } ?? false }

    func takes(_ drag: any NSDraggingInfo, at target: DropTarget) -> Bool {
        guard let view = textView, !environment.isOptionDown(), !isBusy, drag.draggingSource as AnyObject? !== view else { return false }
        if self.drag?.number != drag.draggingSequenceNumber {
            let error: String? = drag.draggingPasteboard.string(forType: .string).flatMap(DropThing.error(in:)).flatMap { if case .error(let text) = $0 { text } else { nil } }
            self.drag = (drag.draggingSequenceNumber, error)
        }
        guard let error = self.drag?.error, DropRule.rule(from: .error, onto: .code)?.makes == .fix else { return false }
        if let work {
            // From here on it is text like any other.
            if work.stage == .refused { self.drag?.error = nil }
            return work.stage != .refused
        }
        guard view.isEditable, !view.hasMarkedText(), environment.hasKey(), privacy?.mayRead() == true,
              FixRequest(fileName: model.name, file: view.page, error: error).fits else { return false }
        let work = ErrorFix(error, name: model.name)
        work.onChange = { [weak self] in self?.show() }
        guard let refusal = refusal() else { return false }
        work.hold(environment.delay, refusal: refusal)
        self.work = work
        return true
    }

    func left(_ target: DropTarget) { if !isBusy { stop() } }
    func ended(_ target: DropTarget) { drag = nil }

    func letGo(_ target: DropTarget) {
        guard let work, let view = textView, let vault = model.place?.vault, let refusal = refusal() else { return }
        let fixer = Fixer(client: environment.client(), textGuard: ContextWindowController.textGuard(vault), maxTokens: environment.maxTokens())
        view.window?.makeFirstResponder(view)
        caret = view.selectedRange()
        work.appliesWithReturn = true
        work.ask(fixer, file: view.page, window: LargeJobWindowBox(view.window), refusal: refusal)
    }

    /// The page as it is now and the file as it is on the disk.
    private func refusal() -> (@Sendable () async -> AIActionError?)? {
        guard let place = model.place else { return nil }
        return { [weak self] in
            guard await self?.mayAsk() == true else { return .privateNote }
            return await NoteTableSource.keepsFromAI([place.file], in: place.vault) ? .privateNote : nil
        }
    }

    private func mayAsk() -> Bool { work != nil && environment.hasKey() && privacy?.mayReadNow() == true }

    /// One step, which ⌘Z takes back. Only on the text the fix was made for.
    func apply() {
        guard let work, work.stage == .ready, let fix = work.fix, let view = textView else { return }
        guard view.isEditable, !view.hasMarkedText(), view.page == work.file else { return work.isOutdated() }
        // Only from the first letter that changes to the last: the rest of
        // the page stays where it is.
        let old = view.string as NSString, new = fix.fixed as NSString, most = min(old.length, new.length)
        var start = 0, end = 0
        while start < most, old.character(at: start) == new.character(at: start) { start += 1 }
        while end < most - start, old.character(at: old.length - 1 - end) == new.character(at: new.length - 1 - end) { end += 1 }
        var range = NSRange(location: start, length: old.length - start - end)
        // Never between the halves of one sign.
        let whole = old.rangeOfComposedCharacterSequences(for: range)
        (start, end) = (whole.location, old.length - NSMaxRange(whole))
        range = whole
        stop()
        view.writeForThem { view.insertText(new.substring(with: NSRange(location: start, length: max(0, new.length - start - end))), replacementRange: range) }
        view.nameLastStep("Fix")
        view.scrollRangeToVisible(NSRange(location: start, length: 0))
        view.window?.makeFirstResponder(view)
    }

    func stop() {
        work?.cancel()
        work = nil
        card?.removeFromSuperview()
        card = nil
    }

    private func show() {
        guard let work, work.stage != .waiting, work.stage != .refused, let scroll else { return }
        let left = LineRuler.thickness(lines: 1) + CodeLook.sideInset, width = max(240, min(640, scroll.bounds.width - left - 24))
        let view = FixCard(work: work, apply: { [weak self] in self?.apply() }, close: { [weak self] in self?.stop() })
        let card = card ?? {
            let card = PageHost()
            // At the foot, and it stays there when the window grows.
            card.autoresizingMask = scroll.isFlipped ? .minYMargin : .maxYMargin
            scroll.addSubview(card, positioned: .above, relativeTo: nil)
            self.card = card
            return card
        }()
        let height = card.show(view, width: width)
        card.frame = NSRect(x: left - 16, y: scroll.isFlipped ? scroll.bounds.height - height - 16 : 16, width: width, height: height)
    }
}
