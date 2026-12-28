import ContextDomain
import SwiftUI

/// The sizes of the look, read off the design. Colors are never written
/// here: they come from `Color.ctx(_:)`.
enum CtxMetrics {
    static let tile: CGFloat = 34
    static let rowHeight: CGFloat = 38
    static let tileRadius: CGFloat = 8
    static let tileGap: CGFloat = 6
    static let tileIcon: CGFloat = 18
    static let button = CGSize(width: 0, height: 34)
    static let buttonRadius: CGFloat = 8
    static let panelRadius: CGFloat = 12
    static let popoverRadius: CGFloat = 14
    static let pillHeight: CGFloat = 52
    static let toggle = CGSize(width: 38, height: 22)
    static let mark: CGFloat = 16
    static let page: CGFloat = 640
}

// MARK: Focus and motion

extension View {
    /// The keyboard-focus ring: two points of accent, outside the shape.
    func ctxFocusRing(radius: CGFloat) -> some View { modifier(CtxFocusRing(radius: radius)) }

    /// Animates unless the person asked for less motion.
    func ctxAnimation<V: Equatable>(_ value: V) -> some View { modifier(CtxMotion(value: value)) }
}

private struct CtxFocusRing: ViewModifier {
    var radius: CGFloat
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                RoundedRectangle(cornerRadius: radius + 2, style: .continuous)
                    .strokeBorder(Color.ctx(.accent), lineWidth: 2)
                    .padding(-2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct CtxMotion<V: Equatable>: ViewModifier {
    var value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: value)
    }
}

// MARK: Header tile

/// The three sketched header icons, drawn as on the design: a 16 by 16 grid,
/// round caps, scaled to 18.
enum CtxIcon: Sendable {
    case eye, share, more

    fileprivate func path() -> Path {
        var p = Path()
        switch self {
        case .eye:
            p.move(to: CGPoint(x: 1.5, y: 8))
            p.addCurve(to: CGPoint(x: 14.5, y: 8), control1: CGPoint(x: 4.5, y: 3), control2: CGPoint(x: 11.5, y: 3))
            p.addCurve(to: CGPoint(x: 1.5, y: 8), control1: CGPoint(x: 11.5, y: 13), control2: CGPoint(x: 4.5, y: 13))
            p.addEllipse(in: CGRect(x: 6, y: 6, width: 4, height: 4))
        case .share:
            p.move(to: CGPoint(x: 8, y: 10)); p.addLine(to: CGPoint(x: 8, y: 2))
            p.move(to: CGPoint(x: 5, y: 4.5)); p.addLine(to: CGPoint(x: 8, y: 1.5)); p.addLine(to: CGPoint(x: 11, y: 4.5))
            p.move(to: CGPoint(x: 4, y: 8)); p.addLine(to: CGPoint(x: 3, y: 8)); p.addLine(to: CGPoint(x: 3, y: 14))
            p.addLine(to: CGPoint(x: 13, y: 14)); p.addLine(to: CGPoint(x: 13, y: 8)); p.addLine(to: CGPoint(x: 12, y: 8))
        case .more:
            for x in [3.5, 8, 12.5] { p.addEllipse(in: CGRect(x: x - 1.1, y: 8 - 1.1, width: 2.2, height: 2.2)) }
        }
        return p
    }

    fileprivate var isFilled: Bool { self == .more }
}

struct CtxIconShape: View {
    var icon: CtxIcon
    var color: Color

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 16
            let path = icon.path().applying(CGAffineTransform(scaleX: scale, y: scale))
            if icon.isFilled {
                context.fill(path, with: .color(color))
            } else {
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4 * scale, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: CtxMetrics.tileIcon, height: CtxMetrics.tileIcon)
        .accessibilityHidden(true)
    }
}

/// A square header button: panel fill, a sketched icon, 34 points. Lit (accent
/// fill, dark icon) while what it opens is open. When `visible` is false it
/// draws nothing at all but stays in the accessibility tree and keeps its
/// label, so VoiceOver and Full Keyboard Access still reach it.
struct CtxHeaderTile: View {
    var icon: CtxIcon
    var label: String
    var help = ""
    var visible = true
    var lit = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous)
                    .fill(fill)
                CtxIconShape(icon: icon, color: visible ? Color.ctx(lit ? .deep : .text) : .clear)
            }
            .frame(width: CtxMetrics.tile, height: CtxMetrics.tile)
            .contentShape(RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous))
            .ctxFocusRing(radius: CtxMetrics.tileRadius)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .ctxAnimation(hovering)
        .help(visible ? help : "")
        .accessibilityLabel(label)
    }

    private var fill: Color {
        guard visible else { return .clear }
        if lit { return .ctx(.accent) }
        return .ctx(hovering ? .panelRaised : .panel)
    }
}

