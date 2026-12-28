import Foundation

/// One named color of the look. The same names in every theme.
public enum ThemeToken: String, CaseIterable, Sendable {
    /// The page behind everything.
    case window
    /// Wells and fields sunk below the page.
    case deep
    /// Raised surfaces: tiles, cards, popovers.
    case panel
    /// A surface raised once more, such as the chosen segment.
    case panelRaised
    /// The chosen row or tab.
    case selected
    /// Borders that must be seen.
    case line
    /// Dividers between rows.
    case lineSoft
    case text
    case textSoft
    case secondary
    case tertiary
    case faint
    /// Selection, links and the caret.
    case accent
    /// An AI's plans (purple).
    case strategy
    case good
    case bad
    /// Work in progress (peach).
    case live
    case warn
    /// The light page of a document shown inside the app.
    case paperPage
    /// Behind the live map.
    case sky
}

/// Every token of one theme in one appearance, as six hex digits.
public struct ThemeTokens: Equatable, Sendable {
    public var window, deep, panel, panelRaised, selected: String
    public var line, lineSoft: String
    public var text, textSoft, secondary, tertiary, faint: String
    public var accent, strategy, good, bad, live, warn: String
    public var paperPage: String
    /// As `deep` where a theme gives none.
    public var sky: String?

    public subscript(token: ThemeToken) -> String {
        switch token {
        case .window: window
        case .deep: deep
        case .panel: panel
        case .panelRaised: panelRaised
        case .selected: selected
        case .line: line
        case .lineSoft: lineSoft
        case .text: text
        case .textSoft: textSoft
        case .secondary: secondary
        case .tertiary: tertiary
        case .faint: faint
        case .accent: accent
        case .strategy: strategy
        case .good: good
        case .bad: bad
        case .live: live
        case .warn: warn
        case .paperPage: paperPage
        case .sky: sky ?? deep
        }
    }
}

/// The color themes. Pure data: the app turns a token into a color.
/// Navy is the default, is dark only, and stays navy when the Mac is in light
/// mode. The others follow the system appearance.
public enum ColorTheme: String, Codable, Sendable, CaseIterable {
    case navy
    case paper
    case mocha
    case forest

    public var displayName: String {
        switch self {
        case .navy: return "Navy"
        case .paper: return "Paper"
        case .mocha: return "Mocha"
        case .forest: return "Forest"
        }
    }

    /// False for a theme that is dark in every appearance.
    public var followsSystem: Bool { self != .navy }

    /// The tokens for an appearance. Navy ignores `dark`.
    public func tokens(dark: Bool) -> ThemeTokens {
        switch self {
        case .navy: return Self.navyTokens
        case .paper: return dark ? Self.paperDark : Self.paperLight
        case .mocha: return dark ? Self.mochaDark : Self.mochaLight
        case .forest: return dark ? Self.forestDark : Self.forestLight
        }
    }

    public func hex(_ token: ThemeToken, dark: Bool) -> String { tokens(dark: dark)[token] }

    // Navy is read off the design boards.
    static let navyTokens = ThemeTokens(
        window: "171825", deep: "12131E", panel: "212336", panelRaised: "3A3E5A", selected: "262A42",
        line: "34374F", lineSoft: "282B40",
        text: "E6E8F6", textSoft: "D8DBEE", secondary: "A2A7C6", tertiary: "7F85A8", faint: "4A4E6C",
        accent: "8FB8FF", strategy: "C4B3FF", good: "A6E3A1", bad: "F28CAA", live: "FAB387", warn: "F9D698",
        paperPage: "F4F3EF", sky: "0B0D1C"
    )

    static let paperLight = ThemeTokens(
        window: "F4F2EC", deep: "E9E5DA", panel: "FBFAF6", panelRaised: "ECE8DC", selected: "E4DFD2",
        line: "CFC8B7", lineSoft: "E3DECF",
        text: "2B2925", textSoft: "3A3731", secondary: "5A5549", tertiary: "756F60", faint: "B8B1A0",
        accent: "9A5F0A", strategy: "6B4FC2", good: "2F7D32", bad: "C0345F", live: "B85A1E", warn: "8A6D00",
        paperPage: "FFFFFF"
    )
    static let paperDark = ThemeTokens(
        window: "1F1D1A", deep: "171512", panel: "2A2723", panelRaised: "38342E", selected: "35312B",
        line: "4A453D", lineSoft: "332F2A",
        text: "E9E4D8", textSoft: "D6D0C2", secondary: "B0A999", tertiary: "8A8374", faint: "5F5A50",
        accent: "D99A2B", strategy: "B9A7F0", good: "A6D58F", bad: "EE8AA5", live: "F0AA78", warn: "EBD38A",
        paperPage: "F4F2EC"
    )

    static let mochaDark = ThemeTokens(
        window: "1E1E2E", deep: "181825", panel: "292A3D", panelRaised: "393B52", selected: "34364C",
        line: "45475A", lineSoft: "313244",
        text: "CDD6F4", textSoft: "BAC2DE", secondary: "A6ADC8", tertiary: "7F849C", faint: "585B70",
        accent: "B4BEFE", strategy: "CBA6F7", good: "A6E3A1", bad: "F38BA8", live: "FAB387", warn: "F9E2AF",
        paperPage: "EFF1F5"
    )
    static let mochaLight = ThemeTokens(
        window: "EFF1F5", deep: "E6E9EF", panel: "FCFCFD", panelRaised: "E1E4EC", selected: "DCE0E8",
        line: "BCC0CC", lineSoft: "DCE0E8",
        text: "2F3247", textSoft: "3F4259", secondary: "545770", tertiary: "70748C", faint: "ACB0BE",
        accent: "1E66F5", strategy: "8839EF", good: "2E7D1E", bad: "D20F39", live: "C04A00", warn: "8F5A00",
        paperPage: "FFFFFF"
    )

    static let forestDark = ThemeTokens(
        window: "1A2B22", deep: "14211A", panel: "22372B", panelRaised: "2F4A3A", selected: "2A4233",
        line: "3F5C4A", lineSoft: "2C4235",
        text: "E4F0E6", textSoft: "D0E2D4", secondary: "A5BFAD", tertiary: "7E9A89", faint: "506B5A",
        accent: "7FBC8A", strategy: "B9A7F0", good: "9AD68A", bad: "F0899F", live: "F2B27C", warn: "EBD38A",
        paperPage: "EFF5EF"
    )
    static let forestLight = ThemeTokens(
        window: "EFF5EF", deep: "E3EDE4", panel: "F8FBF8", panelRaised: "E0EBE1", selected: "D5E4D8",
        line: "B5CCBA", lineSoft: "D5E4D8",
        text: "17261D", textSoft: "233629", secondary: "3F5E4B", tertiary: "5F7C6B", faint: "A5BBAB",
        accent: "2F7A45", strategy: "6A4FB8", good: "2E7D32", bad: "B4234C", live: "A8531A", warn: "7A5F08",
        paperPage: "FFFFFF"
    )
}
