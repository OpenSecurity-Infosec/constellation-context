import ContextDomain
import SwiftUI

/// The zen canvas header: pad name and More, in a hover band at the top
/// edge. Moved out of `ContextEditorView.swift` unchanged so the text
/// view part of that file stays free for the Vim card.
struct CanvasHeader: View {
    weak var controller: ContextWindowController?
    var pad: Pad = .scratch
    var pads: [Pad] = []

    var body: some View {
        HStack(spacing: 14) {
            // Room for the traffic lights, which always show.
            Color.clear.frame(width: 64, height: 1)
            Menu(pad.title) {
                ForEach(Array(pads.enumerated()), id: \.element) { index, p in
                    Button(index < 9 ? "\(p.title)  ⌘\(index + 1)" : p.title) { controller?.switchPad(p) }
                }
                Divider()
                Button("New Project…") { controller?.promptNewProject() }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("overlay.padMenu")
            Spacer(minLength: 0)
            headerText("More", help: "Note actions", id: "overlay.more") { controller?.showMoreMenu() }
        }
        .padding(.horizontal, 12)
        .frame(height: ZenMetrics.headerHeight)
        .background {
            // Empty header space drags the window, like a title bar.
            Color.ctxEditorBackground
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
        }
    }

    private func headerText(_ title: String, help: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityIdentifier(id)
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
                                .fill(i == noteIndex ? Color.primary : Color.secondary.opacity(0.4))
                                .frame(width: 5, height: 5)
                        }
                    }
                } else {
                    Text("\(noteIndex + 1) / \(liveCount)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 12)
            .opacity(footerVisible || positionFlash ? 0.8 : 0)
            .allowsHitTesting(false)
            .accessibilityIdentifier("overlay.position")
        }
    }
}