// MARK: Buttons

/// The main action: a light fill and dark text, 34 high.
struct CtxPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CtxButtonBody(configuration: configuration, primary: true)
    }
}

/// The quiet action: a transparent fill and a 1 point line.
struct CtxOutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CtxButtonBody(configuration: configuration, primary: false)
    }
}

private struct CtxButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(.system(size: 14))
            .padding(.horizontal, 16)
            .frame(minWidth: 72, minHeight: CtxMetrics.button.height, maxHeight: CtxMetrics.button.height)
            .foregroundStyle(primary ? Color.ctx(.deep) : Color.ctx(.text))
            .background(
                RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
                    .fill(primary ? Color.ctx(.text) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous)
                    .strokeBorder(primary ? Color.ctx(.text) : Color.ctx(.faint), lineWidth: 1)
            )
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(RoundedRectangle(cornerRadius: CtxMetrics.buttonRadius, style: .continuous))
            .ctxFocusRing(radius: CtxMetrics.buttonRadius)
    }
}

extension ButtonStyle where Self == CtxPrimaryButtonStyle {
    static var ctxPrimary: CtxPrimaryButtonStyle { CtxPrimaryButtonStyle() }
}

extension ButtonStyle where Self == CtxOutlineButtonStyle {
    static var ctxOutline: CtxOutlineButtonStyle { CtxOutlineButtonStyle() }
}

// MARK: Chip

/// A small label naming who or what: a tinted fill and dark, semibold text.
struct CtxChip: View {
    var text: String
    var tint: ThemeToken = .warn

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.ctx(.deep))
            .padding(.horizontal, 8)
            .frame(height: 21)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.ctx(tint)))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }
}

// MARK: Segmented control

/// Choices side by side, one lit. `.pill` is the small control on a panel
/// (Table, Board); `.tabs` is the row of settings tabs.
enum CtxSegmentStyle { case pill, tabs }

struct CtxSegmented<Option: Hashable>: View {
    var options: [Option]
    var title: (Option) -> String
    @Binding var selection: Option
    var style: CtxSegmentStyle = .pill
    var label = ""
    /// For one that stands on a page and grows with its text.
    var scale: CGFloat = 1
    /// Of each segment.
    var minWidth: CGFloat = 0

    var body: some View {
        HStack(spacing: (style == .pill ? 3 : 4) * scale) {
            ForEach(options, id: \.self) { option in
                CtxSegment(title: title(option), chosen: option == selection, style: style, scale: scale, minWidth: minWidth) { selection = option }
            }
        }
        .padding(style == .pill ? 3 * scale : 0)
        .background(
            RoundedRectangle(cornerRadius: CtxMetrics.tileRadius, style: .continuous)
                .fill(style == .pill ? Color.ctx(.panel) : Color.clear)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

private struct CtxSegment: View {
    var title: String
    var chosen: Bool
    var style: CtxSegmentStyle
    var scale: CGFloat
    var minWidth: CGFloat
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: (style == .pill ? 13 : 14) * scale))
                .foregroundStyle(Color.ctx(chosen ? .text : .secondary))
                .padding(.horizontal, (style == .pill ? 14 : 12) * scale)
                .frame(minWidth: minWidth * scale)
                .frame(height: (style == .pill ? 26 : 28) * scale)
                .background(
                    RoundedRectangle(cornerRadius: style == .pill ? 6 : 7, style: .continuous)
                        .fill(chosen ? Color.ctx(style == .pill ? .panelRaised : .selected) : Color.clear)
                )
                .contentShape(Rectangle())
                .ctxFocusRing(radius: 6)
        }
        .buttonStyle(.plain)
        .ctxAnimation(chosen)
        .accessibilityLabel(title)
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }
}

// MARK: Toggle, checkbox, radio

/// An on-off switch: 38 by 22, accent when on.
struct CtxToggle: View {
    var label: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(Color.ctx(isOn ? .accent : .faint))
                Circle()
                    .fill(Color.ctx(isOn ? .deep : .text))
                    .frame(width: 18, height: 18)
                    .padding(2)
            }
            .frame(width: CtxMetrics.toggle.width, height: CtxMetrics.toggle.height)
            .contentShape(Capsule())
            .ctxFocusRing(radius: 11)
        }
        .buttonStyle(.plain)
        .ctxAnimation(isOn)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

