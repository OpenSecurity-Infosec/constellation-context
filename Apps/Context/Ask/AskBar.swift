import AppKit
import SwiftUI

/// What the card over a circled part shows and says. The session fills it in;
/// the view only draws it and calls back.
@MainActor
final class AskBarModel: ObservableObject {
    enum Stage: Equatable {
        case asking
        case working
        case answer(String, streaming: Bool)
        case failed(String, needsSettings: Bool)
    }

    static let width: CGFloat = 460
    /// The most an answer takes before it scrolls.
    static let answerHeight = AskRooms().answer
    static let placeholder = "Ask about this part"

    @Published var stage: Stage = .asking
    @Published var words = ""
    /// The question that the answer is for.
    @Published var asked = ""
    @Published var modelName = ""
    @Published var canSwitch = false
    @Published var partTitle = ""
    @Published var shapeLine = ""
    @Published var picture: NSImage?
    /// What was painted over or left out, in a sentence.
    @Published var told: String?
    /// The answer can be drawn on the board.
    @Published var canDraw = false
    @Published var isDrawn = false
    @Published var fieldHeight: CGFloat = PromptTextView.lineHeight
    /// Less than the usual in a window with no room for that.
    @Published var width = AskBarModel.width
    @Published var rooms = AskRooms()
    var mostAnswer: CGFloat { rooms.answer }
    /// What of the question shows.
    var fieldShown: CGFloat { min(fieldHeight, rooms.field) }
    var hasReply: Bool {
        switch stage {
        case .answer, .failed: true
        case .asking, .working: false
        }
    }

    let field = PromptTextView()

    var onSend: () -> Void = {}
    var onStop: () -> Void = {}
    var onDraw: () -> Void = {}
    var onCopy: () -> Void = {}
    var onSettings: () -> Void = {}
    var onEscape: () -> Void = {}
    /// Returns whether a model was switched.
    var onSwitch: () -> Bool = { false }

    var isWorking: Bool {
        switch stage {
        case .working, .answer(_, streaming: true): true
        default: false
        }
    }

    /// The answer, when it is whole.
    var finishedAnswer: String? {
        if case .answer(let text, streaming: false) = stage { text } else { nil }
    }

    init() {
        field.isRichText = false
        field.drawsBackground = false
        field.font = PromptTextView.font
        field.textColor = ContextTheme.color(.text)
        field.insertionPointColor = ContextTheme.color(.accent)
        field.allowsUndo = true
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.textContainerInset = .zero
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.lineFragmentPadding = 0
        field.setAccessibilityLabel("Question about the circled part")
        field.setAccessibilityIdentifier("ask.field")
        field.placeholder = Self.placeholder
        field.delegate = fieldDelegate
        field.onSend = { [weak self] in self?.onSend() }
        field.onEscape = { [weak self] in self?.onEscape() }
        field.onTab = { [weak self] in self?.onSwitch() ?? false }
        field.onInsert = { [weak self] in
            guard let self, finishedAnswer != nil, canDraw, !isDrawn else { return false }
            onDraw()
            return true
        }
        field.onCopy = { [weak self] in
            guard let self, finishedAnswer != nil else { return false }
            onCopy()
            return true
        }
        field.onHeight = { [weak self] in
            guard let self, abs(fieldHeight - $0) > 0.5 else { return }
            fieldHeight = $0
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = PromptTextView.lineHeight
        paragraph.maximumLineHeight = PromptTextView.lineHeight
        field.defaultParagraphStyle = paragraph
        field.typingAttributes = [.font: PromptTextView.font, .foregroundColor: ContextTheme.color(.text), .paragraphStyle: paragraph]
    }

    private lazy var fieldDelegate = FieldDelegate(model: self)

    private final class FieldDelegate: NSObject, NSTextViewDelegate {
        weak var model: AskBarModel?
        init(model: AskBarModel) { self.model = model }
        func textDidChange(_ notification: Notification) {
            guard let model, let view = notification.object as? NSTextView else { return }
            MainActor.assumeIsolated { if model.words != view.string { model.words = view.string } }
        }
    }

    func clearWords() {
        words = ""
        field.string = ""
        field.measure()
    }
}

/// Puts the card's text view into SwiftUI. It is made once, with the model, so
/// it can take the keyboard the moment the card is there.
struct AskFieldView: NSViewRepresentable {
    let model: AskBarModel

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.documentView = model.field
        model.field.autoresizingMask = [.width]
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let field = model.field
        if field.string != model.words, !field.hasMarkedText() {
            field.string = model.words
            field.measure()
        }
        field.isEditable = !model.isWorking
    }
}

