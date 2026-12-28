import AppKit
import ContextDomain
import SwiftUI

/// Small pieces the settings pages share, all in the theme's tokens.
extension Text {
    /// A line of the page: a size and a token, nothing else.
    func ctxLine(_ size: CGFloat, _ token: ThemeToken = .text, weight: Font.Weight = .regular) -> some View {
        font(.system(size: size, weight: weight)).foregroundStyle(Color.ctx(token))
    }
}

extension View {
    /// Marks the row a find result went to, for a moment, and brings it into
    /// view when it is the row's own (first) id.
    func settingHighlight(_ model: SettingsPanelModel, _ ids: String...) -> some View {
        let on = model.highlightedID.map(ids.contains) ?? false
        return padding(.horizontal, on ? 8 : 0)
            .padding(.vertical, on ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.ctx(.accent).opacity(on ? 0.18 : 0))
            )
            .modifier(SettingScrollTarget(id: ids.first ?? "", found: on && model.highlightedID == ids.first))
    }
}

private struct SettingsScrollKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

extension EnvironmentValues {
    /// Brings a row of the column it stands in into view.
    fileprivate var settingsScroll: (@MainActor @Sendable (String) -> Void)? {
        get { self[SettingsScrollKey.self] }
        set { self[SettingsScrollKey.self] = newValue }
    }
}

private struct SettingScrollTarget: ViewModifier {
    var id: String
    var found: Bool
    @Environment(\.settingsScroll) private var scroll

    func body(content: Content) -> some View {
        content.id(id).onChange(of: found, initial: true) { _, found in
            guard found, let scroll else { return }
            // A page that has only just appeared is laid out after this.
            Task { @MainActor in scroll(id) }
        }
    }
}

/// A bold small heading over a block on the right column.
struct SettingsBlockLabel: View {
    var text: String
    var body: some View {
        Text(text).ctxLine(14, weight: .semibold)
            .frame(height: 21, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The right column's title and the line under it.
struct SettingsAsideTitle: View {
    var title: String
    var line: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 24, design: .serif))
                .foregroundStyle(Color.ctx(.text))
                .frame(height: 34, alignment: .leading)
                .offset(y: -2)
                .accessibilityAddTraits(.isHeader)
            if let line {
                Text(line).ctxLine(15, .secondary)
                    .frame(height: 23, alignment: .leading)
                    .padding(.top, 4)
            }
        }
    }
}

/// A small tag or key on a raised chip: 28 high, a line round it.
struct SettingsChipLabel: View {
    var text: String
    var minWidth: CGFloat = 0
    var emphasized = false
    var body: some View {
        Text(text).ctxLine(14)
            .padding(.horizontal, 10)
            .frame(minWidth: minWidth, minHeight: 28, maxHeight: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ctx(.panel)))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.ctx(emphasized ? .accent : .faint), lineWidth: 1)
            )
    }
}

/// The page under the tab row: two columns, each scrolling on its own so a
/// small window still reaches everything. A foot stands at the bottom of its
/// column, and after the rows when they need the room, never on top of them.
struct SettingsColumns<Left: View, Right: View, LeftFoot: View, RightFoot: View>: View {
    /// Room the left column takes from the line: General's rows end 46 in
    /// from it, the lists on the other pages 30.
    var leftExtra: CGFloat = 0
    @ViewBuilder var left: () -> Left
    @ViewBuilder var right: () -> Right
    @ViewBuilder var leftFoot: () -> LeftFoot
    @ViewBuilder var rightFoot: () -> RightFoot

    /// Room kept at the left inside the scroll, so a row's chosen fill can
    /// reach 14 points past the text without being cut off.
    private static var gutter: CGFloat { 14 }

    var body: some View {
        CtxTwoColumnPage(rightInset: 39) {
            column(left(), foot: leftFoot(), extra: leftExtra)
        } right: {
            column(right(), foot: rightFoot(), extra: 0)
        }
    }

    private func column<Body: View, Foot: View>(_ body: Body, foot: Foot, extra: CGFloat) -> some View {
        GeometryReader { room in
            ScrollViewReader { scroller in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        body
                        Spacer(minLength: 20)
                        foot
                    }
                    .padding(.leading, Self.gutter)
                    .padding(.trailing, Self.gutter + 2)
                    .padding(.top, 16)
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, minHeight: room.size.height, alignment: .topLeading)
                }
                .scrollIndicators(.automatic)
                .padding(.leading, -Self.gutter)
                .padding(.trailing, -(extra + Self.gutter + 2))
                .environment(\.settingsScroll) { scroller.scrollTo($0, anchor: .center) }
            }
        }
    }
}

