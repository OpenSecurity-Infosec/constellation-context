import Foundation

/// Color conversion, sRGB/linear transfer functions, and Excalidraw's perceptual
/// Dark Mode filter (`invert(93%) hue-rotate(180deg)`), matching ADR-0005.
public enum ColorMath {

    public struct RGBA: Codable, Hashable, Sendable {
        /// sRGB-encoded channels in `0...1`.
        public var r: Double
        public var g: Double
        public var b: Double
        public var a: Double

        public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
            self.r = r
            self.g = g
            self.b = b
            self.a = a
        }

        public static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
        public static let black = RGBA(r: 0, g: 0, b: 0, a: 1)
        public static let white = RGBA(r: 1, g: 1, b: 1, a: 1)

        public func clamped() -> RGBA {
            RGBA(
                r: min(1, max(0, r)),
                g: min(1, max(0, g)),
                b: min(1, max(0, b)),
                a: min(1, max(0, a))
            )
        }

        /// Relative luminance in sRGB-weighted terms (useful for contrast checks).
        public var luminance: Double {
            0.2126 * r + 0.7152 * g + 0.0722 * b
        }
    }

    /// Excalidraw's dark-mode CSS filter inversion amount: `invert(93%)`.
    public static let darkModeInvertAmount: Double = 0.93

    // MARK: - Hex parsing / formatting

    /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, with or without `#`,
    /// plus `"transparent"`. Returns `nil` for invalid input.
    public static func parseHex(_ hex: String) -> RGBA? {
        var string = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if string == "transparent" {
            return .clear
        }
        if string.hasPrefix("#") {
            string.removeFirst()
        }
        guard !string.isEmpty else { return nil }

        let characters = Array(string)
        func nibble(_ character: Character) -> Int? {
            Int(String(character), radix: 16)
        }
        func byte(_ high: Character, _ low: Character) -> Double? {
            guard let highValue = nibble(high), let lowValue = nibble(low) else { return nil }
            return Double(highValue * 16 + lowValue) / 255.0
        }

        switch characters.count {
        case 3, 4:
            var values: [Double] = []
            values.reserveCapacity(4)
            for character in characters {
                guard let value = nibble(character) else { return nil }
                values.append(Double(value * 17) / 255.0)
            }
            return RGBA(
                r: values[0],
                g: values[1],
                b: values[2],
                a: characters.count == 4 ? values[3] : 1.0
            )
        case 6, 8:
            guard
                let r = byte(characters[0], characters[1]),
                let g = byte(characters[2], characters[3]),
                let b = byte(characters[4], characters[5])
            else {
                return nil
            }
            let a: Double
            if characters.count == 8 {
                guard let parsedAlpha = byte(characters[6], characters[7]) else { return nil }
                a = parsedAlpha
            } else {
                a = 1.0
            }
            return RGBA(r: r, g: g, b: b, a: a)
        default:
            return nil
        }
    }

    /// Formats an RGBA color as lowercase `#rrggbb` (or `#rrggbbaa` when requested).
    public static func toHex(_ color: RGBA, includeAlpha: Bool = false) -> String {
        func channel(_ value: Double) -> Int {
            min(255, max(0, Int(clamped: (value * 255).rounded())))
        }
        let r = channel(color.r)
        let g = channel(color.g)
        let b = channel(color.b)
        if includeAlpha {
            let a = channel(color.a)
            return String(format: "#%02x%02x%02x%02x", r, g, b, a)
        }
        return String(format: "#%02x%02x%02x", r, g, b)
    }

    /// Normalizes any supported hex string to lowercase `#rrggbb` / `#rrggbbaa`
    /// (keeping alpha only when the parsed color isn't fully opaque).
    public static func normalizeHex(_ hex: String) -> String? {
        guard let color = parseHex(hex) else { return nil }
        return toHex(color, includeAlpha: color.a < 0.999)
    }

    // MARK: - sRGB <-> linear

    public static func srgbToLinear(_ value: Double) -> Double {
        let v = min(1, max(0, value))
        if v <= 0.04045 {
            return v / 12.92
        }
        return pow((v + 0.055) / 1.055, 2.4)
    }

    public static func linearToSRGB(_ value: Double) -> Double {
        let v = min(1, max(0, value))
        // Use the exact sRGB transfer boundary (inverse of 0.04045).
        if v <= 0.04045 / 12.92 {
            return v * 12.92
        }
        return 1.055 * pow(v, 1.0 / 2.4) - 0.055
    }

    public static func rgbaToLinear(_ color: RGBA) -> RGBA {
        RGBA(
            r: srgbToLinear(color.r),
            g: srgbToLinear(color.g),
            b: srgbToLinear(color.b),
            a: color.a
        )
    }

    public static func linearToRGBA(_ color: RGBA) -> RGBA {
        RGBA(
            r: linearToSRGB(color.r),
            g: linearToSRGB(color.g),
            b: linearToSRGB(color.b),
            a: color.a
        )
    }

    // MARK: - Excalidraw perceptual dark-mode filter

    /// Applies CSS `hue-rotate(180deg)` using the SVG feColorMatrix coefficients
    /// at 180° (cos = -1, sin = 0) in sRGB space.
    private static func hueRotate180(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let outR = -0.574 * r + 1.430 * g + 0.144 * b
        let outG = 0.426 * r + 0.430 * g + 0.144 * b
        let outB = 0.426 * r + 1.430 * g - 0.856 * b
        return (outR, outG, outB)
    }

    /// Excalidraw's exact dark-mode transform: `invert(93%) hue-rotate(180deg)`.
    /// CSS filter functions operate in sRGB space; alpha is preserved.
    public static func darkModeFilter(_ color: RGBA) -> RGBA {
        let p = darkModeInvertAmount
        let scale = 1 - 2 * p // -0.86
        let invertedR = p + color.r * scale
        let invertedG = p + color.g * scale
        let invertedB = p + color.b * scale
        let (r, g, b) = hueRotate180(invertedR, invertedG, invertedB)
        return RGBA(
            r: min(1, max(0, r)),
            g: min(1, max(0, g)),
            b: min(1, max(0, b)),
            a: color.a
        )
    }

    /// Inverse of `darkModeFilter` (hue-rotate is its own inverse at 180°, then
    /// the affine invert is undone). Useful for mapping literal dark-paper
    /// Notebook ink back to canonical light-mode Board colors.
    public static func inverseDarkModeFilter(_ color: RGBA) -> RGBA {
        let (r, g, b) = hueRotate180(color.r, color.g, color.b)
        let p = darkModeInvertAmount
        let scale = 1 - 2 * p // -0.86
        return RGBA(
            r: min(1, max(0, (r - p) / scale)),
            g: min(1, max(0, (g - p) / scale)),
            b: min(1, max(0, (b - p) / scale)),
            a: color.a
        )
    }

    /// Convenience hex-to-hex dark-mode filter; returns the input unchanged if
    /// it cannot be parsed.
    public static func darkModeHex(_ hex: String) -> String {
        guard let rgba = parseHex(hex) else { return hex }
        let filtered = darkModeFilter(rgba)
        return toHex(filtered, includeAlpha: filtered.a < 0.999)
    }

    // MARK: - Dual color semantics (ADR-0005)

    /// The rendering/storage context for a color.
    public enum ColorContext: Equatable, Hashable, Sendable {
        /// Board canonical colors displayed on a light canvas.
        case boardLight
        /// Board canonical colors displayed through the perceptual dark filter.
        case boardDark
        /// Notebook literal WYSIWYG colors for the given paper theme.
        case notebook(PaperTheme)
    }

    /// The color a user actually sees on screen for a stored hex color.
    public static func displayedColor(forStoredHex hex: String, context: ColorContext) -> RGBA {
        guard let rgba = parseHex(hex) else { return .init(r: 0, g: 0, b: 0, a: 1) }
        switch context {
        case .boardLight:
            return rgba
        case .boardDark:
            return darkModeFilter(rgba)
        case .notebook:
            return rgba
        }
    }

    /// Light-mode canonical color for a stored hex color. Boards store canonical
    /// colors; Notebooks on dark paper store literal light ink, which is mapped
    /// back through the inverse perceptual filter.
    public static func canonicalLightColor(forStoredHex hex: String, context: ColorContext) -> RGBA {
        guard let rgba = parseHex(hex) else { return .init(r: 0, g: 0, b: 0, a: 1) }
        switch context {
        case .boardLight, .boardDark:
            return rgba
        case .notebook(let theme):
            return theme == .dark ? inverseDarkModeFilter(rgba) : rgba
        }
    }

    /// Converts a stored color between semantic contexts so pasted Elements stay
    /// legible on the destination surface (ADR-0005 clipboard boundary).
    ///
    /// Boards store canonical light-mode colors and let the renderer filter them.
    /// Notebooks store literal WYSIWYG colors for their paper theme.
    public static func convertStoredColor(
        _ hex: String,
        from source: ColorContext,
        to destination: ColorContext
    ) -> String {
        guard parseHex(hex) != nil else { return hex }
        let canonical = canonicalLightColor(forStoredHex: hex, context: source)
        let stored: RGBA
        switch destination {
        case .boardLight, .boardDark:
            stored = canonical
        case .notebook(let theme):
            stored = theme == .dark ? darkModeFilter(canonical) : canonical
        }
        return toHex(stored, includeAlpha: stored.a < 0.999)
    }
}

public typealias RGBA = ColorMath.RGBA
