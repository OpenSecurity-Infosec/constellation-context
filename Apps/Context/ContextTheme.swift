import AppKit
import ContextDomain
import Observation
import SwiftUI

/// Which theme is on, observable, so a SwiftUI view that reads a token
/// redraws the moment the theme changes. The saved choice lives in settings
/// (`general.theme`); `ContextTheme.themeChanged()` copies it here.
@Observable
final class ThemeStore: @unchecked Sendable {
    nonisolated(unsafe) static let shared = ThemeStore()
    var theme: ColorTheme = ContextSettings.shared.colorTheme
}

/// The one source of color. Every color of the look is a `ThemeToken`; this
/// turns a token into an `NSColor`, and `Color.ctx(_:)` into a SwiftUI color.
/// Themes that follow the system answer for light and dark; navy is dark only.
enum ContextTheme {
    // MARK: Tokens

    /// One dynamic color for every theme and token, made once so the same
    /// token is always the same object.
    private nonisolated(unsafe) static let table: [ColorTheme: [ThemeToken: NSColor]] = {
        var all: [ColorTheme: [ThemeToken: NSColor]] = [:]
        for theme in ColorTheme.allCases {
            var row: [ThemeToken: NSColor] = [:]
            for token in ThemeToken.allCases {
                row[token] = NSColor(name: "Context.\(theme.rawValue).\(token.rawValue)") { appearance in
                    let dark = theme == .navy || appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
                    return ContextTheme.hex(theme.hex(token, dark: dark))
                }
            }
            all[theme] = row
        }
        return all
    }()

    /// The theme in use. Reading it inside a SwiftUI body tracks the change.
    static var current: ColorTheme { ThemeStore.shared.theme }

    /// The color of a token in the theme in use.
    static func color(_ token: ThemeToken) -> NSColor { color(token, in: current) }

    static func color(_ token: ThemeToken, in theme: ColorTheme) -> NSColor {
        table[theme]?[token] ?? hex(theme.hex(token, dark: true))
    }

    /// The color a token has in one fixed appearance. For pictures and tests.
    static func resolved(_ token: ThemeToken, in theme: ColorTheme, dark: Bool) -> NSColor {
        hex(theme.hex(token, dark: dark))
    }

