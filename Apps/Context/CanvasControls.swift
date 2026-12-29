import ContextDomain
import SwiftUI

/// The zen canvas header: three sketched tiles at the top right (what the AI
/// reads, share, more) and, on Clipboard and projects, the pad name small
/// and centred. Scratch never shows its name. New Note and Find have no tile:
/// they stay on their keys and in the more menu (see `noteMenuItems`). The
/// header sits in a hover band at the top edge. Every control carries a label
/// and a tooltip with its key, and stays reachable by keyboard while it is
/// not drawn: focus pins the header open through `onKeyboardFocus`.
///
/// Hidden draws nothing: clear colours, and the pad name as an empty
/// label with the real name only as its accessibility label. Never
/// `opacity(0)`: that removes the controls from the accessibility tree, so
/// VoiceOver could not reach them. The caller disables hit testing while
/// hidden, so the mouse cannot click them either.
struct CanvasHeader: View {
    weak var controller: ContextWindowController?
    var pad: Pad = .scratch
    var pads: [Pad] = []
    var visible = true
    /// The AI that made this note. Shown at rest too, unless a pad's name is there.
    var maker: String?
    var aiGets: Binding<AIGets?> = .constant(nil)
    var shareAnchor = ViewBox()
    var onKeyboardFocus: (Bool) -> Void = { _ in }

    private enum Field: Hashable { case pad, aiReads, share, more, feature(String) }
    @FocusState private var focused: Field?

    /// Tiles features added, left of the eye.
    private var extraTiles: [FeatureTile] { controller?.features.headerTiles ?? [] }

    /// Width of the tiles and their gaps, so the centred name keeps clear of them.
    private var tilesWidth: CGFloat {
        let count = CGFloat(3 + extraTiles.count)
        return count * CtxMetrics.tile + (count - 1) * CtxMetrics.tileGap
    }

    /// Scratch has no name to show.
    private var showsName: Bool { visible && pad != .scratch }

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: CtxMetrics.tileGap) {
                Spacer(minLength: 0)
                ForEach(extraTiles, id: \.id) { tile in
                    CtxHeaderTile(icon: tile.icon, label: tile.label, help: tile.help, visible: visible) {
                        if let controller { tile.run(controller) }
                    }
                    .accessibilityIdentifier("overlay.feature." + tile.id)
                    .focused($focused, equals: .feature(tile.id))
                }
                CtxHeaderTile(icon: .eye, label: "What the AI Gets", help: "What the AI Gets (\(KeyHints.shared.text(.whatTheAIGets)))", visible: visible, lit: aiGets.wrappedValue != nil) { controller?.showAIGets() }
                    .accessibilityIdentifier("overlay.aiReads")
                    .focused($focused, equals: .aiReads)
                    .popover(isPresented: Binding(get: { aiGets.wrappedValue != nil }, set: { if !$0 { aiGets.wrappedValue = nil } }), arrowEdge: .bottom) {
                        if let gets = aiGets.wrappedValue { AIGetsView(gets: gets) }
                    }
                CtxHeaderTile(icon: .share, label: "Share", help: "Share…", visible: visible) { controller?.shareNote() }
                    .accessibilityIdentifier("overlay.share")
                    .focused($focused, equals: .share)
                    .background(ViewAnchor(box: shareAnchor))
                CtxHeaderTile(icon: .more, label: "More", help: "Note actions", visible: visible, lit: controller?.chrome.morePanel ?? false) { controller?.toggleMorePanel() }
                    .accessibilityIdentifier("overlay.more")
                    .focused($focused, equals: .more)
                    .overlay(alignment: .topTrailing) {
                        // Today's token limit is reached; Usage says more.
                        if UsageAttention.shared.isAtLimit {
                            Circle()
                                .fill(visible ? Color.ctxWarning : Color.clear)
                                .frame(width: 6, height: 6)
                                .offset(x: -4, y: 4)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityValue(UsageAttention.shared.isAtLimit ? "Today's token limit is reached" : "")
            }
            .padding(.top, HeaderMetrics.tileTop)
            .padding(.trailing, HeaderMetrics.tileTrailing)
            padMenu
                // Equal room on both sides keeps the name centred in the
                // window and clear of the lights and the tiles.
                .padding(.horizontal, tilesWidth + HeaderMetrics.tileTrailing + 12)
                .padding(.top, HeaderMetrics.titleTop)
            if let maker, !showsName {
                Text("\(maker) made this note")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.ctx(.tertiary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minHeight: 20)
                    .padding(.horizontal, tilesWidth + HeaderMetrics.tileTrailing + 12)
                    .padding(.top, HeaderMetrics.titleTop)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("overlay.maker")
            }
        }
        .onChange(of: focused) { _, value in onKeyboardFocus(value != nil) }
        .frame(height: ZenMetrics.headerHeight)
        .background {
            // Empty header space drags the window, like a title bar.
            (visible ? Color.ctxEditorBackground : Color.clear)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
        }
    }

    /// The pad switch. Its list stays on Scratch too (through ⋯ › Pads,
    /// and ⌘1–⌘9); only the name is left out.
    private var padMenu: some View {
        Button { controller?.showPadMenu() } label: {
            // A long pad name truncates in the middle instead of pushing
            // the page sideways, even at minimum width. An empty label
            // draws nothing.
            Text(showsName ? pad.title : "")
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minHeight: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 360)
        .foregroundStyle(showsName ? Color.ctx(.tertiary) : Color.clear)
        .help(showsName ? "Switch pad (⌘1–⌘9)" : "")
        .accessibilityLabel(pad.title)
        .accessibilityIdentifier("overlay.padMenu")
        .focused($focused, equals: .pad)
    }
}

/// Where the header's parts sit, from the top and right of the window.
enum HeaderMetrics {
    static let tileTop: CGFloat = 18
    static let tileTrailing: CGFloat = 18
    static let titleTop: CGFloat = 12
}

/// Where this note sits in the pad. Shown after a note switch and when
/// the pointer is near the bottom edge; hidden for a single note.
struct CanvasFooter: View {
    var footerVisible = false
    var positionFlash = false
    var liveCount: Int
    var noteIndex: Int = 0

    @ViewBuilder
    var body: some View {
        if liveCount > 1 {
            Group {
                if liveCount <= 12 {
                    HStack(spacing: 6) {
                        ForEach(0..<liveCount, id: \.self) { i in
                            Circle()
                                .fill(
                                    footerVisible || positionFlash
                                        ? (i == noteIndex ? Color.ctx(.text).opacity(0.8) : Color.ctx(.tertiary).opacity(0.5))
                                        : Color.clear
                                )
                                .frame(width: 5, height: 5)
                        }
                    }
                } else {
                    Text("\(noteIndex + 1) / \(liveCount)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(footerVisible || positionFlash ? Color.secondary : Color.clear)
                }
            }
            .frame(height: 12)
            .allowsHitTesting(false)
            .accessibilityLabel("Note \(noteIndex + 1) of \(liveCount)")
            .accessibilityIdentifier("overlay.position")
        }
    }
}