/// The card of board 15, 460 by 196 as drawn there: the question, the part as a picture with the shapes
/// it goes along with, who is asked, and Ask. The answer comes below, and
/// does nothing to the board until it is drawn there.
struct AskBarView: View {
    @ObservedObject var model: AskBarModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AskFieldView(model: model)
                .frame(height: model.fieldShown)
                .opacity(model.isWorking ? 0.6 : 1)
                // 16 and 18 on the board. AppKit puts all the spare height of
                // a line above its words, a browser half of it.
                .padding(.top, 13).padding(.bottom, 21)
            rule
            if model.rooms.showsPart {
                part.padding(.top, AskRooms.overPart)
                if model.hasReply { rule.padding(.top, 20) }
            }
            switch model.stage {
            case .answer, .failed:
                AskReplyView(model: model, mostHeight: model.mostAnswer).padding(.vertical, 20)
                rule.padding(.bottom, 20)
            case .asking, .working:
                Color.clear.frame(height: 23)
            }
            footer
        }
        .padding(.horizontal, 20).padding(.bottom, 21)
        .frame(width: model.width)
        .ctxPanel(radius: CtxMetrics.popoverRadius, popover: true)
        // Room for the shadow, which the view would cut.
        .padding(Self.bleed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ask about the circled part")
        .accessibilityIdentifier("ask.card")
    }

    static let bleed: CGFloat = 24

    private var rule: some View { Rectangle().fill(Color.ctx(.line)).frame(height: 1) }

    private var part: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let picture = model.picture {
                    Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .accessibilityLabel("The circled part, as a picture")
                } else {
                    Rectangle().fill(Color.clear)
                        .accessibilityHidden(true)
                }
            }
            .padding(2)
            .frame(width: 66, height: 44)
            // The picture's own ground, so that it has no edge in the frame.
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.ctx(.deep)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.ctx(.line), lineWidth: 1))
            .accessibilityIdentifier("ask.picture")
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.partTitle)
                    .font(.system(size: 15)).foregroundStyle(Color.ctx(.text))
                    .frame(minHeight: 22)
                Group {
                    if !model.shapeLine.isEmpty {
                        Text(model.shapeLine).accessibilityIdentifier("ask.shapes")
                    }
                    if let told = model.told {
                        Text(told).accessibilityIdentifier("ask.told")
                    }
                }
                .font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary))
                .frame(minHeight: 20)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        // As high as the picture when there are fewer words.
        .frame(minHeight: AskRooms.leastPart, alignment: .top)
        .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !model.modelName.isEmpty {
                HStack(spacing: 10) {
                    Text(String(model.modelName.first.map { String($0).uppercased() } ?? ""))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.ctx(.deep))
                        .frame(width: 24, height: 24).background(Circle().fill(Color.ctx(.accent)))
                        .accessibilityHidden(true)
                    Text(model.modelName).font(.system(size: 15)).foregroundStyle(Color.ctx(.text)).lineLimit(1).truncationMode(.middle)
                    if model.canSwitch {
                        Text("⇥ to switch").font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary)).lineLimit(1).fixedSize()
                            .padding(.leading, 7)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.canSwitch ? "Asking \(model.modelName). Tab switches to another model." : "Asking \(model.modelName)")
                .accessibilityIdentifier("ask.model")
            }
            Spacer(minLength: 0)
            if model.isWorking {
                Text("Working…").font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary))
                Button { model.onStop() } label: { Text("Stop").frame(minWidth: Self.buttonWords) }
                    .buttonStyle(.ctxOutline)
                    .accessibilityLabel("Stop asking").accessibilityHint("Escape also stops")
                    .accessibilityIdentifier("ask.stop")
            } else {
                Button { model.onSend() } label: { Text("Ask ↵").frame(minWidth: Self.buttonWords) }
                    .buttonStyle(.ctxPrimary)
                    .disabled(model.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Ask").accessibilityHint("Return does the same")
                    .accessibilityIdentifier("ask.send")
            }
        }
    }

    /// 90 with the style's own room at the sides.
    private static let buttonWords: CGFloat = 58
}

/// What came back: the answer with what can be done with it, or why there is
/// none. The same in the card over a circled part and beside a page.
struct AskReplyView: View {
    @ObservedObject var model: AskBarModel
    var mostHeight: CGFloat? = 220

    var body: some View {
        switch model.stage {
        case .answer(let text, let streaming): answer(text, streaming: streaming)
        case .failed(let sentence, let needsSettings):
            if let mostHeight {
                // In the place of an answer and its buttons.
                ScrollView { failure(sentence, needsSettings: needsSettings) }
                    .frame(maxHeight: mostHeight + AskRooms.buttons)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                failure(sentence, needsSettings: needsSettings)
            }
        case .asking, .working: EmptyView()
        }
    }

    private func answer(_ text: String, streaming: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let mostHeight {
                ScrollView { words(text) }
                    .frame(maxHeight: mostHeight)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                words(text)
            }
            if !streaming {
                if model.isDrawn {
                    Text("Drawn on the board. Undo takes it back.")
                        .font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary))
                        .accessibilityIdentifier("ask.drawn")
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Copy") { model.onCopy() }
                        .buttonStyle(.ctxOutline).accessibilityIdentifier("ask.copy")
                        .accessibilityHint("Shift Command C does the same")
                    if model.canDraw, !model.isDrawn {
                        Button("Draw on board") { model.onDraw() }
                            .buttonStyle(.ctxPrimary).accessibilityIdentifier("ask.draw")
                            .accessibilityHint("Writes the answer on the board next to the circled part, as one step that Undo takes back. Command Return does the same")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer")
    }

    private func words(_ text: String) -> some View {
        Text(PromptBoxView.readable(text))
            .font(.system(size: 15, design: .serif)).lineSpacing(5)
            .foregroundStyle(Color.ctx(.text))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("ask.answer")
    }

    private func failure(_ sentence: String, needsSettings: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sentence).font(.system(size: 14)).foregroundStyle(Color.ctx(.text))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ask.failed")
            if needsSettings {
                Button("Open Settings") { model.onSettings() }
                    .buttonStyle(.ctxOutline).accessibilityIdentifier("ask.settings")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
