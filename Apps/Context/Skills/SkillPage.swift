import AppKit
import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// Board 42: a skill is a note with one more column. On the left what it says,
/// on the right where it goes: the tags and folders it comes with, the apps
/// that have a copy, and who read it lately.
struct SkillPage: View {
    @Bindable var library: LibraryModel
    @State private var model: SkillPageModel
    @State private var vim = VimStatus()

    /// Narrower than this and the two columns stand one under the other.
    static let twoColumns: CGFloat = 860
    /// From the window's side to the text.
    static let side: CGFloat = 70

    init(path: String, library: LibraryModel) {
        self.library = library
        _model = State(initialValue: SkillPageModel(path: path, library: library))
    }

    var body: some View {
        let file = SkillFile(parsing: library.text)
        GeometryReader { proxy in
            if proxy.size.width >= Self.twoColumns {
                HStack(spacing: 0) {
                    left(file, height: proxy.size.height, isWide: true).frame(width: (proxy.size.width * 720 / 1180).rounded())
                    Rectangle().fill(Color.ctx(.line)).frame(width: 1).accessibilityHidden(true)
                    ScrollView { SkillPlacesColumn(model: model, file: file).padding(.leading, 39).padding(.trailing, 52).padding(.vertical, 32) }
                }
            } else if library.editing {
                left(file, height: proxy.size.height, isWide: false)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        words(file, height: 0)
                        Rectangle().fill(Color.ctx(.line)).frame(height: 1).padding(.vertical, 28).accessibilityHidden(true)
                        SkillPlacesColumn(model: model, file: file)
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 32)
                }
                .overlay(alignment: .bottom) { heldRow { library.editing = true } }
            }
        }
        .accessibilityIdentifier("skill.page")
        .task(id: library.text) {
            // The first look at once; while the text changes, when it rests
            // and its save is done.
            if model.card != nil { do { try await Task.sleep(for: .seconds(1)) } catch { return } }
            await model.look()
        }
        // An edit in the other app is seen when the person comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow) === library.editor.window { Task { await model.look() } }
        }
        .sheet(item: $model.choice) { SkillCompare(model: model, choice: $0) }
    }

    @ViewBuilder
    private func left(_ file: SkillFile?, height: CGFloat, isWide: Bool) -> some View {
        if library.editing {
            VStack(spacing: 0) {
                // The front matter is a skill's first lines: no title there.
                PlainTextEditor(editor: library.editor, vim: vim, titlesFirstLine: false)
                    .accessibilityIdentifier("library.editor")
                    .overlay(alignment: .bottom) { heldRow() }
                    // The words stay where they were read.
                    .frame(maxWidth: isWide ? CanvasTypography.columnWidthRatio * ContextSettings.shared.fontSize + 2 * CanvasTypography.minSideMargin : .infinity)
                    .padding(.leading, isWide ? Self.side - CanvasTypography.minSideMargin : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VimLine(status: vim)
            }
        } else {
            ScrollView {
                words(file, height: height - 64).padding(.leading, Self.side).padding(.trailing, 40).padding(.vertical, 32)
            }
            .overlay(alignment: .bottom) { heldRow { library.editing = true } }
        }
    }

    private func heldRow(show: (() -> Void)? = nil) -> some View {
        HeldRow(page: library.editor.held, show: show, beneath: 44).padding(.bottom, library.status == nil ? 14 : 44)
    }

    // MARK: - What it says

    private func words(_ file: SkillFile?, height: CGFloat) -> some View {
        let warning = SkillPageModel.warning(file, folder: model.skill)
        return VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: name(file), size: 36 * SkillBody.scale).lineLimit(2).frame(minHeight: 46 * SkillBody.scale).offset(y: -3)
            Text(Self.subtitle(file, isRight: warning == nil))
                .font(.system(size: small)).foregroundStyle(Color.ctx(.secondary))
                .modifier(SkillLine(size: small, height: small * 1.5))
                .padding(.top, 6)
            if let warning {
                Text(warning).font(.system(size: small)).foregroundStyle(Color.ctx(.live))
                    .modifier(SkillLine(size: small, height: small * 1.5))
                    .padding(.top, 8)
                    .accessibilityIdentifier("skill.warning")
            }
            if let words = file?.description, !words.isEmpty {
                Text(words)
                    .font(.system(size: SkillBody.size)).foregroundStyle(Color.ctx(.secondary))
                    .textSelection(.enabled)
                    .modifier(SkillLine(size: SkillBody.size, height: 27 * SkillBody.scale))
                    .padding(.top, 19)
            }
            SkillBody(text: Self.body(file, library.text), skills: model.card?.skills ?? [], imageURL: library.imageURL, follow: model.follow)
                .padding(.top, 18)
            if let card = model.card, !card.files.isEmpty { withIt(card) }
            Spacer(minLength: 32)
            if warning == nil {
                Text("It\u{2019}s an ordinary SKILL.md folder, so any AI that reads skills can use it.")
                    .font(.system(size: small)).foregroundStyle(Color.ctx(.secondary))
                    .modifier(SkillLine(size: small, height: small * 1.5))
                    .padding(.bottom, 7)
            }
        }
        // As wide as lines are easy to read, whatever the window.
        .frame(maxWidth: 468 * SkillBody.scale, minHeight: max(0, height), alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The small lines on this side grow with the text beside them.
    private var small: CGFloat { 14 * SkillBody.scale }

    private func name(_ file: SkillFile?) -> String {
        file.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? model.skill
    }

    static func subtitle(_ file: SkillFile?, isRight: Bool) -> String {
        guard let file, isRight else { return "Skill" }
        let all = file.contextTags.map { "#" + $0 } + file.contextFolders.map { $0 + "/" }
        guard let last = all.last else { return "Skill" }
        let list = all.count == 1 ? last : all.dropLast().joined(separator: ", ") + " and " + last
        return "Skill \u{00B7} comes with " + list
    }

    /// The text without its front matter, and without a first line that only
    /// says the name again.
    static func body(_ file: SkillFile?, _ text: String) -> String {
        guard let file else { return text }
        let body = file.body.drop(while: \.isWhitespace)
        let first = body.prefix { !$0.isNewline }
        guard first.hasPrefix("# "), first.dropFirst(2).trimmingCharacters(in: .whitespaces).lowercased() == file.name.lowercased() else { return String(body) }
        return String(body.dropFirst(first.count))
    }

    private func withIt(_ card: SkillCard) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("With it")
                .font(.system(size: small, weight: .semibold)).foregroundStyle(Color.ctx(.text))
                .modifier(SkillLine(size: small, height: small * 1.5))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200 * SkillBody.scale, maximum: 220 * SkillBody.scale), spacing: 0, alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(card.files, id: \.self) { file in
                    Button { model.open(beside: file) } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: KindIcon.document.image(18)).foregroundStyle(Color.ctx(.accent)).accessibilityHidden(true)
                            Text(file).font(.system(size: 15 * SkillBody.scale)).foregroundStyle(Color.ctx(.text)).lineLimit(1).truncationMode(.middle)
                        }
                        .frame(minHeight: 24 * SkillBody.scale)
                        .padding(.trailing, 12)
                        .contentShape(Rectangle())
                        .ctxFocusRing(radius: 4)
                    }
                    .buttonStyle(.plain)
                    .help(file)
                    .accessibilityIdentifier("skill.file")
                }
            }
            .padding(.top, 6)
            if card.moreFiles > 0 {
                Text("and \(card.moreFiles) more").font(.system(size: small)).foregroundStyle(Color.ctx(.secondary)).padding(.top, 6)
            }
        }
        .padding(.top, 32)
    }
}