/// A row with a choice mark at the left, a title and an optional line under it.
struct CtxMarkRow: View {
    enum Kind { case radio, checkbox }

    var kind: Kind
    var title: String
    var detail: String?
    var chosen: Bool
    /// How far below the top of the text its mark starts.
    var markTop: CGFloat = 4
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                mark.padding(.top, markTop)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.ctx(chosen ? .text : .secondary))
                    if let detail {
                        Text(detail).font(.system(size: 13)).foregroundStyle(Color.ctx(.secondary))
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .ctxFocusRing(radius: 4)
        }
        .buttonStyle(.plain)
        .ctxAnimation(chosen)
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }

    @ViewBuilder private var mark: some View {
        let size = CtxMetrics.mark
        switch kind {
        case .radio:
            ZStack {
                Circle().strokeBorder(Color.ctx(chosen ? .accent : .tertiary), lineWidth: 1)
                if chosen { Circle().fill(Color.ctx(.accent)).frame(width: 8, height: 8) }
            }
            .frame(width: size, height: size)
        case .checkbox:
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(chosen ? Color.ctx(.accent) : Color.clear)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.ctx(chosen ? .accent : .tertiary), lineWidth: 1)
                if chosen {
                    Path { p in
                        p.move(to: CGPoint(x: 4, y: 8.5)); p.addLine(to: CGPoint(x: 7, y: 11.5)); p.addLine(to: CGPoint(x: 12, y: 5))
                    }
                    .stroke(Color.ctx(.deep), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: Surfaces

/// A raised surface: panel fill, a 1 point line, a radius and a shadow.
/// `popover` is the larger, more raised kind used for sheets and menus.
struct CtxPanelSurface: ViewModifier {
    var radius: CGFloat = CtxMetrics.panelRadius
    var popover = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.ctx(.panel))
                    .shadow(color: .black.opacity(popover ? 0.5 : 0.45), radius: popover ? 30 : 20, y: popover ? 24 : 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.ctx(.faint), lineWidth: 1)
            )
    }
}

extension View {
    func ctxPanel(radius: CGFloat = CtxMetrics.panelRadius, popover: Bool = false) -> some View {
        modifier(CtxPanelSurface(radius: radius, popover: popover))
    }

    /// The window's 1 point line and rounded corner, drawn over the page.
    func ctxWindowBorder(radius: CGFloat = 12) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.ctx(.line), lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The floating bar at the foot of a page: a pill, 52 high, holding buttons.
struct CtxPillBar<Content: View>: View {
    var width: CGFloat?
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 8) { content() }
            .padding(.horizontal, 16)
            .frame(width: width, height: CtxMetrics.pillHeight)
            .ctxPanel(radius: CtxMetrics.pillHeight / 2)
            .accessibilityElement(children: .contain)
    }
}

// MARK: Text

/// A small heading over a group of rows.
struct CtxSectionLabel: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.ctx(.secondary))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A page title in the serif, regular weight.
struct CtxPageTitle: View {
    var text: String
    var size: CGFloat = 30
    var body: some View {
        Text(text)
            .font(.system(size: size, design: .serif))
            .foregroundStyle(Color.ctx(.text))
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Two columns

/// Two columns divided by a 1 point line, the left a little wider than half
/// (the line sits 640 in from the left of a 1180 wide window).
struct CtxTwoColumnPage<Left: View, Right: View>: View {
    var leftInset: CGFloat = 64
    var rightInset: CGFloat = 40
    /// Where the line starts, for a page that runs up behind the window's title.
    var lineTop: CGFloat = 0
    @ViewBuilder var left: () -> Left
    @ViewBuilder var right: () -> Right

    var body: some View {
        GeometryReader { proxy in
            let split = (proxy.size.width * 640 / 1180).rounded()
            HStack(alignment: .top, spacing: 0) {
                left()
                    .padding(.leading, leftInset)
                    .padding(.trailing, 46)
                    .frame(width: split, alignment: .topLeading)
                Rectangle()
                    .fill(Color.ctx(.line))
                    .frame(width: 1)
                    .padding(.top, lineTop)
                    .accessibilityHidden(true)
                right()
                    .padding(.leading, rightInset)
                    .padding(.trailing, 40)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}
