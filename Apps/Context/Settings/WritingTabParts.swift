import ContextAI
import ContextDomain
import ContextMeter
import ContextVault
import SwiftUI

/// What the Writing tab asks of the rest of the app. As made it answers
/// nothing, for tests; the window sets the live ones.
@MainActor
struct WritingHooks {
    var record: () async -> WriterRecord = { WriterRecord() }
    var choices = WriterChoices(file: nil)
    /// Brings a page to the front and asks for a suggestion at its caret. Gives
    /// back why it can't, for the person. Nil: there is no page to try it on.
    var tryIt: (() -> String?)?

    /// The page to try it on. Set when the app has its window.
    static weak var controller: ContextWindowController?

    static func live(_ vault: @escaping @MainActor () -> BaseVault) -> WritingHooks {
        WritingHooks(
            record: {
                let now = Date(), zone = TimeZone.current, first = Calendar.current.date(byAdding: .day, value: -(WriterRecord.days - 1), to: now) ?? now
                let rows = await UsageMetering.recorder.storedRows(fromDay: Meter.dayString(first, timeZone: zone), throughDay: Meter.dayString(now, timeZone: zone)) ?? []
                let vault = vault()
                let kept = await Task.detached(priority: .utility) { WriterLedger.shared.kept(since: first, in: vault) }.value
                return WriterRecord(rows: rows, kept: kept)
            },
            choices: .shared, tryIt: { controller.map(tryWriter) ?? "There is no page open." })
    }

    static func tryWriter(on controller: ContextWindowController) -> String? {
        controller.show()
        guard let view = controller.editor.view, let writer = view.extensions.lazy.compactMap({ $0 as? WriterExtension }).first else { return "There is no page open." }
        view.window?.makeFirstResponder(view)
        return writer.askNow()
    }
}

extension SettingsPanelModel {
    /// Tags as they are saved, one with `#` for each.
    func addWriterTag(_ raw: String, to id: String) -> Bool {
        guard let tag = Self.plainTag(raw) else { return false }
        let tags = writerTags(id)
        if !tags.contains(where: { PartsPlanner.tag($0) == tag }) { setText(id, (tags + ["#" + tag]).joined(separator: "\n")) }
        return true
    }

    /// Without its `#`, or nil when it isn't a tag.
    static func plainTag(_ raw: String) -> String? {
        let tag = PartsPlanner.tag(raw)
        return !tag.isEmpty && tag.allSatisfy { $0.isLetter || $0.isNumber || "-_/".contains($0) } && tag.contains(where: \.isLetter) ? tag : nil
    }

    func removeWriterTag(_ tag: String, from id: String) {
        setText(id, writerTags(id).filter { PartsPlanner.tag($0) != PartsPlanner.tag(tag) }.joined(separator: "\n"))
    }

    func writerTags(_ id: String) -> [String] { id == "writing.learnFrom" ? settings.writing.learnFrom : settings.writing.neverFrom }
}

/// "Learn how I write from" and "Never from": tags as chips, and a button for
/// another one.
struct WriterTagRow: View {
    @Bindable var model: SettingsPanelModel
    let id: String
    let title: String
    var fixed: [String] = []
    var fixedWords: [String] = []

    var body: some View {
        SettingsTagRow(
            id: id, title: title, tags: model.writerTags(id), fixed: fixed, fixedWords: fixedWords,
            add: { model.addWriterTag($0, to: id) }, remove: { model.removeWriterTag($0, from: id) })
            .settingHighlight(model, id)
    }
}

