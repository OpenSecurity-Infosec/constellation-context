import ContextAI
import ContextDomain
import ContextStore
import SwiftUI

/// The zen canvas: full-bleed text and nothing else. A header (pad,
/// More) and the note-position dots live in hover bands at the
/// edges and fade in only when the pointer goes there. Every action is also
/// in the menu bar and the right-click menu.
struct ContextEditorRoot: View {
    weak var controller: ContextWindowController?
    @ObservedObject var chrome: ZenChrome
    let editor: OpenEditor
    var pad: Pad = .scratch
    var pads: [Pad] = []
    var project: ProjectInfo?
    var inspectorOpen = false
    var aiState: AIState = .idle
    var handoffNotice: String?
    var liveCount: Int
    var noteIndex: Int = 0
    /// See `NoteOrigin` and `OpenerPill`.
    var maker: String?
    var request: String?
    var opener: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var slashFragment: String? = nil
    @State private var slashRange: NSRange = NSRange(location: 0, length: 0)
    @State private var slashSelected: Int = 0
    @State private var vim = VimStatus()

    var body: some View {
        HStack(spacing: 0) {
            canvas
            if inspectorOpen {
                NoteInspector(controller: controller, pad: pad, project: project, escCloses: aiState == .idle)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeOut(duration: 0.2), value: inspectorOpen)
        .background(Color.ctxEditorBackground)
        .ctxWindowBorder()
        .ignoresSafeArea()
        .frame(minWidth: 360, minHeight: 240)
    }

    private var canvas: some View {
        ZStack {
            page
            VStack(spacing: 0) {
                // Hidden draws clear, never opacity 0: opacity removes the
                // controls from the accessibility tree. Hit testing is off
                // while hidden, so the mouse cannot click them either.
                CanvasHeader(controller: controller, pad: pad, pads: pads, visible: chrome.header, maker: maker, aiGets: $chrome.aiGets, shareAnchor: chrome.shareAnchor, onKeyboardFocus: { chrome.setKeyboardPinned($0) })
                    .allowsHitTesting(chrome.header)
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    if let handoffNotice {
                        Text(verbatim: handoffNotice).font(.caption).foregroundStyle(Color.ctx(.secondary))
                            .padding(8).background(Color(nsColor: ContextTheme.panelBackground), in: RoundedRectangle(cornerRadius: 10))
                            .allowsHitTesting(false)
                    }
                    if aiState != .idle {
                        // Above the line that says which mode Vim is in.
                        aiCard.padding(.bottom, vim.mode != nil && liveCount <= 1 ? VimLine.height - 10 : 0)
                    } else {
                        HeldRow(page: editor.held, beneath: vim.mode == nil && opener == nil ? 40 : 0).padding(.bottom, vim.mode != nil && opener == nil ? VimLine.height - (liveCount <= 1 ? 10 : 0) : 0)
                        if let opener {
                            // The note-position dots go below it, when there are any.
                            OpenerPill(request: request, name: opener)
                                .padding(.bottom, openerBottom - (liveCount > 1 ? 30 : 10))
                        }
                    }
                    CanvasFooter(footerVisible: chrome.footer, positionFlash: chrome.positionFlash, liveCount: liveCount, noteIndex: noteIndex)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
        .overlay { morePanel }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: chrome.header)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: chrome.footer)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: chrome.positionFlash)
    }

