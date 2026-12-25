import ContextDomain
import SwiftUI

/// The zen canvas header: five small tiles at the right (new note, find,
/// what the AI gets, share, more) and, on Clipboard and projects, the pad
/// name centred. Scratch shows no name. It sits in a hover band at the top
/// edge. Every control also lives in the menu bar (see `noteMenuItems`),
/// carries a label and a tooltip with its key, and stays reachable by
/// keyboard while it is not drawn: focus pins the header open through
/// `onKeyboardFocus`.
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
    var aiGets: Binding<AIGets?> = .constant(nil)
    var shareAnchor = ViewBox()
    var onKeyboardFocus: (Bool) -> Void = { _ in }

    private enum Field: Hashable { case pad, newNote, search, aiReads, share, more }
    @FocusState private var focused: Field?

    /// Width of the five tiles and their gaps, so the centred name keeps clear of them.
    private static let tilesWidth = 5 * HeaderTileLook.size.width + 4 * HeaderTileLook.spacing

    /// Scratch has no name to show.
    private var showsName: Bool { visible && pad != .scratch }

    var body: some View {
        ZStack {
            HStack(spacing: HeaderTileLook.spacing) {
                Spacer(minLength: 0)
                headerIcon("plus", label: "New Note", help: "New Note (⌘N)", id: "overlay.newNote", field: .newNote) { controller?.newNote() }
                headerIcon("magnifyingglass", label: "Find", help: "Find (⌘K)", id: "overlay.search", field: .search) { controller?.toggleFinder() }
                headerIcon("eye", label: "What the AI Gets", help: "What the AI Gets (⇧⌘A)", id: "overlay.aiReads", field: .aiReads) { controller?.showAIGets() }
                    .popover(isPresented: Binding(get: { aiGets.wrappedValue != nil }, set: { if !$0 { aiGets.wrappedValue = nil } }), arrowEdge: .bottom) {
                        if let gets = aiGets.wrappedValue { AIGetsView(gets: gets) }
                    }
                headerIcon("square.and.arrow.up", label: "Share", help: "Share…", id: "overlay.share", field: .share) { controller?.shareNote() }
                    .background(ViewAnchor(box: shareAnchor))
                headerIcon("ellipsis", label: "More", help: "Note actions", id: "overlay.more", field: .more) { controller?.showMoreMenu() }
                    .overlay(alignment: .topTrailing) {
                        // Today's token limit is reached; Usage says more.
                        if UsageAttention.shared.isAtLimit {
                            Circle()
                                .fill(visible ? Color.ctxWarning : Color.clear)
                                .frame(width: 5, height: 5)
                                .offset(x: 1, y: -1)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityValue(UsageAttention.shared.isAtLimit ? "Today's token limit is reached" : "")
            }
            padMenu
                // Equal room on both sides keeps the name centred in the
                // window and clear of the lights and the tiles.
                .padding(.horizontal, Self.tilesWidth + 12)
        }
        .onChange(of: focused) { _, value in onKeyboardFocus(value != nil) }
        .padding(.horizontal, 12)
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
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minHeight: HeaderTileLook.size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 220)
        .foregroundStyle(showsName ? Color.secondary : Color.clear)
        .help(showsName ? "Switch pad (⌘1–⌘9)" : "")
        .accessibilityLabel(pad.title)
        .accessibilityIdentifier("overlay.padMenu")
        .focused($focused, equals: .pad)
    }

    private func headerIcon(_ symbol: String, label: String, help: String, id: String, field: Field, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .regular))
                .headerTile(visible: visible)
        }
        .buttonStyle(.plain)
        .foregroundStyle(visible ? Color.secondary : Color.clear)
        .help(visible ? help : "")
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .focused($focused, equals: field)
    }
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
                                        ? (i == noteIndex ? Color.primary.opacity(0.8) : Color.secondary.opacity(0.4))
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
