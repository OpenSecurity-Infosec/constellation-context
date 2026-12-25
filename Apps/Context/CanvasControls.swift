import ContextDomain
import SwiftUI

/// The zen canvas header: pad name, new note, search and More, in a
/// hover band at the top edge. Every control also lives in the menu bar
/// (see `noteMenuItems`), carries a label and a tooltip with its key,
/// and stays reachable by keyboard while it is not drawn: focus pins
/// the header open through `onKeyboardFocus`.
///
/// Hidden is drawn with clear colours, never `opacity(0)`: opacity 0
/// removes the controls from the accessibility tree, so VoiceOver could
/// not reach them. Clear stays in the tree; the caller disables hit
/// testing while hidden, so the mouse cannot click them either.
struct CanvasHeader: View {
    weak var controller: ContextWindowController?
    var pad: Pad = .scratch
    var pads: [Pad] = []
    var visible = true
    var onKeyboardFocus: (Bool) -> Void = { _ in }

    private enum Field: Hashable { case pad, newNote, search, more }
    @FocusState private var focused: Field?

    var body: some View {
        HStack(spacing: 14) {
            // Room for the traffic lights, which always show.
            Color.clear.frame(width: 64, height: 1)
            Menu {
                ForEach(Array(pads.enumerated()), id: \.element) { index, p in
                    Button(index < 9 ? "\(p.title)  ⌘\(index + 1)" : p.title) { controller?.switchPad(p) }
                }
                Divider()
                Button("New Project…") { controller?.promptNewProject() }
            } label: {
                // A long pad name truncates in the middle instead of
                // pushing the page sideways, even at minimum width.
                Text(pad.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: 220)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(visible ? Color.secondary : Color.clear)
            .help("Switch pad (⌘1–⌘9)")
            .accessibilityIdentifier("overlay.padMenu")
            .focused($focused, equals: .pad)
            Spacer(minLength: 0)
            headerIcon("plus", label: "New Note", help: "New Note (⌘N)", id: "overlay.newNote", field: .newNote) { controller?.newNote() }
            headerIcon("magnifyingglass", label: "Search", help: "Search Notes (⌘F)", id: "overlay.search", field: .search) { controller?.openSearch() }
            headerText("More", help: "Note actions", id: "overlay.more", field: .more) { controller?.showMoreMenu() }
                .overlay(alignment: .topTrailing) {
                    // Today's token limit is reached; Usage says more.
                    if UsageAttention.shared.isAtLimit {
                        Circle()
                            .fill(visible ? Color.ctxWarning : Color.clear)
                            .frame(width: 5, height: 5)
                            .offset(x: 4, y: 3)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityValue(UsageAttention.shared.isAtLimit ? "Today's token limit is reached" : "")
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

    private func headerIcon(_ symbol: String, label: String, help: String, id: String, field: Field, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .regular))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(visible ? Color.secondary : Color.clear)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .focused($focused, equals: field)
    }

    private func headerText(_ title: String, help: String, id: String, field: Field, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(visible ? Color.secondary : Color.clear)
        .help(help)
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