    /// The small panel under the more tile. A click anywhere else closes it.
    @ViewBuilder
    private var morePanel: some View {
        if chrome.morePanel, let controller {
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { chrome.morePanel = false }
                    .accessibilityHidden(true)
                MorePanel(controller: controller, switches: controller.moreSwitches, close: { chrome.morePanel = false })
                    .padding(.top, MorePanel.top)
                    .padding(.trailing, HeaderMetrics.tileTrailing)
            }
        }
    }

    /// The `::` list has the keys, unless an input method is using them.
    private var slashTakesKeys: Bool {
        slashFragment != nil && !(vim.mode != nil && ContextTextView.active?.hasMarkedText() == true)
    }

    private var page: some View {
        VStack(spacing: 0) {
            editorPage.belowHeader()
            if opener != nil {
                // The page ends above the pill, so that never lies on the text.
                Color.clear
                    .frame(height: openerBottom + CtxMetrics.pillHeight + OpenerPill.above - (vim.mode != nil ? VimLine.height : 0))
                    .accessibilityHidden(true)
            }
            VimLine(status: vim)
        }
        .onChange(of: vim.mode) { _, mode in
            if let mode, mode != .insert { slashFragment = nil }
        }
    }

    /// Above Vim's line when that is there.
    private var openerBottom: CGFloat { vim.mode != nil ? VimLine.height + 8 : OpenerPill.bottom }

    private var editorPage: some View {
        ZStack(alignment: .topLeading) {
            PlainTextEditor(editor: editor, vim: vim, isOverlay: true, undoElsewhere: controller?.undoElsewhere, sourceActions: controller?.sourceActions, titlesFirstLine: pad != .clipboard, onSlash: { fragment, range in
                slashFragment = fragment
                slashRange = range
                slashSelected = 0
            }, onImagePaste: { image in
                controller?.handleImageDrop(image)
            }, onComposing: { composing in
                if composing { controller?.chrome.typing() }
            }, contextMenuItems: {
                controller?.noteMenuItems(for: .canvas) ?? []
            }, onTab: {
                takeSlashTab()
            }, onEscape: {
                guard chrome.morePanel else { return false }
                chrome.morePanel = false
                return true
            })
                .font(.system(size: ContextSettings.shared.fontSize))
            if let fragment = slashFragment, !SlashCommand.completions(matching: fragment, extensions: []).isEmpty {
                slashPopup(fragment: fragment)
            }
        }
        .onKeyPress(.return) {
            if slashTakesKeys, let fragment = slashFragment {
                let matches = SlashCommand.completions(matching: fragment, extensions: [])
                if slashSelected < matches.count {
                    runSlashCommand(matches[slashSelected].name)
                    return .handled
                }
            }
            return .ignored
        }
        .onKeyPress(.escape) {
            if slashTakesKeys {
                slashFragment = nil
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.downArrow) {
            if slashTakesKeys, let fragment = slashFragment {
                let matches = SlashCommand.completions(matching: fragment, extensions: [])
                slashSelected = min(slashSelected + 1, matches.count - 1)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.upArrow) {
            if slashTakesKeys {
                slashSelected = max(slashSelected - 1, 0)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.tab) { takeSlashTab() ? .handled : .ignored }
        .onDrop(of: [.fileURL, .tiff, .png], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadDataRepresentation(forTypeIdentifier: "public.image") { data, _ in
                    if let data, let image = NSImage(data: data) {
                        let captured = image
                        Task { @MainActor in controller?.handleImageDrop(captured) }
                    }
                }
                _ = p.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, _ in
                    if let data, let urlString = String(data: data, encoding: .utf8),
                       let url = URL(string: urlString), let image = NSImage(contentsOf: url) {
                        let captured = image
                        Task { @MainActor in controller?.handleImageDrop(captured) }
                    }
                }
            }
            return true
        }
    }

    /// Tab chooses the highlighted `::` command. True if it did.
    private func takeSlashTab() -> Bool {
        guard slashTakesKeys, let fragment = slashFragment else { return false }
        let matches = SlashCommand.completions(matching: fragment, extensions: [])
        guard slashSelected < matches.count else { return false }
        runSlashCommand(matches[slashSelected].name)
        return true
    }

    /// `::` autocomplete popup: type to filter, Tab/↑↓ to move, Return to run.
    /// Deterministic builtins only.
    private func slashPopup(fragment: String) -> some View {
        let matches = SlashCommand.completions(matching: fragment, extensions: [])
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(matches.indices, id: \.self) { i in
                Button {
                    runSlashCommand(matches[i].name)
                } label: {
                    HStack {
                        Text("::\(matches[i].name)")
                            .font(.system(.body).monospaced())
                        Text(matches[i].hint)
                            .font(.caption).foregroundStyle(Color.ctx(.secondary))
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(i == slashSelected ? Color.ctxAccent.opacity(0.25) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.ctxPanelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .shadow(radius: 8)
        .frame(width: 280)
        .offset(x: ZenMetrics.textInset.width, y: ZenMetrics.textInset.height + 24)
    }

    private func runSlashCommand(_ name: String) {
        controller?.runSlashCommand(name: name, tokenRange: slashRange)
        slashFragment = nil
    }

    /// AI proposals float over the bottom of the canvas until accepted or
    /// rejected.
    @ViewBuilder
    private var aiCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch aiState {
            case .idle:
                EmptyView()
            case .thinking(let label):
                HStack {
                    ProgressView().controlSize(.small)
                    Text(label).font(.caption).foregroundStyle(Color.ctx(.secondary))
                    Spacer()
                    Button("Cancel") { controller?.cancelAI() }
                        .keyboardShortcut(.cancelAction)
                }
            case .failed(let message):
                HStack {
                    Text(message).font(.caption).foregroundStyle(Color.ctx(.secondary))
                    Spacer()
                    Button("OK") { controller?.cancelAI() }
                        .keyboardShortcut(.cancelAction)
                }
            case .ready(let proposal, let target):
                HStack {
                    Text("\(proposal.action.title) → \(target.label)")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Reject") { controller?.rejectProposal() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("overlay.ai.reject")
                    Button("Accept") { controller?.acceptProposal() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("overlay.ai.accept")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(proposal.diff.enumerated()), id: \.offset) { _, line in
                            diffRow(line)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("overlay.ai.drawer")
    }

    private func diffRow(_ line: DiffLine) -> some View {
        let marker: String
        let style: Color
        switch line.kind {
        case .same: marker = "  "; style = .ctx(.secondary)
        case .added: marker = "+ "; style = .ctx(.text)
        case .removed: marker = "− "; style = .ctx(.secondary)
        }
        return Text(marker + line.text)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(style)
            .strikethrough(line.kind == .removed)
            .background(line.kind == .added ? Color.ctxAccent.opacity(0.12) : Color.clear)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The note's text view. What it says is the `OpenEditor`'s business: typing
/// goes to it, and it puts text that changed somewhere else on the page.
/// SwiftUI only mounts and styles the view. Provisional (marked) text from
/// input methods and macOS inline predictions is never saved or overwritten.
struct PlainTextEditor: NSViewRepresentable {
    let editor: OpenEditor
    /// What the line below the page shows; see `VimLine`.
    let vim: VimStatus
    /// The overlay's commands and AI proposals act on `ContextTextView.active`.
    var isOverlay = false
    /// See `ContextTextView.undoElsewhere`.
    var undoElsewhere: UndoManager?
    /// Given, a note an AI made shows without its front matter and with links
    /// to what it was made from. See `MadePage.swift`.
    var sourceActions: SourceActions?
    /// Clipboard entries are snippets, not documents, so they get no title.
    var titlesFirstLine = true
    var onCaret: ((Int) -> Void)?
    var onIndent: ((ChecklistItem.IndentDirection) -> Void)?
    var onSlash: ((String, NSRange) -> Void)?
    var onImagePaste: ((NSImage) -> Void)?
    /// Reports input-method composition starting and ending.
    var onComposing: ((Bool) -> Void)?
    var contextMenuItems: (() -> [NSMenuItem])?
    /// What adds to this editor; see `EditorExtension`. Asked once, when the
    /// page is made.
    var extensions: (ContextTextView) -> [EditorExtension] = { EditorExtensionRegistry.make(for: $0) }
    /// Tab offered to the `::` list before anything else. True takes it.
    var onTab: (() -> Bool)?
    /// Esc in the text: true when something over the page took it.
    var onEscape: (() -> Bool)?

    func makeNSView(context: Context) -> NSScrollView {
        let tv = ContextTextView()
        if isOverlay {
            ContextTextView.active = tv
            tv.undoElsewhere = undoElsewhere
        }
        tv.sourceActions = sourceActions
        tv.hidesMadeHeader = sourceActions != nil
        tv.onCaret = { caret in onCaret?(caret) }
        tv.onIndent = onIndent
        tv.onTab = { onTab?() ?? false }
        tv.onSlash = { fragment, range in onSlash?(fragment, range) }
        tv.onOpenURL = { url in NSWorkspace.shared.open(url) }
        tv.onImagePaste = { image in onImagePaste?(image) }
        tv.onComposing = { composing in onComposing?(composing) }
        tv.contextMenuItems = contextMenuItems
        tv.onEscape = onEscape
        tv.isAutomaticLinkDetectionEnabled = false
        tv.font = ContextTheme.bodyFont
        tv.titlesFirstLine = titlesFirstLine
        tv.isRichText = false
        tv.usesFontPanel = false
        tv.backgroundColor = .clear
        tv.insertionPointColor = ContextTheme.accent
        tv.selectedTextAttributes = [.backgroundColor: ContextTheme.accent.withAlphaComponent(0.3)]
        // An inset is the same above and below; `bottomExtra` moves the text
        // up so that the extra room is all under the last line.
        tv.bottomExtra = ZenMetrics.textBottomExtra
        tv.topFade = ZenMetrics.headerFade
        tv.pagePlacement = true
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainerInset = NSSize(width: ZenMetrics.textInset.width, height: ZenMetrics.textInset.height + ZenMetrics.textBottomExtra / 2)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        context.coordinator.editor = editor
        context.coordinator.styleKey = ContextTheme.typographyKey
        tv.vimStatus = vim
        tv.followVimSwitch()
        tv.followEditorSwitches()
        tv.install(extensions(tv), scroll: scroll)
        editor.attach(tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? ContextTextView else { return }
        tv.onComposing = { composing in onComposing?(composing) }
        tv.contextMenuItems = contextMenuItems
        tv.applyEditorSwitches()
        tv.onEscape = onEscape
        // Restyle when the text size, theme, or pad changes. Renders run
        // several times a second, so only on a real change.
        let key = ContextTheme.typographyKey
        if (context.coordinator.styleKey != key || tv.titlesFirstLine != titlesFirstLine), !tv.hasMarkedText() {
            context.coordinator.styleKey = key
            tv.titlesFirstLine = titlesFirstLine
            tv.insertionPointColor = ContextTheme.accent
        tv.selectedTextAttributes = [.backgroundColor: ContextTheme.accent.withAlphaComponent(0.3)]
            tv.restyleInPlace()
            tv.vim?.refresh()
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let tv = scroll.documentView as? ContextTextView else { return }
        coordinator.editor?.detach(tv)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        var editor: OpenEditor?
        var styleKey: String?
    }
}

/// NSTextView that pastes text without styling (Markdown kept) and
/// reports changes.
/// Applies Link Shrink: pasted URLs display shortened while the full URL
/// is preserved for open/copy. Links render clickable.
///
/// It keeps its own undo list, because AppKit's holds bare positions that are
/// wrong once text from elsewhere is put in. The list is this page's alone: a
/// field in the same window has another, and it ends with the note. The rule:
///
/// - ⌘Z takes back what the person did on this page, and a change made for
///   them between `beforeChange()` and `afterChange()` (an AI's edit they
///   kept), which is one step of its own.
/// - A change from outside is never a step. It goes in underneath: every step
///   is moved to where its words are now, and the part of a step whose words
///   the outside change touched is dropped. So no ⌘Z or ⇧⌘Z, however many,
///   brings back a text without the outside change.
/// - Taking back a kept AI edit is an edit to the text and not the engine's
///   undo, which would take back the whole turn, in other notes too, and has
///   no way forward again. The engine reads the file and sees for itself: with
///   the old bytes back the change is waiting again, and after ⇧⌘Z it is kept.
final class ContextTextView: NSTextView {
    /// How much more room there is below the text than above it.
    var bottomExtra: CGFloat = 0
    /// The top of the visible part is faded over this distance, so a line
    /// brought into view goes below it.
    var topFade: CGFloat = 0

    /// Typewriter scroll needs room under the last line, so that it can
    /// reach the height the caret's line stays at.
    var typewriterRoom: CGFloat = 0
    /// How often `typewrite` has scrolled or checked; a key is followed by one.
    var typewriteCount = 0

    override var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x + sideShift, y: origin.y - (bottomExtra + typewriterRoom) / 2 - headerRoom)
    }

    /// Room a panel over the page takes from its right side. The column moves
    /// to the left of it. 0 puts it back in the middle.
    var sideRoom: CGFloat = 0 {
        didSet {
            guard sideRoom != oldValue else { return }
            placePage()
            invalidateTextContainerOrigin()
            needsDisplay = true
        }
    }
    private var sideShift: CGFloat = 0

    /// Whether the page is set in the centred column of the design. The
    /// column's width scales with the text size and keeps 32 points from
    /// each side; the title starts 96 from the window's top in a tall
    /// window and nearer in a short one.
    var pagePlacement = false
    private var resizeWatch: NSObjectProtocol?
    private(set) var extensions: [EditorExtension] = []
    var switchesWatch: NSObjectProtocol?

    /// Hands the extensions their page. Call once, when it is made.
    func install(_ list: [EditorExtension], scroll: NSScrollView) {
        extensions = list
        for part in list { part.install(textView: self, scroll: scroll) }
    }

    /// Follows the window's size, which the page's top space depends on.
    private func watchWindowSize() {
        resizeWatch = nil
        guard pagePlacement, let window else { return }
        resizeWatch = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.placePage() }
        }
        placePage()
    }

    /// Sets the text container's inset from the width of the view and the
    /// height of the window. Unchanged insets are left alone, so this never
    /// starts a layout of its own.
    func placePage() {
        guard pagePlacement else { return }
        let width = enclosingScrollView?.contentSize.width ?? bounds.width
        let height = window?.contentView?.bounds.height ?? enclosingScrollView?.bounds.height ?? 0
        guard width > 0, height > 0 else { return }
        let page = CanvasTypography.page(width: width, height: height, textSize: ContextSettings.shared.fontSize, columnRatio: look.columnRatio)
        var side = page.sideInset, shift: CGFloat = 0
        if sideRoom > 0 {
            let left = min(page.sideInset, 70), column = min(page.column, max(240, width - sideRoom - left - 50))
            side = (width - column) / 2
            shift = left - side
        }
        if shift != sideShift {
            sideShift = shift
            invalidateTextContainerOrigin()
            needsLayout = true
        }
        let inset = NSSize(width: side, height: max(ZenMetrics.textInset.height, page.titleTop - ZenMetrics.headerHeight) + (bottomExtra + typewriterRoom) / 2)
        guard abs(inset.width - textContainerInset.width) > 0.01 || abs(inset.height - textContainerInset.height) > 0.01 else { return }
        textContainerInset = inset
        needsLayout = true
    }

    /// The caret is two points wide.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var thin = rect
        thin.size.width = CanvasTypography.caretWidth
        super.drawInsertionPoint(in: thin, color: color, turnedOn: flag)
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        guard topFade > 0, rect.height + topFade < visibleRect.height else { return super.scrollToVisible(rect) }
        let top = max(bounds.minY, rect.minY - topFade)
        return super.scrollToVisible(NSRect(x: rect.minX, y: top, width: rect.width, height: rect.maxY - top))
    }

    /// See `MadePage.swift`.
    var hidesMadeHeader = false
    var sourceActions: SourceActions?
    var shownSources: [String] = []
    var sourcesRow: MadeFromRow?
    var heightForSources: CGFloat = 0 { didSet { takeHeight() } }
    /// How much front matter is styled away.
    private(set) var collapsedHeader = 0
    /// The little height it still has. The page is moved up by it.
    var headerRoom: CGFloat = 0 { didSet { if headerRoom != oldValue { invalidateTextContainerOrigin() } } }
    private var revealWaits = false

    /// Something that lies on the page came, went or moved.
    func overlaysMoved() { if sourcesRow != nil { needsLayout = true } }

    /// Styles the page again when the front matter has to come or go.
    func checkHeader() {
        guard !hasMarkedText(), headerToHide() != collapsedHeader else { return }
        if vim != nil && selectedRange().location < collapsedHeader { refreshStyling() }
        else { restyleInPlace() }
        // A proposal may have let the person select the now-hidden YAML.
        if vim == nil, collapsedHeader > 0, selectedRanges.contains(where: { $0.rangeValue.location < collapsedHeader }) {
            setSelectedRanges(selectedRanges, affinity: selectionAffinity, stillSelecting: false)
        }
    }

    /// The page has new text from the person, never provisional.
    var onChange: ((String) -> Void)?
    /// Called before the person's edit, so that it is made to the latest text.
    var willEdit: (() -> Void)?
    /// The text without what is being composed: what `steps` lead up to.
    private(set) var page = ""
    private var steps: [EditStep] = []
    private var undone: [EditStep] = []
    /// Whether the next letter may join the last step.
    private var isTypingRun = false
    private var selectionBeforeEdit: NSRange?
    /// What the next edit is called in the menu.
    private var nextName = "Typing"
    /// Inside one of AppKit's own edits, which must finish before the page is
    /// handed on, since handing it on can change it.
    private var editDepth = 0
    private var hasTokenUnderCaret = false
    /// The mouse is selecting on this page, or dragging text from it. Nothing
    /// from elsewhere is put in meanwhile, and a drop is handed on when it is
    /// over, because it is made of more than one edit.
    var isMouseSelecting = false { didSet { mouseChanged() } }
    var isMouseDragging = false { didSet { mouseChanged() } }
    var isMouseBusy: Bool { isMouseSelecting || isMouseDragging }
    private var editWaits = false
    var onProvisionalEdit: ((Bool) -> Void)?
    /// The mouse is done here; what waited can go in.
    var onMouseUp: (() -> Void)?
    var onCaret: ((Int) -> Void)?
    var onIndent: ((ChecklistItem.IndentDirection) -> Void)?
    var onTab: (() -> Bool)?
    var onOpenURL: ((URL) -> Void)?
    var onSlash: ((String, NSRange) -> Void)?
    var onImagePaste: ((NSImage) -> Void)?
    /// True while an input method is composing marked text.
    var onComposing: ((Bool) -> Void)?
    /// Note actions shown above the standard text items on right-click.
    var contextMenuItems: (() -> [NSMenuItem])?
    /// Esc in the text: true when something over the page took it.
    var onEscape: (() -> Bool)?
    /// Whether a prose note's first line is set as a title.
    var titlesFirstLine = true
    /// False in a code file: no title, no Markdown marks, no shortened links.
    /// The page's `EditorExtension` colors the text instead, and is told
    /// `styling(lines: nil)` for the whole page, or an empty range after an
    /// edit, since it follows edits itself (`textChanged`).
    var stylesAsMarkdown = true
    /// Where the title was last put, in a note with properties above it.
    private var titleBelowProperties: Int?
    /// All of the text has its styling.
    private var isStyled = false
    /// The type of the page's words: a page of finished writing has its own.
    private(set) var look = PageLook.plain
    let pageTag = PageTag()
    /// Which lines are drawn with their Markdown marks.
    private(set) lazy var quiet = QuietMarks(self)
    /// The overlay's text view, so accepted AI proposals can be applied
    /// as a native, undoable edit.
    static weak var active: ContextTextView?
    /// Nil while Vim mode is off, and then nothing here differs.
    private(set) var vim: EditorVim?
    var vimStatus = VimStatus()
    /// Vim has begun an undo step that isn't over.
    private var isVimStepOpen = false
    private var vimMoment: VimMoment?
    /// The edit under way is this one of Vim's, so nothing needs to be compared.
    private var vimEdit: TextEdit?
    /// Inside an edit by the keyboard or the Edit menu, not one made by a
    /// command or an AI.
    private var handDepth = 0
    /// Inside words that a feature writes for the person.
    private var isWritingForThem = false

    // MARK: - Text from elsewhere

    override var string: String {
        get { super.string }
        set {
            super.string = newValue
            page = newValue
            isStyled = false
            forgetSteps()
            held?.end()
            held = nil
            vim?.begin()
            for part in extensions { part.textReplaced() }
        }
    }

    /// AppKit's undo stays off; see the rule above.
    override var allowsUndo: Bool {
        get { false }
        set {}
    }

    private lazy var history = PageHistory(self)
    override var undoManager: UndoManager? { history }

    /// Undoes changes accepted here to other notes. ⌘Z goes there in its turn,
    /// and when this page has no steps left.
    weak var undoElsewhere: UndoManager?
    /// Set while one of them is taken back, by those that ⇧⌘Z can do again.
    var again: StepAgain?
    private var isDoingAgain = false

    /// Something waits in the prompt box at the foot of the page: an answer,
    /// or words the person began to write there.
    var isPromptWaiting = false

    /// What is being kept on this page right now, for the step that makes.
    var keeping: Set<HeldKey> = []

    /// Nobody has typed or clicked here since it was opened.
    private(set) var isUntouched = true

    /// Another note: a fresh page with the caret at the end.
    func load(_ text: String) {
        isUntouched = true
        string = text
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        refreshStyling()
    }

    /// Makes the page say `text` by changing only the words that differ, with
    /// the caret and selection on the same words and the page standing still.
    func show(_ text: String, asStep: Bool) {
        guard !hasMarkedText() else { return }
        let edit = TextEdit.between(page, text, wholeWords: true)
        guard !edit.isEmpty else { return }
        put(edit) { selection, moved in
            guard asStep else {
                (steps, undone) = EditStep.moved(steps, undone, over: edit)
                return
            }
            closeVimStep()
            if isDoingAgain {
                // It takes the place of the step it makes again. What was taken
                // back before that is still ahead, moved by what differs.
                var was = page
                if !keeping.isEmpty, undone.last?.kept == keeping, let step = undone.popLast() { was = step.edit.applied(to: page) }
                let rest = TextEdit.between(was, text, wholeWords: true)
                if !rest.isEmpty { (_, undone) = EditStep.moved([], undone, over: rest) }
            }
            record(EditStep(edit: edit, before: selection, after: moved, name: "AI Edit", kept: keeping))
        }
    }

    /// Changes a few places at once because the person said so: one step, the
    /// caret on the same words and the page standing still. False when the
    /// page can't take it now, or has just changed underneath.
    func change(_ edit: TextEdit, named name: String) -> Bool {
        guard !edit.isEmpty, isEditable, !hasMarkedText(), editDepth == 0 else { return false }
        let was = page
        willEdit?()
        guard TextEdit.same(was, page) else { return false }
        put(edit) { selection, moved in
            closeVimStep()
            record(EditStep(edit: edit, before: selection, after: moved, name: name))
        }
        closeVimStep()
        onChange?(page)
        return true
    }

    /// An edit that isn't typed. `record` gets the selection before and after.
    private func put(_ edit: TextEdit, record: (NSRange, NSRange) -> Void) {
        let selection = selectedRange(), place = placeOnScreen()
        let moved = edit.place(of: selection, in: page)
        record(selection, moved)
        isTypingRun = false
        if let vim { vim.whileFollowing { make(edit) } } else { make(edit) }
        setSelectedRange(vim?.changed(edit, selection: moved) ?? moved)
        refreshStyling(after: edit)
        vim?.refresh()
        for part in extensions { part.textChanged(edit: edit, by: .other) }
        // Only lines coming or going above move what is on screen.
        if let place, edit.changes.contains(where: { $0.at < place.index && ($0.old + $0.new).contains(0x0A) }) {
            scroll(edit.place(of: place.index, lineStart: false), to: place.top)
        } else if let place { layOut(edit, above: edit.place(of: place.index, lineStart: false), at: place.top) }
        // The `::` list holds a position in the text.
        if hasTokenUnderCaret { checkSlashTrigger() }
    }

    /// A changed line above the visible part has no height until it is laid
    /// out, and what is on screen would move up by that. Only those lines are
    /// laid out: the whole page takes long in a long note.
    private func layOut(_ edit: TextEdit, above index: Int, at top: CGFloat) {
        guard let layout = textLayoutManager, let scroll = enclosingScrollView else { return }
        var shift = 0, isAbove = false
        for change in edit.changes {
            let start = change.at + shift
            shift += change.growth
            guard start < index else { break }
            let lines = (string as NSString).paragraphRange(for: NSRange(location: start, length: change.new.count))
            guard let from = layout.location(layout.documentRange.location, offsetBy: lines.location), let to = layout.location(from, offsetBy: lines.length),
                  let range = NSTextRange(location: from, end: to) else { continue }
            layout.ensureLayout(for: range)
            isAbove = true
        }
        if isAbove, let now = self.top(of: index) { self.scroll(by: now - scroll.contentView.bounds.minY - top) }
    }

    private func make(_ edit: TextEdit) {
        guard let storage = textStorage else { return }
        storage.beginEditing()
        for change in edit.changes.reversed() {
            storage.replaceCharacters(in: NSRange(location: change.at, length: change.old.count), with: String(decoding: change.new, as: UTF16.self))
        }
        storage.endEditing()
        page = edit.applied(to: page)
        held?.follow(edit)
    }

    /// Does something to the lines from `index` on that leaves the text as it
    /// is, with the lines on screen staying where they are.
    /// A page that was only just opened stays at its top instead.
    func standStill(from index: Int, _ change: () -> Void) {
        let place = isUntouched ? nil : placeOnScreen()
        change()
        if let place, index < place.index { scroll(place.index, to: place.top) }
    }

    /// The caret if it shows, or else the first letter that does, and how far
    /// down the visible part it is. For selected words it is the place in them
    /// where the caret was before, if that is given, or else their start.
    func placeOnScreen(caretWas: Int? = nil) -> (index: Int, top: CGFloat)? {
        guard window != nil, let visible = enclosingScrollView?.contentView.bounds else { return nil }
        let selection = selectedRange()
        let before = caretWas.flatMap { $0 >= selection.location && $0 <= NSMaxRange(selection) ? $0 : nil }
        for caret in [before, selection.location].compactMap({ $0 }) {
            if let top = top(of: caret), top >= visible.minY, top < visible.maxY { return (caret, top - visible.minY) }
        }
        let first = characterIndexForInsertion(at: NSPoint(x: textContainerOrigin.x, y: visible.minY + 1))
        return top(of: first).map { (first, $0 - visible.minY) }
    }

    /// All of the page in another theme or text size, with the same words on
    /// screen. Restyled lines have only guessed heights until they are laid
    /// out, and in a long note the page would land somewhere else.
    func restyleInPlace() {
        // At its top a page stays at its top.
        let isScrolled = (enclosingScrollView?.contentView.bounds.minY ?? 0) > 0
        let place = isScrolled ? placeOnScreen() : nil
        refreshStyling()
        placePage()
        if let place { scroll(place.index, to: place.top) }
    }

    func top(of index: Int) -> CGFloat? {
        guard let layout = textLayoutManager, let place = layout.location(layout.documentRange.location, offsetBy: index) else { return nil }
        var top: CGFloat?
        layout.enumerateTextSegments(in: NSTextRange(location: place), type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
            top = frame.minY
            return false
        }
        return top.map { $0 + textContainerOrigin.y }
    }

    /// The least the view needs: for a chip below the last line, which AppKit
    /// doesn't count, and for the place just scrolled to.
    var heightForChips: CGFloat = 0 { didSet { takeHeight() } }
    private var heightForPlace: CGFloat = 0 { didSet { takeHeight() } }

    /// What the scroll view asks for, so that an empty page fills the window.
    private var plainMinSize = NSSize.zero

    override var minSize: NSSize {
        get { super.minSize }
        set {
            plainMinSize = newValue
            takeHeight()
        }
    }

    private func takeHeight() {
        super.minSize = NSSize(width: plainMinSize.width, height: max(plainMinSize.height, heightForChips, heightForPlace, heightForSources))
        if max(heightForChips, heightForPlace, heightForSources) > frame.height { setFrameSize(NSSize(width: frame.width, height: super.minSize.height)) }
    }

    func scroll(_ index: Int, to top: CGFloat) {
        // Places are guesses until everything above is laid out, and lines
        // laid out before the edit still say where they were then.
        if let layout = textLayoutManager, let end = layout.location(layout.documentRange.location, offsetBy: index),
           let above = NSTextRange(location: layout.documentRange.location, end: end) {
            layout.invalidateLayout(for: layout.documentRange)
            layout.ensureLayout(for: above)
        }
        guard let scroll = enclosingScrollView, let now = self.top(of: index) else { return }
        self.scroll(by: now - scroll.contentView.bounds.minY - top)
    }

    /// Moves the page under the window by so much.
    func scroll(by off: CGFloat) {
        guard abs(off) > 0.5, let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = (bounds.origin.y + off).rounded()
        // The view gets its new height at its next layout; until then the
        // place may be past its end, and a view that ends there is scrolled back.
        heightForPlace = bounds.maxY
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: - The person's edits

    /// The page has text the person entered. Provisional text is not theirs yet.
    @discardableResult
    private func commitPage() -> TextEdit? {
        guard editDepth == 0, !hasMarkedText() else { return nil }
        var new = string
        new.makeContiguousUTF8()
        let before = selectionBeforeEdit ?? selectedRange()
        selectionBeforeEdit = nil
        // Vim's `.` needs to know which way a letter was deleted.
        let caret = vim == nil ? before.location : min(before.location, selectedRange().location)
        let edit = vimEdit ?? TextEdit.between(page, new, wholeWords: false, caret: caret)
        if !edit.isEmpty {
            page = new
            let step = EditStep(edit: edit, before: before, after: selectedRange(), name: nextName)
            if vimEdit != nil { vim?.madeEdit() } else { vim?.changedByHand(edit) }
            if isVimStepOpen, vimEdit != nil || handDepth > 0 {
                continueVimStep(step)
            } else if isTypingRun, !isVimStepOpen, let last = steps.last, let joined = last.joined(with: step) {
                steps[steps.count - 1] = joined
                undone = []
            } else {
                closeVimStep()
                record(step)
            }
            isTypingRun = step.isOneLetter
            held?.follow(edit)
        }
        refreshStyling(after: edit)
        held?.catchUp()
        vim?.refresh()
        // Also when nothing changed: an outside change may have waited for
        // the input method to finish.
        if isMouseBusy {
            editWaits = true
            onProvisionalEdit?(true)
        } else {
            onChange?(new)
            onProvisionalEdit?(false)
        }
        onCaret?(selectedRange().location)
        checkSlashTrigger()
        guard !edit.isEmpty else { return nil }
        let source: HandHistory.Source = !isWritingForThem && (vimEdit != nil || handDepth > 0) ? .hand : .other
        for part in extensions { part.textChanged(edit: edit, by: source) }
        if EditorSwitches.typewriterScroll, !isMouseBusy { typewrite() }
        return edit
    }

    private func mouseChanged() {
        guard !isMouseBusy else { return }
        quiet.follow()
        quiet.cameNear()
        handOnWaitingEdit()
        onMouseUp?()
    }

    func handOnWaitingEdit() {
        guard editWaits else { return }
        editWaits = false
        onChange?(page)
        if !hasMarkedText() { onProvisionalEdit?(false) }
    }

    /// For leaving the note, whatever the mouse is doing.
    func releaseMouse() {
        guard isMouseBusy else { return }
        isMouseSelecting = false
        isMouseDragging = false
    }

    /// A feature puts in words the person took from it, such as a suggestion.
    /// They are the person's step to undo and no edit by hand: nobody should
    /// learn from them what the person does.
    func writeForThem(_ body: () -> Void) {
        let was = isWritingForThem
        isWritingForThem = true
        body()
        isWritingForThem = was
    }

    private func edit(_ body: () -> Void) {
        editDepth += 1
        handDepth += 1
        body()
        editDepth -= 1
        defer { handDepth -= 1 }
        if editDepth == 0, !hasMarkedText() { commitPage() }
    }

    override func breakUndoCoalescing() {
        super.breakUndoCoalescing()
        isTypingRun = false
    }

    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        if ranges.contains(where: { touchesHiddenHeader($0.rangeValue, byHand: handDepth > 0) }) {
            selectionBeforeEdit = nil
            return false
        }
        if selectionBeforeEdit == nil { selectionBeforeEdit = selectedRange() }
        layOutCaretsLine()
        // Here AppKit notes its own undo step, whatever `allowsUndo` says.
        let manager = undoManager
        manager?.disableUndoRegistration()
        defer { manager?.enableUndoRegistration() }
        return super.shouldChangeText(inRanges: ranges, replacementStrings: replacementStrings)
    }

    /// In a line that comes to show its marks and isn't laid out yet AppKit
    /// puts the caret on the next one after an edit, and what is typed then
    /// lands there.
    private func layOutCaretsLine() {
        guard stylesAsMarkdown, let storage = textStorage, storage.editedMask.isEmpty, let layout = textLayoutManager else { return }
        let line = storage.mutableString.paragraphRange(for: NSRange(location: min(selectedRange().location, storage.length), length: 0))
        guard let start = layout.location(layout.documentRange.location, offsetBy: line.location), let end = layout.location(start, offsetBy: line.length),
              let range = NSTextRange(location: start, end: end) else { return }
        layout.ensureLayout(for: range)
    }

    /// Brings the page up to date before an edit to `range`, and says where
    /// that range is then.
    private func upToDate(_ range: NSRange) -> NSRange {
        // `unmarkText` can insert the text itself, and then the page is behind.
        guard !hasMarkedText(), editDepth == 0 else { return range }
        let old = page
        willEdit?()
        guard range.location != NSNotFound, !TextEdit.same(old, page) else { return range }
        return TextEdit.between(old, page, wholeWords: true).place(of: range, in: old)
    }

    private func bringUpToDate() { _ = upToDate(NSRange(location: NSNotFound, length: 0)) }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        let range = upToDate(replacementRange)
        edit {
            super.insertText(text, replacementRange: range)
        }
    }

    override func unmarkText() {
        edit { super.unmarkText() }
    }

    override func cut(_ sender: Any?) {
        bringUpToDate()
        named("Cut") { super.cut(sender) }
    }

    override func delete(_ sender: Any?) {
        bringUpToDate()
        named("Delete") { super.delete(sender) }
    }

    private func named(_ name: String, _ body: () -> Void) {
        nextName = name
        handDepth += 1
        body()
        handDepth -= 1
        nextName = "Typing"
    }

    // MARK: - Undo

    private func record(_ step: EditStep) {
        steps.append(step)
        // Each outside change moves every step, so there is an end to them.
        if steps.count > 500 { steps.removeFirst() }
        // Doing one again leaves those that were taken back before it.
        if !isDoingAgain { undone = [] }
    }

    /// An AI's change to another note, accepted while this page was open.
    func recordElsewhere(_ name: String) {
        let place = selectedRange()
        closeVimStep()
        record(EditStep(edit: TextEdit(), before: place, after: place, name: name, isElsewhere: true))
        isTypingRun = false
    }

    /// The name of the step ⌘Z or ⇧⌘Z would take, nil without one.
    func nextStep(undo: Bool) -> String? {
        if let step = undo ? steps.last : undone.last { return step.name }
        return undo && undoElsewhere?.canUndo == true ? undoElsewhere?.undoActionName : nil
    }

    /// How many times ⌘Z has something to take back on this page.
    var stepCount: Int { steps.count }

    /// What comes next is a step of its own, also in Vim's Insert mode, where
    /// the typing since `i` is one step that stays open.
    func closeUndoStep() { closeVimStep() }

    func nameLastStep(_ name: String) {
        if !steps.isEmpty { steps[steps.count - 1].name = name }
    }

    @objc func undo(_ sender: Any?) { history.undo() }
    @objc func redo(_ sender: Any?) { history.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let isOn = validateHeld(item) { return isOn }
        guard item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) else {
            return super.validateUserInterfaceItem(item)
        }
        let isUndo = item.action == #selector(undo(_:))
        (item as? NSMenuItem)?.title = isUndo ? history.undoMenuItemTitle : history.redoMenuItemTitle
        return isUndo ? history.canUndo : history.canRedo
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool { validateUserInterfaceItem(item) }

    private func forgetSteps() {
        steps = []
        undone = []
        isTypingRun = false
        selectionBeforeEdit = nil
        nextName = "Typing"
        endVimStep()
    }

    func stepThroughHistory(undo isUndo: Bool) {
        if hasMarkedText() { discardComposition() }
        willEdit?()
        isTypingRun = false
        if isUndo, steps.last?.isElsewhere ?? true {
            let step = steps.popLast()
            again = nil
            if undoElsewhere?.canUndo == true { undoElsewhere?.undo() }
            if var step, let again {
                step.again = again
                undone.append(step)
            }
            again = nil
            return
        }
        if !isUndo, let step = undone.last, step.isElsewhere {
            undone.removeLast()
            isDoingAgain = true
            // It records a step of its own when it could be done.
            step.again?.run()
            isDoingAgain = false
            return
        }
        if !isUndo, let kept = undone.last?.kept, !kept.isEmpty {
            // Kept once more, which makes the same step again (`show`). The
            // files are read first, and what others changed there moves the
            // steps, so this one stays with them until then.
            isDoingAgain = true
            let mayComeBack = heldPage?.keepAgain(kept) ?? true
            isDoingAgain = false
            guard undone.last?.kept == kept else { return scrollRangeToVisible(selectedRange()) }
            if !mayComeBack, let step = undone.popLast() {
                (_, undone) = EditStep.moved([], undone, over: step.edit.inverse)
                return
            }
        }
        guard var step = isUndo ? steps.popLast() : undone.popLast() else { return }
        step.isOpen = false
        let edit = isUndo ? step.edit.inverse : step.edit
        make(edit)
        if isUndo { undone.append(step) } else { steps.append(step) }
        let length = (string as NSString).length
        let wanted = vim?.steppedThrough(edit, step, isUndo: isUndo) ?? (isUndo ? step.before : step.after)
        let start = min(wanted.location, length)
        setSelectedRange(NSRange(location: start, length: min(wanted.length, length - start)))
        refreshStyling(after: edit)
        vim?.refresh()
        for part in extensions { part.textChanged(edit: edit, by: .step) }
        scrollRangeToVisible(selectedRange())
        onChange?(page)
        if isUndo, !step.kept.isEmpty { heldPage?.tookBack(step.kept) }
    }

    /// ⌘Z while composing takes the provisional text away as well.
    func discardComposition() {
        editDepth += 1
        inputContext?.discardMarkedText()
        super.unmarkText()
        let extra = TextEdit.between(string, page, wholeWords: false)
        textStorage?.beginEditing()
        for change in extra.changes.reversed() {
            textStorage?.replaceCharacters(in: NSRange(location: change.at, length: change.old.count), with: String(decoding: change.new, as: UTF16.self))
        }
        textStorage?.endEditing()
        editDepth -= 1
        selectionBeforeEdit = nil
        // The line it was on has lost its paragraph style.
        refreshStyling()
        onComposing?(false)
        if !editWaits { onProvisionalEdit?(false) }
    }

    override func paste(_ sender: Any?) {
        paste(from: .general, sender: sender)
    }

    /// Paste from `board`. Split out so tests can drive the Markdown
    /// clean-up with a private pasteboard instead of the general one.
    func paste(from board: NSPasteboard, sender: Any? = nil) {
        // Text only, Markdown kept: styling is dropped, structure stays.
        if let s = board.string(forType: .string) {
            // Code is pasted as it is: a zero-width joiner or a no-break space may be data.
            let clean = stylesAsMarkdown ? PlainText.normalizePaste(s) : s
            named("Paste") { insertText(clean, replacementRange: selectedRange()) }
            shrinkURLsAroundSelection()
            return
        }
        // Rich image with no text (screenshots, copied graphics): route to
        // on-device OCR instead of embedding an attachment.
        if let image = board.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage {
            onImagePaste?(image)
            return
        }
        super.paste(sender)
    }

    override func doCommand(by selector: Selector) {
        bringUpToDate()
        // Tab nests / Shift+Tab outdents the list line the caret is on. The
        // order for Tab is: the `::` list, then an extension's suggestion
        // (both see the key before it gets here), then this.
        if selector == #selector(insertTab(_:)) || selector == #selector(insertBacktab(_:)) {
            let direction: ChecklistItem.IndentDirection = selector == #selector(insertTab(_:)) ? .in : .out
            if let onIndent { onIndent(direction); return }
            if indentListLine(direction) { return }
            if moveToCell(forward: direction == .in) { return }
        }
        handDepth += 1
        super.doCommand(by: selector)
        handDepth -= 1
    }

    override func setMarkedText(
        _ string: Any,
        selectedRange: NSRange,
        replacementRange: NSRange
    ) {
        let range = upToDate(replacementRange)
        onProvisionalEdit?(true)
        edit { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: range) }
        onComposing?(hasMarkedText())
    }

    override func didChangeText() {
        super.didChangeText()
        overlaysMoved()
        // Marked text is provisional (an input method mid-composition or a
        // macOS inline prediction). Report only committed text.
        guard !hasMarkedText() else {
            onComposing?(true)
            return
        }
        onComposing?(false)
        commitPage()
    }

    /// Fires onSlash while the caret sits on a `::token`.
    private func checkSlashTrigger() {
        // The list is for someone typing.
        if let vim, vim.engine.mode != .insert { return }
        // A token never reaches over a line, and the note can be long.
        guard let text = textStorage?.mutableString else { return }
        let place = selectedRange().location
        let lineRange = text.lineRange(for: NSRange(location: place, length: 0))
        let line = text.substring(with: lineRange)
        guard let caretIndex = Range(NSRange(location: place - lineRange.location, length: 0), in: line)?.lowerBound else { return }
        let caret = line.distance(from: line.startIndex, to: caretIndex)
        let token = SlashCommand.token(at: caret, in: line)
        hasTokenUnderCaret = token != nil
        guard let found = token else { return }
        let fragment = String(found.token.dropFirst(2))
        let start = line.index(line.startIndex, offsetBy: found.range.lowerBound)
        let end = line.index(line.startIndex, offsetBy: found.range.upperBound)
        var range = NSRange(start..<end, in: line)
        range.location += lineRange.location
        onSlash?(fragment, range)
    }

    /// Re-applies display styling: typography, then links. After an edit that
    /// can't reach further, only on the lines it touched.
    func refreshStyling(after edit: TextEdit? = nil) {
        guard !hasMarkedText(), let storage = textStorage else { return }
        guard stylesAsMarkdown else {
            let afterEdit = isStyled && edit != nil
            isStyled = true
            for part in extensions { part.styling(storage: storage, lines: afterEdit ? NSRange(location: 0, length: 0) : nil) }
            return
        }
        quiet.attach()
        let header = headerToHide()
        let edited = header == collapsedHeader ? edit.flatMap(linesToStyle) : nil
        collapsedHeader = header
        if titlesFirstLine { pageTag.look(in: storage.mutableString, lines: edited, caret: edited == nil ? nil : selectedRange().location) }
        if pageTag.isOn != look.isWriting, titlesFirstLine || look.isWriting {
            // All of the page looks different, with the same words on screen.
            guard edited == nil else { return restyleInPlace() }
            look = PageLook(isWriting: titlesFirstLine && pageTag.isOn)
            vimStatus.columnRatio = look.columnRatio
            placePage()
        }
        let plain = MarkdownStyling.plain(in: storage)
        let lines = quiet.tables.find(in: edited, plain: plain)
        let title = applyTypography(in: lines)
        MarkdownStyling.apply(to: storage, lines: lines, title: title, plain: plain, tables: quiet.tables, look: look)
        refreshLinkAttributes(in: lines)
        if header == 0 { headerRoom = 0 } else if (lines?.location ?? 0) < header { collapse(header, in: storage) }
        refreshSources(always: edit == nil)
        isStyled = true
        quiet.follow()
        for part in extensions { part.styling(storage: storage, lines: lines) }
    }

    /// Nil for all lines: a code fence may have come or gone.
    private func linesToStyle(after edit: TextEdit) -> NSRange? {
        guard isStyled, let text = textStorage?.mutableString, text.length > 0, let whole = edit.whole(in: text) else { return nil }
        // Two marks side by side can be part of a fence, or what is left of one.
        // The letters beside a change are the same before and after it.
        var shift = 0
        for change in edit.changes {
            let start = change.at + shift, end = start + change.new.count
            shift += change.growth
            let before = start > 0 ? [text.character(at: start - 1)] : [], after = end < text.length ? [text.character(at: end)] : []
            let old = before + change.old + after
            guard !zip(old, old.dropFirst()).contains(where: { $0 == $1 && ($0 == 0x60 || $0 == 0x7E) }) else { return nil }
        }
        // Where the properties at the top end says where the title is.
        let titleNow = titlePlacement(in: text).belowProperties
        let growth = edit.changes.reduce(0) { $0 + ($1.at < titleBelowProperties ?? 0 ? $1.growth : 0) }
        guard titleNow == titleBelowProperties.map({ $0 == .max ? .max : $0 + growth }) else { return nil }
        // The next line too: a line that comes in above changes what it is.
        let end = min(whole.range.location + (whole.replacement as NSString).length + 1, text.length)
        // Which of two line breaks came or went nobody can tell, and it can be
        // the one of the line above, which then has another line's look.
        let start = whole.range.location, isBreak = [edit.changes[0].old, edit.changes[0].new].contains { $0.last == 0x0A }
        let from = isBreak && start > 0 && text.character(at: start - 1) == 0x0A ? start - 1 : start
        var lines = text.lineRange(for: NSRange(location: from, length: end - from))
        // An empty line under the title is set by what is above it.
        if NSLocationInRange(titleNow ?? 0, lines) {
            lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0)))
        }
        return MarkdownStyling.hasMarks("``", "~~", in: text, lines) ? nil : lines
    }

    /// Sets the title and body type and says where the title is. Display
    /// attributes only; the string, and so the file, never changes.
    private func applyTypography(in lines: NSRange?) -> NSRange? {
        guard let storage = textStorage else { return nil }
        let lines = lines ?? NSRange(location: 0, length: storage.length)
        let body: [NSAttributedString.Key: Any] = [
            .font: look.bodyFont,
            .foregroundColor: ContextTheme.ink,
            .paragraphStyle: look.bodyParagraph,
        ]
        let title: [NSAttributedString.Key: Any] = body.merging([
            .font: ContextTheme.titleFont,
            .paragraphStyle: look.titleParagraph,
        ]) { _, new in new }
        let text = storage.mutableString
        let placement = titlePlacement(in: text)
        titleBelowProperties = placement.belowProperties
        let whole = titlesFirstLine ? placement.line : nil
        let titleRange = whole.flatMap { NSIntersectionRange($0, lines).length > 0 ? $0 : nil }
        storage.beginEditing()
        if storage.length > 0 {
            storage.setAttributes(body, range: lines)
        }
        if let titleRange {
            storage.addAttributes(title, range: titleRange)
            if collapsedHeader > 0, let style = look.titleParagraph.mutableCopy() as? NSMutableParagraphStyle {
                // No room above the first line of a page: AppKit sees to that
                // only when nothing, however small, comes before it.
                style.paragraphSpacingBefore = 0
                storage.addAttribute(.paragraphStyle, value: style, range: titleRange)
            }
        }
        if let below = whole.map(NSMaxRange), NSLocationInRange(below, lines), text.character(at: below) == 0x0A {
            storage.addAttribute(.paragraphStyle, value: look.emptyLine, range: NSRange(location: below, length: 1))
        }
        if look.isWriting {
            // Between paragraphs an empty line is one more gap, and no line.
            let empty = look.emptyLine
            var at = lines.location
            while at < NSMaxRange(lines) {
                let line = text.lineRange(for: NSRange(location: at, length: 0))
                if line.length == 1, line != titleRange, text.character(at: at) == 0x0A { storage.addAttribute(.paragraphStyle, value: empty, range: line) }
                at = NSMaxRange(line)
            }
        }
        storage.endEditing()
        defaultParagraphStyle = body[.paragraphStyle] as? NSParagraphStyle
        // An empty note starts typing as a title, so the first word doesn't
        // jump in size after it lands.
        if storage.length == collapsedHeader {
            typingAttributes = titlesFirstLine ? title : body
        }
        return titleRange
    }

    /// Keep incremental edits and full styling in agreement about blank lines.
    private func titlePlacement(in text: NSString) -> (line: NSRange?, belowProperties: Int?) {
        let end = collapsedHeader > 0 ? collapsedHeader : PageParts.propertiesEnd(text)
        guard let end else { return (CanvasTypography.titleRange(in: text), nil) }
        let line = CanvasTypography.titleRange(in: text, afterProperties: end)
        return (line, line?.location ?? .max)
    }

    /// Shortens display of long URLs while keeping full text intact.
    /// Uses link attributes with a shortened tooltip so the buffer stays
    /// plain text and copy/paste preserves the real URL.
    func refreshLinkAttributes(in lines: NSRange? = nil) {
        guard stylesAsMarkdown, let storage = textStorage else { return }
        let range = lines ?? NSRange(location: 0, length: storage.length)
        storage.removeAttribute(.link, range: range)
        storage.removeAttribute(.toolTip, range: range)
        let text = storage.mutableString.substring(with: range)
        for urlRange in LinkShrink.urlRanges(in: text) {
            var ns = NSRange(urlRange, in: text)
            ns.location += range.location
            let raw = String(text[urlRange])
            guard let url = LinkShrink.openableURL(raw) else { continue }
            storage.addAttribute(.link, value: url, range: ns)
            let short = LinkShrink.shortened(raw)
            if short != raw {
                storage.addAttribute(.toolTip, value: short, range: ns)
            }
        }
        linkTextAttributes = [
            .foregroundColor: ContextTheme.color(.accent),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
    }

    private func shrinkURLsAroundSelection() {
        refreshLinkAttributes()
    }

    /// ⌘↩ opens the URL under the caret in the default browser.
    func openURLAtCaret() -> Bool {
        let caret = selectedRange().location
        guard let url = LinkShrink.link(atUTF16Offset: caret, in: string)?.url
            // On the words of a link, whose address may not be in sight.
            ?? (stylesAsMarkdown ? textStorage.flatMap { MarkdownStyling.address(at: caret, in: $0.mutableString) } : nil).flatMap(LinkShrink.openableURL)
        else { return false }
        onOpenURL?(url)
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        isUntouched = false
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        isUntouched = false
        // Now, for a drag can scroll the page.
        let point = convert(event.locationInWindow, from: nil), before = selectedRange()
        quiet.willClick(event.clickCount, at: point)
        // Option-click (or double-click) a link reveals the full URL in place:
        // selection expands to the whole URL so it can be edited/copied.
        if stylesAsMarkdown, event.modifierFlags.contains(.option) || event.clickCount >= 2 {
            let idx = characterIndexForInsertion(at: point)
            for urlRange in LinkShrink.urlRanges(in: string) {
                let ns = NSRange(urlRange, in: string)
                if NSLocationInRange(idx, ns) {
                    setSelectedRange(ns)
                    quiet.follow()
                    return
                }
            }
        }
        // Comes back when the button is up, or a drag has begun.
        isMouseSelecting = true
        super.mouseDown(with: event)
        let up = buttonUp()
        // Selected words that are being dragged somewhere stay selected, or
        // AppKit couldn't take them away from here. It says so a moment later.
        let isTakingWords = isMouseDragging || up == nil && before.length > 0 && selectedRange() == before
        if !isTakingWords { quiet.didClick(at: point, count: event.clickCount, to: up, flags: event.modifierFlags) }
        isMouseSelecting = false
    }

    /// Where the button that AppKit waited for came up.
    private func buttonUp() -> NSPoint? {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp, event.window === window else { return nil }
        return convert(event.locationInWindow, from: nil)
    }

    /// An address that isn't drawn can't be meant.
    override func clicked(onLink link: Any, at charIndex: Int) {
        guard !quiet.hides(charIndex) else { return }
        super.clicked(onLink: link, at: charIndex)
    }

    override func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        // NSTextView has no such method to call, unlike the one below.
        isMouseDragging = true
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        super.draggingSession(session, endedAt: screenPoint, operation: operation)
        isMouseDragging = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let base = super.menu(for: event) ?? NSMenu()
        let extra = contextMenuItems?() ?? []
        guard !extra.isEmpty else { return base }
        for item in extra.reversed() {
            base.insertItem(item, at: 0)
        }
        base.insertItem(.separator(), at: extra.count)
        return base
    }

    override func keyDown(with event: NSEvent) {
        isUntouched = false
        bringUpToDate()
        // ⌘↩ opens the URL under the caret.
        if event.modifierFlags.contains(.command),
           event.keyCode == 36 || event.characters == "\r" || event.characters == "\n"
        {
            if openURLAtCaret() { return }
        }
        if event.keyCode == 53 {
            // An extension's first: a panel over the page stays for the next press.
            if !hasMarkedText(), extensions.contains(where: { $0.escape() }) { return }
            if onEscape?() == true { return }
        }
        if let vim {
            if !vim.isMidCommand, !hasMarkedText(), extensions.contains(where: { $0.comesBeforeVim && $0.keyDown(event) }) { return }
            if vim.takes(event) { return }
        }
        // While an input method has marked text the keys are its own: Tab and
        // Return choose a candidate, and nothing here may take them.
        if !hasMarkedText() {
            if event.keyCode == 48, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty, onTab?() == true { return }
            if extensions.contains(where: { $0.keyDown(event) }) { return }
        }
        let before = typewriteCount
        super.keyDown(with: event)
        // A key that changed the text was followed by its commit; only a move
        // of the caret alone needs it here.
        if EditorSwitches.typewriterScroll, !hasMarkedText(), typewriteCount == before { typewrite() }
    }

    // MARK: - What the AIs would change

    /// Nil while nothing is held here, and then nothing here differs.
    /// It becomes TextKit's delegate; the marks are left out of what it draws.
    private(set) var held: EditorHeld? { didSet { quiet.attach() } }
    weak var heldPage: HeldPage?

    func showHeld(_ marks: [HeldMark], saved: [NSRange], chosen: HeldKey?) {
        if marks.isEmpty, saved.isEmpty {
            guard let held else { return }
            held.show([], saved: [], chosen: nil)
            // The last paragraphs go plain when the input method is done.
            if !hasMarkedText() {
                held.end()
                self.held = nil
            }
            checkHeader()
            return
        }
        let held = held ?? EditorHeld(self)
        self.held = held
        held.show(marks, saved: saved, chosen: chosen)
        checkHeader()
    }

    /// The last lines can be scrolled out from under what lies over the page
    /// at the bottom. Nothing moves by itself.
    func leaveRoom(below height: CGFloat) {
        guard let scroll = enclosingScrollView, scroll.contentInsets.bottom != height else { return }
        // Only while it is needed does AppKit leave the insets alone.
        scroll.automaticallyAdjustsContentInsets = height == 0
        scroll.contentInsets.bottom = height
        scroll.scrollerInsets.bottom = -height
    }

    @objc func nextHeldChange(_ sender: Any?) { heldPage?.choose(by: 1) }
    @objc func previousHeldChange(_ sender: Any?) { heldPage?.choose(by: -1) }
    @objc func keepHeldChange(_ sender: Any?) { heldPage?.keep() }
    @objc func undoHeldChange(_ sender: Any?) { heldPage?.undo() }

    private func validateHeld(_ item: any NSValidatedUserInterfaceItem) -> Bool? {
        guard let action = item.action, EditMenu.heldActions.contains(action) else { return nil }
        if let item = item as? NSMenuItem, let title = EditMenu.title(of: action, isOne: heldPage?.chosen != nil) { item.title = title }
        return heldPage?.marks.isEmpty == false
    }

    override func accessibilityChildren() -> [Any]? {
        let row = sourcesRow.map { [$0] } ?? []
        guard let elements = held?.elements, !elements.isEmpty else {
            return row.isEmpty ? super.accessibilityChildren() : (super.accessibilityChildren() ?? []).filter { !($0 is MadeFromRow) } + row
        }
        return (super.accessibilityChildren() ?? []).filter { !($0 is HeldChip) && !($0 is MadeFromRow) } + elements + row
    }

    // MARK: - Vim

    private var visibleObserver: NSKeyValueObservation?

    /// On or off as Settings has it, now and when that changes.
    func followVimSwitch() {
        setVim(on: VimSwitch.isOn)
        NotificationCenter.default.addObserver(self, selector: #selector(vimSwitched), name: VimSwitch.changed, object: nil)
    }

    @objc private func vimSwitched() { setVim(on: VimSwitch.isOn) }

    func setVim(on: Bool) {
        guard on != (vim != nil) else { return }
        endVimStep()
        if hasMarkedText() { unmarkText() }
        vim?.end()
        vim = on ? EditorVim(self, status: vimStatus) : nil
        vim?.begin()
        watchWindow()
        if collapsedHeader > 0 || headerToHide() > 0 {
            setSelectedRange(selectedRange())
            checkHeader()
        }
    }

    /// An editor that comes back is one to type in at once, so what is hidden
    /// goes to insert mode, not what appears.
    private func watchWindow() {
        visibleObserver = vim == nil ? nil : window?.observe(\.isVisible) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, !window.isVisible, !self.hasMarkedText() else { return }
                self.endVimStep()
                self.vim?.begin(keepingMarks: true)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchWindow()
        watchWindowSize()
        vim?.refresh()
    }

    override func becomeFirstResponder() -> Bool {
        defer { vim?.refresh() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { vim?.refresh() }
        return super.resignFirstResponder()
    }

    override func layout() {
        // Before the text is laid out. A new inset after it empties what was
        // laid out, and AppKit drops the request for another pass that is made
        // inside this one: the page then stayed blank until something else
        // asked.
        placePage()
        quiet.fitTables()
        super.layout()
        quiet.cameNear()
        held?.placeChips()
        if heightForPlace > 0 { heightForPlace = 0 }
        vim?.placeCursor()
        for part in extensions { part.laidOut() }
        placeSources()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        quiet.follow(superview as? NSClipView)
    }

    override func moveUp(_ sender: Any?) { quiet.moveVertically(down: false, extending: false) { super.moveUp(sender) } }
    override func moveDown(_ sender: Any?) { quiet.moveVertically(down: true, extending: false) { super.moveDown(sender) } }
    override func moveUpAndModifySelection(_ sender: Any?) { quiet.moveVertically(down: false, extending: true) { super.moveUpAndModifySelection(sender) } }
    override func moveDownAndModifySelection(_ sender: Any?) { quiet.moveVertically(down: true, extending: true) { super.moveDownAndModifySelection(sender) } }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(outsideHiddenHeader(ranges), affinity: affinity, stillSelecting: stillSelecting)
        // Vim's caret went into the front matter, or came out. AppKit may be in
        // the middle of an edit here, so the page is styled a moment later.
        if hidesMadeHeader, vim != nil, !revealWaits, headerToHide() != collapsedHeader {
            revealWaits = true
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.revealWaits = false
                    self?.checkHeader()
                }
            }
        }
        if !stillSelecting {
            quiet.follow()
            if pageTag.isWaiting, editDepth == 0, !hasMarkedText(), !isMouseBusy, let text = textStorage?.mutableString, pageTag.caretMoved(in: text, to: selectedRange().location) { restyleInPlace() }
            vim?.selectionChanged()
            let range = selectedRange()
            for part in extensions { part.selectionChanged(range) }
        }
    }

    func beginVimStep(_ before: VimMoment) {
        endVimStep()
        isVimStepOpen = true
        vimMoment = before
    }

    func endVimStep() {
        closeVimStep()
        isVimStepOpen = false
    }

    /// What comes next is another step, though Vim's goes on.
    private func closeVimStep() {
        vimMoment = nil
        if !steps.isEmpty { steps[steps.count - 1].isOpen = false }
    }

    private func continueVimStep(_ next: EditStep) {
        guard let last = steps.last, last.isOpen else {
            var step = next
            step.isOpen = true
            step.vim = vimMoment
            return record(step)
        }
        let joined = last.continued(with: next)
        undone = []
        if joined.edit.isEmpty { steps.removeLast() } else { steps[steps.count - 1] = joined }
    }

    /// Makes an edit of Vim's the way typing is made. False if the page
    /// doesn't take it.
    func make(_ edit: VimEdit, selecting selection: NSRange) -> Bool {
        guard let storage = textStorage, !touchesHiddenHeader(edit.range, byHand: true),
              shouldChangeText(in: edit.range, replacementString: edit.replacement) else {
            selectionBeforeEdit = nil
            return false
        }
        let change = TextEdit.Change(
            at: edit.range.location, old: Array(storage.mutableString.substring(with: edit.range).utf16), new: Array(edit.replacement.utf16))
        vimEdit = TextEdit(changes: change.old == change.new ? [] : [change])
        storage.replaceCharacters(in: edit.range, with: edit.replacement)
        setSelectedRange(selection)
        didChangeText()
        vimEdit = nil
        return true
    }

    /// The characters on screen.
    var shownRange: NSRange? {
        guard let visible = enclosingScrollView?.contentView.bounds else { return nil }
        let x = textContainerOrigin.x
        // For a place in the space above the first line AppKit answers with one
        // near the end of the text, so ask no higher than the first line. A
        // page that has no height yet ends above it too.
        let top = max(visible.minY, textContainerOrigin.y) + 1
        let first = characterIndexForInsertion(at: NSPoint(x: x, y: top))
        let last = characterIndexForInsertion(at: NSPoint(x: x, y: max(top, visible.maxY - 1)))
        return NSRange(location: first, length: max(0, last - first))
    }

    /// Scrolls by whole lines of the note, as Ctrl-d does.
    func scroll(lines: Int) {
        guard let storage = textStorage, let from = shownRange?.location, let scroll = enclosingScrollView else { return }
        let text = storage.mutableString
        let start = text.lineRange(for: NSRange(location: from, length: 0)).location
        var line = start
        for _ in 0..<min(abs(lines), 10_000) {
            let next = lines > 0 ? NSMaxRange(text.lineRange(for: NSRange(location: line, length: 0)))
                : line == 0 ? 0 : text.lineRange(for: NSRange(location: line - 1, length: 0)).location
            if next == line { break }
            line = next
        }
        guard let old = top(of: start), let new = top(of: line) else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += new - old
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

import ContextMath
import ContextDomain
