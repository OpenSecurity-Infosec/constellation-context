import AppKit
import ContextDocuments
import ContextDomain
import ContextVault
import SwiftUI

/// "What the AI gets", beside the open file: each part in the order an AI
/// reads it, to leave out or put back.
struct AIReadingPanel: View {
    let model: AIReadingModel
    @FocusState private var isFocused: Bool

    static func width(in window: CGFloat) -> CGFloat { min(max(window * 0.39, 300), 460) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What the AI gets")
                .font(.system(size: 18, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(height: 27)
                .padding(.top, 64)
                .padding(.leading, 28)
            if let reading = model.reading, model.showsPages, let document = model.document {
                AIReadingPDF(model: model, reading: reading, document: document)
                    .padding(.top, 1)
                keepSwitch.padding(.leading, 28).padding(.bottom, 24)
            } else { whole.padding(.leading, 28) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Between the page's color and the tiles', which are over it.
        .background { ZStack { Color.ctx(.window); Color.ctx(.panel).opacity(0.5) } }
        .overlay(alignment: .leading) { Rectangle().fill(Color.ctx(.line)).frame(width: 1) }
        .contentShape(Rectangle())
        // With the keyboard here, ⌘Z is about the marks and not the note.
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onTapGesture { isFocused = true }
        // Beside a page there are fields to type in, and the page has the keys.
        .marksPassagesWithKeys(model.showsPages ? [] : model.markable.all, selection: model.selection) { model.toggle($0.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What the AI gets")
        .accessibilityIdentifier("library.ai")
    }

    private var whole: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let reading = model.reading {
                Text(Words.summary(reading, isKept: model.isKept, leftOut: model.leftOut.count))
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                    .padding(.trailing, 24)
                    .accessibilityIdentifier("library.ai.summary")
                if reading.canKeep { keepSwitch }
                if !model.isKept { question(reading) }
                if model.canNote, !model.isKept { AIReadingNote(model: model).padding(.top, 21).padding(.leading, -12).padding(.trailing, 16) }
                if let notice = model.notice { say(notice).accessibilityIdentifier("library.ai.notice") }
                if !model.isKept, reading.canMark || (reading.standing.isOut && !reading.isNameOnly) { list(reading) }
            } else {
                say(model.sentence ?? "Context is reading this file.").accessibilityIdentifier("library.ai.sentence")
                if model.mayRetry { button("Try Again", model.tryAgain) }
                if let notice = model.notice { say(notice) }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var keepSwitch: some View {
        Toggle(isOn: Binding(get: { model.isKept }, set: {
            isFocused = true
            model.keepFromAIs($0)
        })) { Text("Keep this whole file from AIs").font(.system(size: 14)) }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(.top, 14)
            .accessibilityIdentifier("library.ai.keep")
    }

    private func say(_ words: String) -> some View {
        Text(words)
            .font(.system(size: 14))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 14)
            .padding(.trailing, 24)
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title) {
            isFocused = true
            action()
        }
        .padding(.top, 10)
    }

    // MARK: - What Context has to ask

    @ViewBuilder
    private func question(_ reading: AIReading) -> some View {
        switch reading.standing {
        case .shared, .kept, .saysPrivate, .never: EmptyView()
        case .nameTaken(let path):
            say("Parts of it can’t be left out, because your note “\(Words.name(path))” has the name Context needs for the marks. Rename that note first.")
            reveal(path)
        case .changed(let lost):
            if lost > 0 {
                say(lost == 1 ? "One part you left out isn’t there any more, or reads differently now. Look for it below."
                    : "\(lost) parts you left out aren’t there any more, or read differently now. Look for them below.")
            }
            button("Use These Marks", model.useMarks).accessibilityIdentifier("library.ai.use")
        case .movedFrom(let companions):
            ForEach(companions, id: \.url) { companion in
                say("These marks belong to “\(Words.name(companion.source))”, which has the same content. Do they belong to this file too?")
                button("Yes, Use Them") { model.belongs(companion) }.accessibilityIdentifier("library.ai.yes")
            }
            button(companions.count == 1 ? "No, Start Without Marks" : "None of These", model.belongsToNone).accessibilityIdentifier("library.ai.no")
        case .notFullyChecked:
            say("There may be marks for it under another name, but Context can’t read every note in this folder.")
            HStack {
                button("It Has No Marks", model.hasNoMarks).accessibilityIdentifier("library.ai.none")
                button("Try Again", model.tryAgain)
            }
        case .damaged(let path):
            say("Context can’t read “\(Words.name(path))”, the note that holds its marks. Repair that note, or delete it to start without marks.")
            HStack {
                reveal(path)
                button("Try Again", model.tryAgain)
            }
        case .problem(_, let mayRetry):
            if mayRetry { button("Try Again", model.tryAgain) }
        }
    }

    @ViewBuilder
    private func reveal(_ path: String) -> some View {
        if let url = model.workspace()?.vault.url(forRelativePath: path) {
            button("Show the Note in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    // MARK: - The parts

    private func list(_ reading: AIReading) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(reading.rows) { self.row($0, reading) }
                }
                .padding(.leading, 12)
                .padding(.trailing, 20)
                .padding(.bottom, 24)
            }
            // Room for the frames, which stand a little outside the words.
            .padding(.leading, -12)
            .padding(.top, 14)
            .onChange(of: model.selection.id) { _, id in
                // The least that brings it into sight.
                guard let id else { return }
                scroll.scrollTo(id)
            }
        }
        .accessibilityIdentifier("library.ai.list")
    }

    private func row(_ row: AIReading.Row, _ reading: AIReading) -> AIReadingRow {
        let isHidden = reading.kind == .pdf && row.id.hasPrefix("h")
        return AIReadingRow(
            row: row, isLeftOut: model.leftOut.contains(row.id), isSelected: model.selection.id == row.id,
            canMark: reading.canMark, isPicture: [.pdf, .image].contains(reading.kind),
            hidden: isHidden ? model.hiddenWords[row.place] : nil,
            showHidden: isHidden && model.canShowHidden ? { model.showHiddenWords() } : nil,
            isShowingHidden: model.isShowingHidden,
            select: {
                isFocused = true
                model.selection.id = row.id
            },
            toggle: {
                isFocused = true
                model.toggle(row.id)
            })
    }

    /// Everything the panel says about a file as a whole.
    enum Words {
        static func name(_ path: String) -> String { TableNames.shown((path as NSString).lastPathComponent) }

        static func summary(_ reading: AIReading, isKept: Bool, leftOut: Int) -> String {
            if isKept { return "AIs get nothing from this file. To them it isn’t there." }
            switch reading.standing {
            case .saysPrivate(let inNote):
                return inNote ? "AIs get nothing from this file, because your note about it says it is private."
                    : "AIs get nothing from this file, because it says itself that it is private."
            case .changed: return "This file changed since you marked it. Until you say that the marks below are right, AIs get nothing from it."
            case .movedFrom, .notFullyChecked, .damaged: return "Context isn’t sure what you left out of this file. Until that is clear, AIs get nothing from it."
            case .never(let why): return why
            case .problem(let why, _): return why + " AIs get nothing from it."
            case .kept: return "" // the switch says so
            case .shared, .nameTaken: break
            }
            if reading.isNameOnly, reading.isNote {
                return "AIs that open this as a note get all of its text, with what the drawing is made of. Parts of it can’t be left out, but you can keep the whole file from them."
            }
            if reading.isNameOnly { return "AIs can’t read this kind of file. They only get its name, its kind and its size." }
            if reading.rows.isEmpty {
                return [.pdf, .image].contains(reading.kind) ? "The picture itself. Context found no words in it." : "This file is empty."
            }
            var words = switch reading.kind {
            case .pdf: "The page itself, and its words."
            case .image: "The picture itself, and its words."
            case .table: "Its tables, as these words."
            case .board: "The words on the board."
            default: "Its words."
            }
            if leftOut > 0 { words += leftOut == 1 ? " One part is left out." : " \(leftOut) parts are left out." }
            if reading.secrets > 0 {
                words += reading.secrets == 1 ? " One password or key is blacked out." : " \(reading.secrets) passwords or keys are blacked out."
            }
            if reading.isNote, leftOut > 0 {
                words += " While parts are left out, AIs can’t open this as a note or edit it. They get the rest as a file and in search."
            }
            return words
        }
    }
}

private struct AIReadingRow: View {
    let row: AIReading.Row
    let isLeftOut: Bool
    let isSelected: Bool
    let canMark: Bool
    let isPicture: Bool
    let hidden: String?
    let showHidden: (() -> Void)?
    let isShowingHidden: Bool
    let select: () -> Void
    let toggle: () -> Void
    @State private var isHovered = false
    @State private var showsAll = false

    private static let shortest = 700

    private var text: String {
        let text = row.length > Self.shortest && !showsAll ? row.text.prefix(Self.shortest) + "…" : row.text[...]
        // The empty lines after a paragraph are part of it, but only a gap here.
        return String(text[..<(text.lastIndex { !$0.isWhitespace }.map(text.index(after:)) ?? text.startIndex)])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if row.startsPlace {
                Text(row.place).font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 14)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(.system(size: 15))
                    .lineSpacing(5)
                    .foregroundStyle(isLeftOut ? .tertiary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let hidden {
                    Text(hidden).font(.system(size: 14)).foregroundStyle(.secondary)
                } else if let showHidden {
                    Button(isShowingHidden ? "Looking…" : "Show the Hidden Words", action: showHidden)
                        .buttonStyle(.plain).foregroundStyle(Color.ctxAccent).font(.system(size: 13)).disabled(isShowingHidden)
                }
                if row.length > Self.shortest {
                    Button(showsAll ? "Show Less" : "Show All") { showsAll.toggle() }
                        .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 13))
                }
                if isLeftOut {
                    Text(isPicture ? "Left out: blacked out on the picture and removed from the words, so it can’t slip through either way."
                        : "Left out: AIs don’t get these words.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                if canMark, isLeftOut || isHovered || isSelected {
                    Button(isLeftOut ? "Put back" : "Leave out", action: toggle)
                        .buttonStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(Color.ctxAccent)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(
                    isSelected ? Color.ctxAccent : isLeftOut ? Color.secondary.opacity(0.6) : .clear,
                    style: StrokeStyle(lineWidth: 1, dash: isLeftOut ? [4, 3] : []))
            }
            .padding(.horizontal, -10)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.place): \(text)\(hidden.map { ". Hidden words: " + $0 } ?? "")")
        .accessibilityValue(isLeftOut ? "Left out" : "Included")
        .accessibilityHint(canMark ? (isLeftOut ? "Puts it back" : "Leaves it out") : "")
        .accessibilityAddTraits(canMark ? .isButton : [])
        .accessibilityAction { if canMark { toggle() } }
        .accessibilityActions {
            if let showHidden { Button("Show the Hidden Words", action: showHidden) }
            if row.length > Self.shortest { Button(showsAll ? "Show Less" : "Show All") { showsAll.toggle() } }
        }
    }
}
