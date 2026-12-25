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
    /// Marks the row a find result went to, for a moment.
    func settingHighlight(_ model: SettingsPanelModel, _ ids: String...) -> some View {
        let on = model.highlightedID.map(ids.contains) ?? false
        return padding(.horizontal, on ? 8 : 0)
            .padding(.vertical, on ? 6 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.ctx(.accent).opacity(on ? 0.18 : 0))
            )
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
/// small window still reaches everything. `pinned` is drawn at the foot of
/// the column, where the buttons sit.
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
            column(left, foot: leftFoot, extra: leftExtra)
        } right: {
            column(right, foot: rightFoot, extra: 0)
        }
    }

    private func column<Body: View, Foot: View>(_ body: () -> Body, foot: () -> Foot, extra: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            ScrollView(.vertical) {
                body()
                    .padding(.leading, Self.gutter)
                    .padding(.trailing, Self.gutter + 2)
                    .padding(.top, 16)
                    .padding(.bottom, 80)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollIndicators(.automatic)
            .padding(.leading, -Self.gutter)
            .padding(.trailing, -(extra + Self.gutter + 2))
            foot()
                .padding(.bottom, 26)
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