/// Tags as chips under a small heading, and a + for another one.
struct SettingsTagRow: View {
    let id: String
    let title: String
    let tags: [String]
    /// Shown like the others and never taken out: they hold whatever is set.
    var fixed: [String] = []
    var fixedWords: [String] = []
    /// False when it isn't a tag.
    let add: (String) -> Bool
    let remove: (String) -> Void
    @State private var draft: String?
    @State private var isRefused = false
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SettingsBlockLabel(text: title)
            ChipLines(spacing: 8) {
                ForEach(fixed, id: \.self) { SettingsChipLabel(text: $0).help("Always, whatever is set here") }
                ForEach(tags.filter { tag in !fixed.contains { PartsPlanner.tag($0) == PartsPlanner.tag(tag) } }, id: \.self) { tag in
                    WriterTagChip(tag: tag, id: "\(id).\(PartsPlanner.tag(tag))") { remove(tag) }
                }
                ForEach(fixedWords, id: \.self) { SettingsChipLabel(text: $0).help("Always, whatever is set here") }
                if draft != nil {
                    TextField("#tag", text: Binding(get: { draft ?? "" }, set: { if draft != nil { draft = $0; isRefused = false } }))
                        .textFieldStyle(.roundedBorder).frame(width: 130, height: 28)
                        .focused($isTyping).onAppear { isTyping = true }
                        .onSubmit(submit).onExitCommand { draft = nil }
                        .onChange(of: isTyping) { was, now in if was, !now, draft?.isEmpty == true { draft = nil } }
                        .accessibilityIdentifier("settings.\(id).new").accessibilityLabel("Tag for \(title)")
                } else {
                    Button { (draft, isRefused) = ("", false) } label: { Text("+").ctxLine(16, .secondary).frame(width: 28, height: 28).contentShape(Rectangle()) }
                        .buttonStyle(.plain).ctxFocusRing(radius: 6)
                        .help("Add a tag").accessibilityLabel("Add a tag to \(title)").accessibilityIdentifier("settings.\(id).add")
                }
            }
            if isRefused { Text("A tag has letters, numbers, - and / and no spaces.").ctxLine(13, .live) }
        }
    }

    private func submit() {
        guard let typed = draft, !typed.isEmpty else { draft = nil; return }
        if add(typed) { draft = nil } else { isRefused = true }
    }
}

/// A tag with a cross that shows under the pointer or with the keyboard.
private struct WriterTagChip: View {
    let tag: String
    let id: String
    let remove: () -> Void
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        SettingsChipLabel(text: tag)
            .overlay(alignment: .trailing) {
                if hovering || focused {
                    Button(action: remove) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.ctx(.secondary))
                            .frame(width: 20, height: 26).background(Color.ctx(.panel)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.trailing, 2).accessibilityHidden(true).help("Remove \(tag)")
                }
            }
            .onHover { hovering = $0 }
            .focusable().focused($focused)
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in remove(); return .handled }
            .contextMenu { Button("Remove", action: remove) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tag)
            .accessibilityHint("Press Delete to remove it")
            .accessibilityAction(named: "Remove", remove)
            .accessibilityIdentifier("settings.\(id)")
    }
}

/// "Last 30 days", and the offer to ask another model first.
struct WriterRecordView: View {
    @Bindable var model: SettingsPanelModel
    /// Changes when the offer was answered, so that it goes at once.
    @State private var answers = 0
    @State private var isRead = false

    private var record: WriterRecord? { model.writerRecord }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsBlockLabel(text: "Last 30 days")
            Text(record?.line ?? (isRead ? "This can’t be read right now." : " ")).ctxLine(15).lineLimit(1).minimumScaleFactor(0.9).frame(height: 22).padding(.top, 5)
                .accessibilityIdentifier("settings.writing.record")
            if let record, record.taken > 0 {
                Text(record.byModel).ctxLine(15, .secondary).lineLimit(1).truncationMode(.tail).frame(height: 22).padding(.top, 4)
                    .accessibilityLabel("Taken by model: \(record.byModel)")
            }
            if answers >= 0, model.modelForEveryJob == nil, let best = record?.better(than: model.writerModels, offered: model.writing.choices.offered) {
                HStack(spacing: 14) {
                    Text("You take \(WriterRecord.shortName(best)) most often.").ctxLine(14, .secondary)
                    Button {
                        model.setWriterModel(at: 0, best)
                        answer(best)
                    } label: { Text("Ask it first").ctxLine(14, .accent) }
                        .accessibilityIdentifier("settings.writing.offer.yes")
                    Button { answer(best) } label: { Text("Keep my order").ctxLine(14, .secondary) }
                        .accessibilityIdentifier("settings.writing.offer.no")
                }
                .buttonStyle(.plain).frame(height: 22).padding(.top, 6)
            }
        }
        .task {
            model.writerRecord = await model.writing.record()
            isRead = true
        }
    }

    /// Asked once, whatever the answer.
    private func answer(_ best: String) {
        model.writing.choices.offered.insert(best)
        answers += 1
    }
}
