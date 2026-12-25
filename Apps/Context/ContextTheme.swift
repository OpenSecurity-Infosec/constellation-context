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
        for window in NSApp?.windows ?? [] { applyLook(to: window) }
    }

    /// The window's own color and the transparent title bar, so the page
    /// reaches the top edge.
    @MainActor
    static func applyLook(to window: NSWindow?) {
        guard let window else { return }
        window.isOpaque = true
        window.titlebarAppearsTransparent = true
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
    static var titleFont: NSFont {
        let size = (ContextSettings.shared.fontSize * CanvasTypography.titleScale).rounded()
        let sans = NSFont.systemFont(ofSize: size, weight: .regular)
        guard let serif = sans.fontDescriptor.withDesign(.serif) else { return sans }
        return NSFont(descriptor: serif, size: size) ?? sans
    }

    /// Body rhythm: a fixed line height with the design's space between lines.
    /// Mode notes keep plain lines so gutters stay aligned.
    static func bodyParagraph(prose: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        guard prose else { return style }
        let size = ContextSettings.shared.fontSize
        style.minimumLineHeight = size * CanvasTypography.bodyLineHeight
        style.maximumLineHeight = size * CanvasTypography.bodyLineHeight
        style.paragraphSpacing = size * CanvasTypography.paragraphSpacing
        return style
    }

    static var titleParagraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let size = ContextSettings.shared.fontSize
        style.minimumLineHeight = size * CanvasTypography.titleLineHeight
        style.maximumLineHeight = size * CanvasTypography.titleLineHeight
        style.paragraphSpacing = size * CanvasTypography.titleSpacing
        return style
    }

    /// Changes when anything the typography depends on changes.
    static var typographyKey: String {
        let s = ContextSettings.shared
        return "\(s.fontSize)|\(s.colorTheme.rawValue)"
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