// MARK: - Where it goes

struct SkillPlacesColumn: View {
    @Bindable var model: SkillPageModel
    let file: SkillFile?
    @State private var isAdding = false
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    private var isRight: Bool { SkillPageModel.warning(file, folder: model.skill) == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CtxPageTitle(text: "Where it goes", size: 24).frame(height: 34)
            if file != nil {
                heading("In a note, it comes with").padding(.top, 14)
                chips.padding(.top, 7)
            }
            if let card = model.card {
                heading("On its own, it\u{2019}s in").padding(.top, 26)
                if card.isHidden {
                    small("This skill is kept from AIs, so no app gets a copy.")
                }
                VStack(spacing: 0) { ForEach(card.copies) { row($0, card) } }.padding(.top, 2)
                if let problem = model.problem { small(problem, .live).accessibilityIdentifier("skill.problem") }
                Rectangle().fill(Color.ctx(.line)).frame(height: 1).padding(.top, 14).accessibilityHidden(true)
                heading("Lately").padding(.top, 16)
                if card.uses.isEmpty {
                    small("No AI has read it yet.")
                } else {
                    VStack(spacing: 0) { ForEach(Array(card.uses.enumerated()), id: \.offset) { _, use in entry(use, card) } }.padding(.top, 9)
                }
            } else if let problem = model.problem {
                small(problem, .live).accessibilityIdentifier("skill.problem")
            }
        }
        .frame(maxWidth: 368, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ctx(.text))
            .frame(height: 21)
            .accessibilityAddTraits(.isHeader)
    }

    private func small(_ text: String, _ color: ThemeToken = .secondary) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Color.ctx(color))
            .modifier(SkillLine(size: 14, height: 21))
            .padding(.top, 9)
    }

    // MARK: The tags and folders

    private var chips: some View {
        ChipLines(spacing: 8) {
            ForEach(file?.contextTags ?? [], id: \.self) { tag in SkillChip(text: "#" + tag) { model.remove(tag: tag) } }
            ForEach(file?.contextFolders ?? [], id: \.self) { folder in SkillChip(text: folder + "/") { model.remove(folder: folder) } }
            if isAdding {
                TextField("#tag or Folder/", text: $typed)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.ctx(.text))
                    .focused($isTyping)
                    .onSubmit(add)
                    .onExitCommand { stopAdding() }
                    .onChange(of: isTyping) { was, now in if was, !now, typed.isEmpty { stopAdding() } }
                    .padding(.horizontal, 12)
                    .frame(width: 150, height: 28)
                    .background(Color.ctx(.deep), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.ctx(.accent), lineWidth: 1))
                    .accessibilityLabel("A tag or a folder")
                    .accessibilityIdentifier("skill.add.field")
                    .onAppear { isTyping = true }
            } else {
                Button { isAdding = true } label: {
                    Text("+").font(.system(size: 16)).foregroundStyle(Color.ctx(.secondary))
                        .frame(width: 14, height: 28).contentShape(Rectangle()).ctxFocusRing(radius: 4)
                }
                .buttonStyle(.plain)
                .help("Add a tag or a folder")
                .accessibilityLabel("Add a tag or a folder")
                .accessibilityIdentifier("skill.add")
            }
        }
    }

    private func add() {
        if typed.trimmingCharacters(in: .whitespaces).isEmpty { return stopAdding() }
        if model.add(typed) { stopAdding() }
    }

    private func stopAdding() { (typed, isAdding) = ("", false) }

    // MARK: The apps

    private func row(_ copy: SkillCopyLine, _ card: SkillCard) -> some View {
        let canGo = isRight && !card.isHidden
        return HStack(spacing: 0) {
            Text(copy.name).font(.system(size: 16)).foregroundStyle(Color.ctx(.text)).frame(width: 130, alignment: .leading)
            Text(copy.words).font(.system(size: 14)).foregroundStyle(Color.ctx(copy.look))
                .frame(minWidth: 104, alignment: .leading)
                .accessibilityIdentifier("skill.copy.state")
            Group {
                if copy.state == .behind, canGo {
                    word("Update", id: "skill.update") { await model.put(in: copy) }
                } else if copy.canCompare, canGo {
                    word("Show me", id: "skill.show") { await model.showMe(copy) }
                }
            }
            .padding(.leading, 16)
            Spacer(minLength: 8)
            if let isOn = copy.isOn(canGo: canGo) {
                CtxToggle(label: "In \(copy.name)", isOn: Binding(get: { isOn }, set: { on in
                    Task { if on { await model.put(in: copy) } else { await model.takeAway(from: copy) } }
                }))
                .disabled(model.isBusy)
                .accessibilityIdentifier("skill.copy.switch")
            }
        }
        .lineLimit(1)
        .frame(height: 38)
    }

    private func word(_ text: String, id: String, _ work: @escaping () async -> Void) -> some View {
        Button { Task { await work() } } label: {
            Text(text).font(.system(size: 14)).foregroundStyle(Color.ctx(.accent)).fixedSize()
                .contentShape(Rectangle()).ctxFocusRing(radius: 4)
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy)
        .accessibilityIdentifier(id)
    }

    // MARK: Lately

    private func entry(_ use: SkillUse, _ card: SkillCard) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let note = use.note, card.notesThere.contains(note) {
                    Button { model.open(note) } label: {
                        Text(Self.title(note)).font(.system(size: 15)).foregroundStyle(Color.ctx(.accent)).lineLimit(1)
                            .contentShape(Rectangle()).ctxFocusRing(radius: 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("skill.use.note")
                } else {
                    Text(use.note.map(Self.title) ?? "On its own").font(.system(size: 15)).foregroundStyle(Color.ctx(.text)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(Self.day(use.at)).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)).fixedSize()
            }
            .frame(height: 22)
            Text(Self.reader(use.reader)).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)).lineLimit(1).frame(height: 18)
        }
        .frame(height: 48, alignment: .top)
        .accessibilityElement(children: .combine)
    }

    static func title(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// "Today", "Yesterday", "Dec 16".
    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let before = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: before) { return "Yesterday" }
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    /// What an app calls itself, in its own spelling where Context knows it.
    static func reader(_ name: String) -> String {
        switch name.lowercased() {
        case "writer": "you, writing"
        case "claude-code", "claude code": "Claude Code"
        case "servitor": "Servitor"
        case "os-chat", "os chat": "OS Chat"
        case "codex": "Codex"
        case "unknown": "an AI that gave no name"
        default: name
        }
    }
}

/// One tag or folder. The × shows under the pointer; VoiceOver and the
/// context menu have the same action.
private struct SkillChip: View {
    let text: String
    let remove: () -> Void
    @State private var isOver = false

    var body: some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Color.ctx(.text))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 300)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color.ctx(.panel), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.ctx(.faint), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if isOver {
                    Button(action: remove) {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.ctx(.deep))
                            .frame(width: 16, height: 16).background(Color.ctx(.secondary), in: Circle()).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: 5, y: -5)
                    .help("Remove \(text)")
                    .accessibilityHidden(true)
                }
            }
            .onHover { isOver = $0 }
            .contextMenu { Button("Remove \(text)", action: remove) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
            .accessibilityAction(named: "Remove", remove)
            .accessibilityIdentifier("skill.chip")
    }
}
