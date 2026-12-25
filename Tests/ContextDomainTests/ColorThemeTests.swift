import ContextDomain
import Foundation
import Testing

@Suite struct ColorThemeTests {
    @Test func codableRoundTrip() throws {
        let data = try JSONEncoder().encode(ColorTheme.forest)
        #expect(try JSONDecoder().decode(ColorTheme.self, from: data) == .forest)
    }

    @Test func fourNamedThemesAndNavyIsFirst() {
        #expect(ColorTheme.allCases == [.navy, .paper, .mocha, .forest])
        #expect(ColorTheme.navy.displayName == "Navy")
        #expect(ColorTheme.navy.followsSystem == false)
        #expect(ColorTheme.paper.followsSystem)
    }

    @Test func navyIsTheBoardsPalette() {
        let t = ColorTheme.navy.tokens(dark: false)
        #expect(t == ColorTheme.navy.tokens(dark: true), "navy is the same in light mode")
        #expect(t.window == "171825" && t.deep == "12131E" && t.panel == "212336" && t.line == "34374F")
        #expect(t.lineSoft == "282B40" && t.text == "E6E8F6" && t.textSoft == "D8DBEE")
        #expect(t.secondary == "A2A7C6" && t.tertiary == "7F85A8" && t.faint == "4A4E6C")
        #expect(t.accent == "8FB8FF" && t.strategy == "C4B3FF" && t.good == "A6E3A1")
        #expect(t.bad == "F28CAA" && t.live == "FAB387" && t.warn == "F9D698")
    }

    @Test(arguments: ColorTheme.allCases, [false, true]) func everyTokenIsSixHexDigits(theme: ColorTheme, dark: Bool) {
        for token in ThemeToken.allCases {
            let hex = theme.hex(token, dark: dark)
            #expect(hex.count == 6 && UInt32(hex, radix: 16) != nil, "\(theme) \(token) \(hex)")
        }
    }

    /// WCAG contrast of two six-digit colors.
    static func contrast(_ a: String, _ b: String) -> Double {
        func luminance(_ hex: String) -> Double {
            let v = UInt32(hex, radix: 16) ?? 0
            let parts = [(v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF].map { channel -> Double in
                let c = Double(channel) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }

    @Test(arguments: ColorTheme.allCases, [false, true]) func textIsReadable(theme: ColorTheme, dark: Bool) {
        let t = theme.tokens(dark: dark)
        for ground in [t.window, t.panel] {
            #expect(Self.contrast(t.text, ground) >= 7, "\(theme) dark=\(dark) text on \(ground): \(Self.contrast(t.text, ground))")
            #expect(Self.contrast(t.secondary, ground) >= 4.5, "\(theme) dark=\(dark) secondary on \(ground): \(Self.contrast(t.secondary, ground))")
        }
    }

    @Test func settingsRoundTrips() throws {
        var settings = try JSONDecoder().decode(ContextSettings.self, from: Data("{}".utf8))
        settings.colorTheme = .forest
        let data = try JSONEncoder().encode(settings)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"theme\":\"forest\""), "saved under general.theme: \(text)")
        let decoded = try JSONDecoder().decode(ContextSettings.self, from: data)
        #expect(decoded.colorTheme == .forest)
    }

    @Test func navyIsTheDefault() throws {
        let settings = try JSONDecoder().decode(ContextSettings.self, from: Data("{}".utf8))
        #expect(settings.colorTheme == .navy)
        #expect(settings.fontSize == 18)
    }

    @Test func anOldColorThemeKeyDoesNotChooseAndStaysInTheFile() throws {
        let old = #"{"colorTheme":"paper","fontSize":14}"#
        var settings = try JSONDecoder().decode(ContextSettings.self, from: Data(old.utf8))
        #expect(settings.colorTheme == .navy)
        #expect(settings.fontSize == 14, "a stored text size is kept")
        settings.pinOnTop = true
        let out = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(out.contains("\"colorTheme\":\"paper\""), "\(out)")
        #expect(!out.contains("\"theme\""), "navy is the default, so nothing is written for it")
    }

    @Test func anUnknownThemeReadsAsNavyAndIsKept() throws {
        let file = #"{"general":{"theme":"solarized","vimMode":true}}"#
        var settings = try JSONDecoder().decode(ContextSettings.self, from: Data(file.utf8))
        #expect(settings.colorTheme == .navy)
        settings.pinOnTop = true
        var out = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(out.contains("solarized"), "\(out)")
        settings.colorTheme = .mocha
        out = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(out.contains("mocha") && !out.contains("solarized"), "a new choice replaces it")
    }

    @Test func themeIsAFindableSetting() {
        #expect(SettingsRegistry.info("general.theme")?.title == "Theme")
        #expect(SettingsRegistry.find("theme").first?.id == "general.theme")
        #expect(SettingsRegistry.find("mocha").first?.id == "general.theme")
    }
}