extension SettingsColumns where LeftFoot == EmptyView, RightFoot == EmptyView {
    init(leftExtra: CGFloat = 0, @ViewBuilder left: @escaping () -> Left, @ViewBuilder right: @escaping () -> Right) {
        self.init(leftExtra: leftExtra, left: left, right: right, leftFoot: { EmptyView() }, rightFoot: { EmptyView() })
    }
}

extension SettingsColumns where LeftFoot == EmptyView {
    init(
        leftExtra: CGFloat = 0, @ViewBuilder left: @escaping () -> Left, @ViewBuilder right: @escaping () -> Right,
        @ViewBuilder rightFoot: @escaping () -> RightFoot
    ) {
        self.init(leftExtra: leftExtra, left: left, right: right, leftFoot: { EmptyView() }, rightFoot: rightFoot)
    }
}

/// A quiet outline button at a width the page asks for (the label sits
/// inside the button's own padding, so the button is exactly `width`).
struct SettingsButton: View {
    var title: String
    var width: CGFloat
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).frame(minWidth: width - 32)
        }
        .buttonStyle(.ctxOutline)
    }
}

/// Choices side by side with a gap, each on its own plate, one lit.
struct SettingsChoices<Option: Hashable>: View {
    var options: [Option]
    var current: Option
    /// The widest one plate may be.
    var width: CGFloat
    var title: (Option) -> String
    var identifier: (Option) -> String
    var pick: (Option) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.self) { option in
                let picked = option == current
                Button { pick(option) } label: {
                    Text(title(option))
                        .ctxLine(14, picked ? .text : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: width, minHeight: 32, maxHeight: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.ctx(picked ? .panelRaised : .panel))
                        )
                        .contentShape(Rectangle())
                        .ctxFocusRing(radius: 7)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(identifier(option))
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(picked ? [.isSelected] : [])
            }
        }
    }
}

/// A line to drag, 330 wide when there is room, the knob where the value is
/// and the value in words at the right. One drag is one undo step. Arrow keys
/// move it by one step; VoiceOver adjusts it.
struct SettingsSlider: View {
    @Bindable var model: SettingsPanelModel
    /// The setting it changes.
    let id: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    var width: CGFloat = 330
    let text: (Double) -> String
    @State private var dragging = false
    @State private var trackWidth: CGFloat = 330
    @FocusState private var focused: Bool

    var body: some View {
        let fraction = max(0, min(1, CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))))
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Capsule().fill(Color.ctx(.faint)).frame(height: 4)
                Capsule().fill(Color.ctx(.accent)).frame(width: fraction * trackWidth, height: 4)
                Circle().fill(Color.ctx(.text)).frame(width: 16, height: 16)
                    .offset(x: fraction * trackWidth - 8)
            }
            .frame(maxWidth: width, minHeight: 16, maxHeight: 16)
            .background(GeometryReader { proxy in
                Color.clear.onAppear { trackWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in trackWidth = width }
            })
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging {
                            dragging = true
                            model.beginSlider(id)
                        }
                        model.updateSlider(id, value(at: drag.location.x))
                    }
                    .onEnded { _ in
                        dragging = false
                        model.endSlider(id)
                    }
            )
            Spacer(minLength: 8)
            Text(text(value)).ctxLine(15).lineLimit(1)
                .frame(width: 100, alignment: .trailing)
        }
        .frame(minHeight: 22, maxHeight: 22, alignment: .leading)
        // Like the buttons, reached by Tab only with Full Keyboard Access.
        .focusable(NSApp?.isFullKeyboardAccessEnabled ?? false)
        .focused($focused)
        .ctxFocusRing(radius: 4)
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(text(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(1)
            case .decrement: move(-1)
            @unknown default: break
            }
        }
    }

    private func value(at x: CGFloat) -> Double {
        let raw = range.lowerBound + Double(max(0, min(1, x / max(trackWidth, 1)))) * (range.upperBound - range.lowerBound)
        return clamped((raw / step).rounded() * step)
    }

    private func clamped(_ value: Double) -> Double { min(max(value, range.lowerBound), range.upperBound) }

    private func move(_ direction: Double) { model.setNumber(id, clamped(value + direction * step)) }
}