    static func hex(_ s: String) -> NSColor {
        var h = s.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if h.count == 3 {
            h = h.map { "\($0)\($0)" }.joined()
        }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return .clear }
        return NSColor(
            srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
            green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255,
            alpha: 1
        )
    }

    // MARK: Applying a theme

    /// The appearance every window and menu uses: dark for navy, which stays
    /// navy when the Mac is in light mode, and the system's for the rest.
    static func appearance(for theme: ColorTheme) -> NSAppearance? {
        theme.followsSystem ? nil : NSAppearance(named: .darkAqua)
    }

    /// Takes the saved theme into use everywhere, at once: the app's
    /// appearance (so controls, menus and popovers follow), every window's
    /// own color, and a redraw of what is open. No restart.
    @MainActor
    static func themeChanged() {
        let theme = ContextSettings.shared.colorTheme
        if ThemeStore.shared.theme != theme { ThemeStore.shared.theme = theme }
        NSApp?.appearance = appearance(for: theme)
        // Titled windows only: menus, popovers and tooltips keep their own.
        for window in NSApp?.windows ?? [] where window.styleMask.contains(.titled) { applyLook(to: window) }
    }

    /// The window's own color and the transparent title bar, so the page
    /// reaches the top edge.
    @MainActor
    static func applyLook(to window: NSWindow?) {
        guard let window else { return }
        window.isOpaque = true
        if window.styleMask.contains(.fullSizeContentView) { window.titlebarAppearsTransparent = true }
        TrafficLights.attach(to: window)
        window.backgroundColor = editorBackground
        window.contentView?.needsDisplay = true
        window.invalidateShadow()
    }

    // MARK: Names used before the tokens

    static var editorBackground: NSColor { color(.window) }
    static var panelBackground: NSColor { color(.panel) }
    static var accent: NSColor { color(.accent) }
    /// The text color.
    static var ink: NSColor { color(.text) }

    // MARK: Type

    static var bodyFont: NSFont { .systemFont(ofSize: ContextSettings.shared.fontSize) }

    /// A prose note's first line: the system serif (New York), regular.
    static var titleFont: NSFont { titleFont(.regular) }

    private static func titleFont(_ weight: NSFont.Weight) -> NSFont {
        let size = (ContextSettings.shared.fontSize * CanvasTypography.titleScale).rounded()
        let sans = NSFont.systemFont(ofSize: size, weight: weight)
        guard let serif = sans.fontDescriptor.withDesign(.serif) else { return sans }
        return NSFont(descriptor: serif, size: size) ?? sans
    }

    /// A heading below the title: the text's own type, semibold.
    static func headingFont(_ level: Int, weight: NSFont.Weight = .semibold) -> NSFont {
        .systemFont(ofSize: (ContextSettings.shared.fontSize * CanvasTypography.headingScale(level)).rounded(), weight: weight)
    }

    /// Bold words on a line set in `font`, at the same size.
    static func strongFont(on font: NSFont) -> NSFont {
        guard font != bodyFont else { return .systemFont(ofSize: font.pointSize, weight: .semibold) }
        if font == titleFont { return titleFont(.semibold) }
        // A heading is semibold already.
        return .systemFont(ofSize: font.pointSize, weight: .bold)
    }

    /// The italic of a font. TextKit doesn't draw `.obliqueness`.
    static func slantedFont(on font: NSFont) -> NSFont {
        let traits = font.fontDescriptor.symbolicTraits.union(.italic)
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
    }

    /// The height AppKit gives one line of a font with no extra room.
    static func naturalLine(_ font: NSFont) -> CGFloat {
        NSLayoutManager().defaultLineHeight(for: font)
    }

    /// One line of the design: `lineHeight` tall with the text in the middle
    /// of it, as a web page sets it, and `after` of space below. AppKit's own
    /// fixed line height would put all the spare room above the text, so the
    /// room is split: half before the line, half in the line spacing, and the
    /// rest after it.
    static func rhythm(font: NSFont, lineHeight: CGFloat, after: CGFloat, lift: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let natural = naturalLine(font)
        let extra = max(0, lineHeight - natural)
        // `lift` moves the text up without changing where the next line is.
        let before = max(0, extra / 2 - lift)
        style.lineSpacing = extra
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = max(0, after - extra / 2 + lift)
        return style
    }

    /// Body rhythm: 28 high lines, 10 apart, at text size 18. Mode notes keep
    /// plain lines so gutters stay aligned.
    static func bodyParagraph(prose: Bool) -> NSParagraphStyle {
        guard prose else { return NSMutableParagraphStyle() }
        let size = ContextSettings.shared.fontSize
        return rhythm(
            font: bodyFont, lineHeight: size * CanvasTypography.bodyLineHeight,
            after: size * CanvasTypography.paragraphSpacing, lift: size / CanvasTypography.referenceSize
        )
    }

    /// The title's line is 46 high at 18 and the body starts 30 below it.
    static var titleParagraph: NSParagraphStyle {
        let size = ContextSettings.shared.fontSize
        return rhythm(
            font: titleFont, lineHeight: size * CanvasTypography.titleLineHeight,
            after: size * CanvasTypography.titleSpacing
        )
    }

    /// An empty line under the title, as every note the app makes has. There
    /// is room enough above it, so it is no taller than its letters would be,
    /// and those are where they are in any line: typing one doesn't move it.
    static var emptyLineUnderTitle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = bodyParagraph(prose: true).paragraphSpacingBefore
        return style
    }

    static func headingParagraph(_ level: Int) -> NSParagraphStyle {
        let size = ContextSettings.shared.fontSize
        let plain = rhythm(
            font: headingFont(level), lineHeight: size * CanvasTypography.headingLineHeight(level),
            after: size * CanvasTypography.headingBelow, lift: size / CanvasTypography.referenceSize
        )
        guard let style = plain.mutableCopy() as? NSMutableParagraphStyle else { return plain }
        style.paragraphSpacingBefore += size * CanvasTypography.headingAbove
        return style
    }

    /// The words of a table in the text, and its head.
    static func tableFont(isHead: Bool = false) -> NSFont {
        .systemFont(ofSize: ContextSettings.shared.fontSize * (isHead ? CanvasTypography.tableHeadScale : CanvasTypography.tableScale))
    }

    /// A line of a table: as tall for the head as for a row, with the room
    /// above and below it that the rows have on the boards.
    static func tableParagraph(isHead: Bool = false) -> NSParagraphStyle {
        let size = ContextSettings.shared.fontSize, room = size * CanvasTypography.tableRowSpacing
        let plain = rhythm(font: tableFont(isHead: isHead), lineHeight: size * CanvasTypography.tableLineHeight, after: room)
        guard let style = plain.mutableCopy() as? NSMutableParagraphStyle else { return plain }
        // TextKit puts the line spacing above the first line and none below the
        // last: half of it goes down there, or the words stand too low.
        style.paragraphSpacingBefore = max(0, room - style.lineSpacing / 2)
        style.paragraphSpacing = room + style.lineSpacing / 2
        return style
    }

    /// Changes when anything the typography depends on changes.
    static var typographyKey: String {
        let s = ContextSettings.shared
        return "\(s.fontSize)|\(s.colorTheme.rawValue)|\(s.writing.learnFrom.joined(separator: " "))"
    }

    static var monoFont: NSFont {
        .monospacedSystemFont(ofSize: ContextSettings.shared.fontSize, weight: .regular)
    }
}

extension Color {
    /// A token of the theme in use, as a SwiftUI color.
    static func ctx(_ token: ThemeToken) -> Color { Color(nsColor: ContextTheme.color(token)) }

    static var ctxEditorBackground: Color { .ctx(.window) }
    static var ctxPanelBackground: Color { .ctx(.panel) }
    static var ctxAccent: Color { .ctx(.accent) }
    /// Warning tint for math error text and a reached limit.
    static var ctxWarning: Color { .ctx(.warn) }
}
