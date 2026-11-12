import AppKit
import ContextDomain
import SwiftUI

/// Catppuccin Mocha tokens. Dark default is Mocha; light uses Latte.
/// System chrome stays ~85%; these colors carry editor surfaces and accents.
enum ContextTheme {
    // Mocha
    static let mochaBase = NSColor(srgbRed: 0x1e / 255, green: 0x1e / 255, blue: 0x2e / 255, alpha: 1)
    static let mochaMantle = NSColor(srgbRed: 0x18 / 255, green: 0x18 / 255, blue: 0x25 / 255, alpha: 1)
    static let mochaCrust = NSColor(srgbRed: 0x11 / 255, green: 0x11 / 255, blue: 0x1b / 255, alpha: 1)
    static let mochaText = NSColor(srgbRed: 0xcd / 255, green: 0xd6 / 255, blue: 0xf4 / 255, alpha: 1)
    static let mochaSubtext = NSColor(srgbRed: 0xa6 / 255, green: 0xad / 255, blue: 0xc8 / 255, alpha: 1)
    static let mochaOverlay = NSColor(srgbRed: 0x6c / 255, green: 0x70 / 255, blue: 0x8c / 255, alpha: 1)
    static let mochaBlue = NSColor(srgbRed: 0x89 / 255, green: 0xb4 / 255, blue: 0xfa / 255, alpha: 1)
    static let mochaLavender = NSColor(srgbRed: 0xb4 / 255, green: 0xbe / 255, blue: 0xfe / 255, alpha: 1)
    static let mochaGreen = NSColor(srgbRed: 0xa6 / 255, green: 0xe3 / 255, blue: 0xa1 / 255, alpha: 1)
    static let mochaPeach = NSColor(srgbRed: 0xfa / 255, green: 0xb3 / 255, blue: 0x87 / 255, alpha: 1)
    static let mochaRed = NSColor(srgbRed: 0xf3 / 255, green: 0x8b / 255, blue: 0x8d / 255, alpha: 1)

    /// Resolves the effective dark/light appearance for a theme mode.
    static func isDark(mode: ThemeMode, systemDark: Bool) -> Bool {
        mode.isDark(systemDark: systemDark)
    }

    /// Applies the mode to every Context window. No restart needed.
    @MainActor
    static func apply(mode: ThemeMode) {
        let name: NSAppearance.Name? = switch mode {
        case .system: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
        for window in NSApp.windows {
            window.appearance = name.flatMap { NSAppearance(named: $0) }
        }
    }

    /// Applies the named color theme + translucency to the overlay window.
    @MainActor
    static func applyLook(theme: ColorTheme, translucent: Bool, to window: NSWindow?) {
        guard let window else { return }
        if translucent {
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.titlebarAppearsTransparent = true
            // Frosted blur behind the editor chrome.
            if window.contentView?.subviews.first(where: { $0 is NSVisualEffectView }) == nil {
                let blur = NSVisualEffectView(frame: window.contentLayoutRect)
                blur.autoresizingMask = [.width, .height]
                blur.material = .sidebar
                blur.blendingMode = .behindWindow
                blur.state = .active
                window.contentView?.addSubview(blur, positioned: .below, relativeTo: nil)
            }
        } else {
            window.isOpaque = true
            // The zen canvas draws under a transparent title bar, so the
            // window's own color must match the editor.
            window.backgroundColor = editorBackground
            window.titlebarAppearsTransparent = true
            for sub in window.contentView?.subviews ?? [] where sub is NSVisualEffectView {
                sub.removeFromSuperview()
            }
        }
        _ = theme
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

    static var editorBackground: NSColor {
        let theme = ContextSettings.shared.colorTheme
        return NSColor(name: "ContextEditorBackground") { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            let hex = dark ? theme.palette.dark : theme.palette.light
            return ContextTheme.hex(hex)
        }
    }

    static var panelBackground: NSColor {
        let theme = ContextSettings.shared.colorTheme
        return NSColor(name: "ContextPanelBackground") { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            // Panel is a half-step toward the opposite pole for separation.
            if theme == .mocha {
                if dark { return mochaMantle }
                return NSColor(srgbRed: 0xe6 / 255, green: 0xe9 / 255, blue: 0xef / 255, alpha: 1)
            }
            let hex = dark ? theme.palette.dark : theme.palette.light
            return ContextTheme.hex(hex).blended(withFraction: 0.12, of: .secondaryLabelColor) ?? ContextTheme.hex(hex)
        }
    }

    static var accent: NSColor {
        let theme = ContextSettings.shared.colorTheme
        return NSColor(name: "ContextAccent") { _ in ContextTheme.hex(theme.palette.accent) }
    }

    static var bodyFont: NSFont { .systemFont(ofSize: ContextSettings.shared.fontSize) }

    /// A prose note's first line: the system serif (New York), larger.
    static var titleFont: NSFont {
        let size = (ContextSettings.shared.fontSize * CanvasTypography.titleScale).rounded()
        let sans = NSFont.systemFont(ofSize: size, weight: .regular)
        guard let serif = sans.fontDescriptor.withDesign(.serif) else { return sans }
        return NSFont(descriptor: serif, size: size) ?? sans
    }

    /// The theme's text color, or the system label color.
    static var ink: NSColor {
        let theme = ContextSettings.shared.colorTheme
        guard let ink = theme.ink else { return .labelColor }
        return NSColor(name: "ContextInk") { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            return ContextTheme.hex(dark ? ink.dark : ink.light)
        }
    }

    /// Body rhythm. Mode notes keep plain lines so gutters stay aligned.
    static func bodyParagraph(prose: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        guard prose else { return style }
        let size = ContextSettings.shared.fontSize
        style.lineSpacing = size * CanvasTypography.lineSpacing
        style.paragraphSpacing = size * CanvasTypography.paragraphSpacing
        return style
    }

    static var titleParagraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = ContextSettings.shared.fontSize * CanvasTypography.titleSpacing
        return style
    }

    /// Changes when anything the typography depends on changes.
    static var typographyKey: String {
        let s = ContextSettings.shared
        return "\(s.fontSize)|\(s.colorTheme.rawValue)|\(s.markdownRaw)"
    }

    /// A Markdown heading inside a note: system sans, a step up per level,
    /// always below the title.
    static func headingFont(level: Int) -> NSFont {
        let scales: [CGFloat] = [1.6, 1.35, 1.15, 1.0, 1.0, 0.95]
        let scale = scales[max(0, min(level, scales.count) - 1)]
        return .systemFont(ofSize: (ContextSettings.shared.fontSize * scale).rounded(), weight: .semibold)
    }

    /// Code at a size that sits with the text around it.
    static func codeFont(matching font: NSFont) -> NSFont {
        .monospacedSystemFont(ofSize: (font.pointSize * 0.92).rounded(), weight: .regular)
    }
    static var monoFont: NSFont {
        .monospacedSystemFont(ofSize: ContextSettings.shared.fontSize, weight: .regular)
    }
}

extension Color {
    static var ctxEditorBackground: Color { Color(nsColor: ContextTheme.editorBackground) }
    static var ctxPanelBackground: Color { Color(nsColor: ContextTheme.panelBackground) }
    static var ctxAccent: Color { Color(nsColor: ContextTheme.accent) }
    /// Warning tint for math error text. Fixed amber reads on every theme.
    static var ctxWarning: Color { Color(nsColor: NSColor.systemOrange) }
}
