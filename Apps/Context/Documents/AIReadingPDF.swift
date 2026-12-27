import ContextDocuments
import ContextDomain
import SwiftUI

/// What the AI gets of a PDF, page by page: the pages as it sees them, what is
/// blacked out on the one in sight, the person's note to the AI, and a
/// question that goes with that page.
struct AIReadingPDF: View {
    let model: AIReadingModel
    let reading: AIReading
    let document: OpenedDocument

    private var pdf: PageAsk { model.pdf }
    private var number: Int { pdf.place.number }
    private var here: [Passage] { reading.pages.byPage[number] ?? [] }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView { content(scroll) }
                .scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: number, initial: true) { pdf.count() }
        .accessibilityIdentifier("library.pdf")
    }

    private func content(_ scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(summary)
                .font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 21)
                .accessibilityIdentifier("library.ai.summary")
            PDFThumbs(place: pdf.place, black: black, hash: reading.hash) { [document] in
                try await ReaderHelper().picture(ofPage: $0, in: document, longSide: 200)
            }
            .padding(.top, 19)
            page.padding(.top, 18)
            if let notice = model.notice {
                Text(notice).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                    .accessibilityIdentifier("library.ai.notice")
            }
            AIReadingNote(model: model).padding(.top, 21).padding(.leading, -12).padding(.trailing, -12)
            if let talk = pdf.talk {
                // The answer comes at the foot, often out of sight. The
                // question goes up, and there is room for it.
                PageAskView(pdf: pdf, model: talk.model) {
                    withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(Self.asking, anchor: .top) }
                }
                .id(Self.asking)
                .padding(.top, 24)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let asking = "asking"

    private var summary: String {
        var words = pdf.sendAs.sentence
        if let tokens = pdf.tokens { words += " About \(TokenCount.shown(tokens)) tokens for this page." }
        return words
    }

    private var black: [Int: [PassageArea]] {
        let out = reading.pages.all.filter { model.leftOut.contains($0.id) }.flatMap(\.areas)
        return Dictionary(grouping: out + reading.secretAreas, by: \.page)
    }

    // MARK: - The page in sight

    @ViewBuilder
    private var page: some View {
        let out = here.filter { model.leftOut.contains($0.id) }
        let hidden = here.filter { $0.id.hasPrefix("h") }
        VStack(alignment: .leading, spacing: 0) {
            Text("Page \(number)")
                .font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary)).frame(height: 20)
                .accessibilityIdentifier("library.pdf.page")
            Text(Self.sentence(out, of: here, isPicture: reading.rows.isEmpty))
                .font(.system(size: 15)).lineSpacing(6)
                .foregroundStyle(Color.ctx(.text))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7)
                .accessibilityIdentifier("library.pdf.leftOut")
            if !out.isEmpty { link("Put back") { model.putBack(Set(out.map(\.id))) }.accessibilityIdentifier("library.pdf.putBack") }
            if reading.secrets > 0 {
                Text(reading.secrets == 1 ? "One password or key in this file is blacked out too." : "\(reading.secrets) passwords or keys in this file are blacked out too.")
                    .font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)).padding(.top, 8)
                    .accessibilityIdentifier("library.pdf.secrets")
            }
            if let place = hidden.first?.place {
                if let words = model.hiddenWords[place] {
                    Text("Words on this page that nobody can see: \(words)")
                        .font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary)).padding(.top, 8)
                } else if model.canShowHidden {
                    link(model.isShowingHidden ? "Looking…" : "Show the Hidden Words") { model.showHiddenWords() }
                }
            }
        }
    }

    private func link(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(Color.ctx(.accent))
            .frame(height: 21).padding(.top, 8)
    }

    /// What of the page an AI doesn't get, by the first words of each part.
    static func sentence(_ all: [Passage], of page: [Passage], isPicture: Bool = false) -> String {
        let end = "blacked out on the picture and removed from the words, so"
        let gone = Set(all.map(\.id))
        // A heading stands for the part under it.
        let out = page.indices.filter { index in
            gone.contains(page[index].id) && !(index > 0 && gone.contains(page[index - 1].id) && isHeading(page[index - 1]) && !isHeading(page[index]))
        }.map { page[$0] }
        switch out.count {
        case 0:
            return isPicture ? "Nothing on this page is left out. Context found no words in this file, so parts of it can’t be left out."
                : "Nothing on this page is left out. Click a part of the page to leave it out."
        case 1: return "“\(name(out[0]))” is \(end) it can’t slip through either way."
        case 2: return "“\(name(out[0]))” and “\(name(out[1]))” are \(end) they can’t slip through either way."
        default: return "\(out.count) parts of this page are \(end) they can’t slip through either way."
        }
    }

    private static func isHeading(_ passage: Passage) -> Bool {
        let words = passage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.count <= 60 && !words.contains(where: \.isNewline) && words.last.map { !".,;:".contains($0) } == true
    }

    private static func name(_ passage: Passage) -> String {
        let line = passage.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? passage.place
        let words = line.trimmingCharacters(in: .whitespaces)
        guard words.count > 32 else { return words }
        let cut = words.prefix(32)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }
}

