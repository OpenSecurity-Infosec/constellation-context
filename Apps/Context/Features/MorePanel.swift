import SwiftUI

/// The small panel under the more tile: three switches, a line, New Note,
/// Find, and All Actions… (the full native menu). Drawn 262 wide, 18 from
/// the right edge and 60 from the top, as board 4 has it.
struct MorePanel: View {
    weak var controller: ContextWindowController?
    var switches: MoreSwitches
    var close: () -> Void
    @State private var values: [MoreSwitch: Bool] = [:]

    static let width: CGFloat = 262
    static let top: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 22) {
                ForEach(MoreSwitch.allCases, id: \.self) { item in
                    HStack {
                        Text(item.title)
                            .font(.system(size: 15))
                            .foregroundStyle(Color.ctx(.text))
                        Spacer(minLength: 0)
                        CtxToggle(label: item.title, isOn: Binding(
                            get: { values[item] ?? switches.read(item) },
                            set: { values[item] = $0; switches.write(item, $0) }
                        ))
                        .accessibilityIdentifier(item.identifier)
                    }
                    .frame(height: 24)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            Rectangle()
                .fill(Color.ctx(.faint))
                .frame(height: 1)
                .padding(.top, 20)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                row("New Note", id: "more.newNote") { controller?.newNote() }
                row("Find", id: "more.find") { controller?.toggleFinder() }
                row("All Actions…", id: "more.allActions") { controller?.showMoreMenu() }
            }
            .padding(.vertical, 6)
        }
        .frame(width: Self.width)
        .ctxPanel(popover: true)
        .onExitCommand { close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("More")
        .accessibilityIdentifier("overlay.morePanel")
    }

    private func row(_ title: String, id: String, _ action: @escaping () -> Void) -> some View {
        MorePanelRow(title: title) {
            close()
            action()
        }
        .accessibilityIdentifier(id)
    }
}

private struct MorePanelRow: View {
    var title: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(Color.ctx(.text))
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                .background(hovering ? Color.ctx(.panelRaised) : Color.clear)
                .contentShape(Rectangle())
                .ctxFocusRing(radius: 6)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