/// The person's note about the file, in the AI's color. It is kept in the
/// file's companion; the file itself never changes.
struct AIReadingNote: View {
    let model: AIReadingModel
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Write a note to the AI", text: Binding(get: { model.note }, set: { model.note = $0 }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineSpacing(5)
                .lineLimit(1...8)
                .foregroundStyle(Color.ctx(.strategy))
                .focused($isFocused)
                .onSubmit { model.saveNote(isSure: true) }
                .onChange(of: isFocused) { if !isFocused { model.saveNote() } }
                .accessibilityLabel("Your note to the AI")
                .accessibilityIdentifier("library.pdf.note")
            Spacer(minLength: 12)
            Text("Your note to the AI. The PDF is unchanged.")
                .font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary)).frame(height: 20)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        .background(Color.ctx(.strategy).opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.ctx(.strategy).opacity(0.38)))
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }
}

/// The question, how the page goes along, and what came back.
struct PageAskView: View {
    let pdf: PageAsk
    @ObservedObject var model: AskBarModel
    /// A question went off, or its answer is there.
    var onReply: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("Ask with this page")
            HStack(alignment: .bottom, spacing: 8) {
                AskFieldView(model: model)
                    .frame(height: model.fieldHeight)
                    .opacity(model.isWorking ? 0.6 : 1)
                if model.isWorking {
                    Button("Stop") { model.onStop() }
                        .buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(Color.ctx(.accent)).frame(height: 26)
                        .accessibilityLabel("Stop asking").accessibilityIdentifier("library.pdf.stop")
                }
            }
            .padding(.horizontal, 16).padding(.top, 7).padding(.bottom, 13)
            .background(Color.ctx(.window), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.ctx(.faint)))
            .padding(.top, 6)
            label("Send as").padding(.top, 22)
            ViewThatFits(in: .horizontal) { choices(20); choices(12); choices(6) }
            .padding(.top, 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Send as")
            if let told = pdf.told {
                Text(told).font(.system(size: 14)).foregroundStyle(Color.ctx(.secondary))
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
                    .accessibilityIdentifier("library.pdf.told")
            }
            reply
        }
        // Once the answer has its height.
        .onChange(of: model.isWorking) { Task { onReply() } }
    }

    private func label(_ words: String) -> some View {
        Text(words).font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary)).frame(height: 20)
    }

    private func choices(_ air: CGFloat) -> some View {
        HStack(spacing: 8) { ForEach(PageAsk.SendAs.allCases, id: \.self) { form in choice(form, air) } }
    }

    private func choice(_ form: PageAsk.SendAs, _ air: CGFloat) -> some View {
        let isChosen = pdf.sendAs == form
        return Button { pdf.sendAs = form } label: {
            Text(form.title)
                .font(.system(size: 14))
                .foregroundStyle(Color.ctx(isChosen ? .deep : .text))
                .padding(.horizontal, air)
                .frame(height: 34)
                .background(isChosen ? Color.ctx(.text) : .clear, in: RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius))
                .overlay(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius).strokeBorder(Color.ctx(isChosen ? .text : .faint)))
                .contentShape(Rectangle())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("library.pdf.form.\(form)")
    }

    @ViewBuilder
    private var reply: some View {
        switch model.stage {
        case .asking: EmptyView()
        case .working: label(about("Asking about")).padding(.top, 22)
        case .answer, .failed:
            label(about("About")).padding(.top, 22)
            AskReplyView(model: model, mostHeight: nil).padding(.top, 6)
        }
    }

    private func about(_ words: String) -> String { pdf.asked.map { "\(words) page \($0)" } ?? words }
}
